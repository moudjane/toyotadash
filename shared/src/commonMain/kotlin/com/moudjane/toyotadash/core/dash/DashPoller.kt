package com.moudjane.toyotadash.core.dash

import com.moudjane.toyotadash.core.elm.ElmResponse
import com.moudjane.toyotadash.core.elm.ObdDriver
import com.moudjane.toyotadash.core.pid.PidDef
import com.moudjane.toyotadash.core.pid.ToyotaHybridPids
import com.moudjane.toyotadash.core.pid.ToyotaPidDef
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.yield
import kotlin.time.TimeSource

/**
 * The reading loop behind the dashboard. Every request costs a ~60 ms round trip with the
 * BLE dongle (measured), so the whole design is about sending as few as possible:
 *
 *  - Every cycle: the needle PIDs ([FAST], one grouped request) and the Toyota PIDs read at
 *    every cycle (battery current). On the car they all live on the hybrid ECU, so a normal
 *    cycle never switches ECU (an ATSH is a full round trip too).
 *  - Everything else (temperatures, SoC, fuel gauge, pack voltage…) becomes a task when it
 *    is due, and tasks are spread over the following cycles, one per cycle. Reading them all
 *    at once froze the needles for ~1 s every few cycles.
 *  - Standard PIDs go [MULTI_MAX] per request ("010C0D110449"), to one ECU at a time. If the
 *    car rejects grouped requests, it falls back to one PID per request.
 *  - Toyota PIDs sharing a command are read with one request (2181 → voltage + 10 blocks).
 *  - An ECU that stops answering is only retried every [RETRY_EVERY] cycles, since each
 *    miss costs a timeout.
 */
class DashPoller(
    private val driver: ObdDriver,
    standardPids: List<PidDef>,
    toyotaPids: List<ToyotaPidDef> = ToyotaHybridPids.ALL,
) {
    data class Snapshot(
        val standard: List<PidReading>,
        val toyota: List<PidReading>,
        val adapterVoltage: Float?, // null = not read this cycle
        val refreshHz: Float?,      // null = not measured this cycle
    )

    /** One unit of slow work: a single request (plus an ATSH when its ECU is not the current one). */
    private sealed interface Task {
        val key: String
        data class Standard(val ecu: String, val pids: List<PidDef>) : Task {
            override val key get() = "std $ecu " + pids.joinToString { it.command }
        }
        data class Toyota(val ecu: String, val command: String, val pids: List<ToyotaPidDef>) : Task {
            override val key get() = "toy $ecu $command"
        }
        data object AdapterVoltage : Task { override val key get() = "atrv" }
    }

    private val fast = standardPids.filter { it.command in FAST }
    /** Air flow, for the fuel consumption: needed often, but only while the petrol engine runs. */
    private val maf = standardPids.firstOrNull { it.command == MAF }
    private val slow = standardPids.filterNot { it.command in FAST || it.command == MAF }
    private val toyotaByEcu = toyotaPids.groupBy { it.ecuAddress }

    private val standard = LinkedHashMap<String, PidReading>()
    private val toyota = LinkedHashMap<String, PidReading>()
    private val ecuMisses = HashMap<String, Int>()
    private val tasks = ArrayDeque<Task>()
    private var cycle = 0
    /** Grouped requests work on this car; false after one came back empty while single ones did not. */
    private var multiPid = true

    /** Polls until cancelled; a lost link ends it with an exception. */
    suspend fun run(onCycle: (Snapshot) -> Unit): Nothing {
        var hzMark = TimeSource.Monotonic.markNow()
        var cyclesSinceMark = 0
        while (true) {
            val volts = pollOnce()
            cyclesSinceMark++
            val elapsedMs = hzMark.elapsedNow().inWholeMilliseconds
            val hz = if (elapsedMs >= 2000) {
                (cyclesSinceMark * 1000f / elapsedMs).also {
                    hzMark = TimeSource.Monotonic.markNow(); cyclesSinceMark = 0
                }
            } else null
            onCycle(Snapshot(standard.values.toList(), toyota.values.toList(), volts, hz))
            yield() // no pause: the BLE round trips already pace the loop
        }
    }

    /** One cycle. Returns the adapter voltage when it was read this time. */
    internal suspend fun pollOnce(): Float? {
        queueDueTasks()

        // ── Every cycle: needles + per-cycle Toyota PIDs, one visit per ECU, current one first.
        val standardNow = fast.groupBy { it.ecu }
        val toyotaNow = toyotaByEcu.mapValues { (ecu, pids) ->
            if (isResting(ecu)) emptyList() else pids.filter { it.everyCycles <= 1 }
        }.filterValues { it.isNotEmpty() }
        val ecus = (standardNow.keys + toyotaNow.keys).distinct().sortedBy { if (it == driver.header) 0 else 1 }
        for (ecu in ecus) {
            driver.setHeader(ecu)
            standardNow[ecu]?.let { readStandard(ecu, it) }
            toyotaNow[ecu]?.let { readToyota(ecu, it) }
        }

        // ── Slow work, spread out. The first cycle runs it all so the dash fills at once;
        // a backlog (several things due together) is drained two at a time.
        val budget = when {
            cycle == 0 -> tasks.size
            tasks.size > 3 -> 2
            else -> 1
        }
        var volts: Float? = null
        repeat(budget) {
            when (val task = tasks.removeFirstOrNull() ?: return@repeat) {
                is Task.AdapterVoltage -> volts = driver.readAdapterVoltage()
                is Task.Standard -> { driver.setHeader(task.ecu); readStandard(task.ecu, task.pids) }
                is Task.Toyota -> if (!isResting(task.ecu)) {
                    driver.setHeader(task.ecu)
                    readToyota(task.ecu, task.pids)
                }
            }
        }
        cycle++
        return volts
    }

    /** Adds what became due this cycle; something already waiting is not queued twice. */
    private fun queueDueTasks() {
        fun add(t: Task) { if (tasks.none { it.key == t.key }) tasks.addLast(t) }
        if (cycle % SLOW_EVERY == 0) {
            for ((ecu, pids) in slow.groupBy { it.ecu }) {
                val size = if (multiPid && ecu != BROADCAST) MULTI_MAX else 1
                pids.chunked(size).forEach { add(Task.Standard(ecu, it)) }
            }
            add(Task.AdapterVoltage)
        }
        val rpm = standard["010C"]?.takeIf { it.isOk }?.value
        if (maf != null && cycle % MAF_EVERY == 0 && (rpm == null || rpm >= 200f)) add(Task.Standard(maf.ecu, listOf(maf)))
        for ((ecu, pids) in toyotaByEcu) {
            if (isResting(ecu)) continue
            pids.filter { it.everyCycles > 1 && cycle % it.everyCycles == 0 }
                .groupBy { it.command }
                .forEach { (command, same) -> add(Task.Toyota(ecu, command, same)) }
        }
    }

    /** An ECU that missed 3 times in a row is left alone, except for a retry now and then. */
    private fun isResting(ecu: String) = (ecuMisses[ecu] ?: 0) >= 3 && cycle % RETRY_EVERY != 0

    private suspend fun readToyota(ecu: String, due: List<ToyotaPidDef>) {
        var anyOk = false
        for ((command, sameCommand) in due.groupBy { it.command }) {
            // A Toyota PID that times out must not end the session: it just reads as missing.
            val raw = try {
                driver.readPid(command)
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                null
            }
            for (pid in sameCommand) {
                val reading = decode(pid, raw)
                anyOk = anyOk || reading.isOk
                toyota[pid.name] = reading
            }
        }
        ecuMisses[ecu] = if (anyOk) 0 else (ecuMisses[ecu] ?: 0) + 1
    }

    private suspend fun readStandard(ecu: String, pids: List<PidDef>) {
        // Grouped only when talking to one ECU: on the 7DF broadcast several ECUs answer and
        // their multi-frame answers can interleave (headers off, they can't be told apart).
        if (!multiPid || pids.size < 2 || ecu == BROADCAST) {
            for (pid in pids) standard[pid.command] = decode(pid, driver.readPid(pid.command))
            return
        }
        for (chunk in pids.chunked(MULTI_MAX)) {
            val raw = driver.readPid("01" + chunk.joinToString("") { it.command.substring(2) })
            val lengths = chunk.associate { it.command.substring(2).toInt(16) to it.bytes }
            val data = ElmResponse.extractMultiPid(raw, lengths)
            if (data.isEmpty()) {
                // Grouped request refused? Read one by one; if that works, stop grouping.
                val singles = chunk.map { decode(it, driver.readPid(it.command)) }
                singles.forEach { standard[it.id] = it }
                if (singles.any { it.isOk }) multiPid = false
                continue
            }
            for (pid in chunk) {
                standard[pid.command] = decodeData(pid, data[pid.command.substring(2).toInt(16)], raw)
            }
        }
    }

    companion object {
        /** RPM, speed, throttle, load, pedal: what the needles show. */
        val FAST = setOf("010C", "010D", "0111", "0104", "0149")
        /** Other standard PIDs (temperatures, SoC, MAF…) are queued every this many cycles. */
        const val SLOW_EVERY = 12
        const val MAF = "0110"
        const val MAF_EVERY = 4
        /** OBD2 allows up to 6 PIDs in one Mode 01 request. */
        const val MULTI_MAX = 6
        const val RETRY_EVERY = 40
        private const val BROADCAST = "7DF"
    }
}
