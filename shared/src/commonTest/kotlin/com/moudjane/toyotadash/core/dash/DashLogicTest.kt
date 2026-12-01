package com.moudjane.toyotadash.core.dash

import com.moudjane.toyotadash.core.FakeElm
import com.moudjane.toyotadash.core.Frames
import com.moudjane.toyotadash.core.elm.ObdDriver
import com.moudjane.toyotadash.core.pid.StandardPids
import com.moudjane.toyotadash.core.pid.ToyotaHybridPids
import kotlinx.coroutines.test.runTest
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertTrue
import kotlin.test.Test

class DashLogicTest {

    @Test fun `regen only when the engine is off`() {
        assertEquals(HybridState.REGEN, HybridState.from(rpm = 0f, speed = 50f, amps = -20f))
        // Engine running + negative current = the engine charges the battery, not regen.
        assertEquals(HybridState.HYBRID, HybridState.from(rpm = 1500f, speed = 50f, amps = -20f))
        assertEquals(HybridState.EV, HybridState.from(rpm = 0f, speed = 20f, amps = 15f))
        assertEquals(HybridState.READY, HybridState.from(rpm = null, speed = 0f, amps = null))
    }

    @Test fun `energy flows`() {
        val charging = EnergyFlows.from(rpm = 1500f, speed = 50f, amps = -10f)
        assertTrue(charging.engineToWheels && charging.engineToBattery)
        assertFalse(charging.wheelsToBattery)

        val braking = EnergyFlows.from(rpm = 0f, speed = 50f, amps = -10f)
        assertTrue(braking.wheelsToBattery)
        assertFalse(braking.engineToBattery)
    }

    @Test fun `drive select mapping`() {
        assertEquals(DriveSelect.ECO, DriveSelect.fromHeadUnit(1))
        assertEquals(DriveSelect.EV, DriveSelect.fromHeadUnit(3))
        assertEquals(DriveSelect.UNKNOWN, DriveSelect.fromHeadUnit(null))
        assertEquals(DriveSelect.UNKNOWN, DriveSelect.fromHeadUnit(9))
    }

    @Test fun `poller reads Toyota data and shares one request per command`() = runTest {
        val elm = FakeElm { cmd ->
            when (cmd) {
                "010D" -> "410D2A"
                "2181" -> Frames.HV_2181
                "2198" -> Frames.HV_2198
                "2187" -> Frames.HV_2187
                else -> FakeElm.defaultAnswer(cmd)
            }
        }
        val poller = DashPoller(ObdDriver(elm), listOf(StandardPids.VEHICLE_SPEED))
        assertEquals(14.1f, poller.pollOnce()!!, 0.001f)
        assertEquals(1, elm.sent.count { it == "2181" }) // voltage + 10 blocks from one request
        assertEquals(1, elm.sent.count { it == "2187" })
    }

    @Test fun `silent ECU is skipped after three misses`() = runTest {
        val elm = FakeElm()
        val poller = DashPoller(ObdDriver(elm), emptyList())
        poller.pollOnce() // first cycle: everything is asked once, all NO DATA
        elm.sent.clear()
        repeat(9) { poller.pollOnce() }
        // 3 misses in a row: the hybrid ECU rests until cycle 40.
        val hybrid = setOf("2198", "2181", "2187", "2161", "2162")
        assertEquals(0, elm.sent.count { it in hybrid })
    }

    @Test fun `standard PIDs are read in one grouped request`() = runTest {
        val elm = FakeElm { cmd ->
            when (cmd) {
                // Real answer from the car (01/12/2026): RPM 0, speed 0, throttle 19 %, load 0, pedal 16 %.
                "010C0D110449" -> "00C\n0:410C00000D00\n1:11310400492800"
                else -> FakeElm.defaultAnswer(cmd)
            }
        }
        val pids = listOf(StandardPids.ENGINE_RPM, StandardPids.VEHICLE_SPEED, StandardPids.THROTTLE_POS,
            StandardPids.ENGINE_LOAD, StandardPids.ACCEL_PEDAL_D).map { it.copy(ecu = "7E0") }
        val poller = DashPoller(ObdDriver(elm), pids, toyotaPids = emptyList())
        val snap = firstSnapshot(poller)
        assertEquals(1, elm.sent.count { it.startsWith("01") })
        val v = DashValues.from(snap.standard, emptyList())
        assertEquals(0f, v.speed)
        assertEquals(0f, v.rpm)
        assertEquals(15.7f, v.pedal!!, 0.1f) // 0x28 = 40 → 15.7 %
        assertEquals(19.2f, snap.standard.first { it.id == "0111" }.value, 0.1f)
    }

    private class Stop(val snap: DashPoller.Snapshot) : Exception()

    /** Runs the poller for exactly one cycle and returns what it produced. */
    private suspend fun firstSnapshot(poller: DashPoller): DashPoller.Snapshot =
        (runCatching { poller.run { throw Stop(it) } }.exceptionOrNull() as Stop).snap

    @Test fun `grouped requests fall back to single PIDs when refused`() = runTest {
        val elm = FakeElm { cmd ->
            when (cmd) {
                "010C", "010C1" -> "410C1AF8"
                "010D", "010D1" -> "410D2A"
                else -> FakeElm.defaultAnswer(cmd) // the grouped "010C0D" gets NO DATA
            }
        }
        val pids = listOf(StandardPids.ENGINE_RPM, StandardPids.VEHICLE_SPEED).map { it.copy(ecu = "7E0") }
        val poller = DashPoller(ObdDriver(elm), pids, emptyList())
        poller.pollOnce()
        poller.pollOnce()
        assertEquals(1, elm.sent.count { it == "010C0D" }) // tried once, then single PIDs only
    }

    @Test fun `slow PIDs are spread over the next cycles`() = runTest {
        val elm = FakeElm { cmd -> if (cmd.startsWith("01")) "41" + cmd.substring(2, 4) + "00" else FakeElm.defaultAnswer(cmd) }
        val std = listOf(StandardPids.VEHICLE_SPEED, StandardPids.COOLANT_TEMP, StandardPids.AMBIENT_TEMP)
            .map { it.copy(ecu = "7E2") }
        val poller = DashPoller(ObdDriver(elm), std, emptyList())
        repeat(DashPoller.SLOW_EVERY) { poller.pollOnce() }
        elm.sent.clear()
        // Cycle 12 queues the slow group again: it runs alone after the needles, not in a burst.
        poller.pollOnce()
        assertEquals(listOf("010D1", "0105461"), elm.sent.filter { it.startsWith("01") })
    }

    @Test fun `broadcast PIDs are never grouped`() = runTest {
        val elm = FakeElm()
        val poller = DashPoller(ObdDriver(elm), listOf(StandardPids.ENGINE_RPM, StandardPids.VEHICLE_SPEED), emptyList())
        poller.pollOnce()
        assertEquals(listOf("010C", "010D"), elm.sent.filter { it.startsWith("01") })
    }

    @Test fun `each ECU is visited once per cycle`() = runTest {
        val elm = FakeElm()
        val std = listOf(StandardPids.ENGINE_RPM.copy(ecu = "7E0"), StandardPids.HYBRID_SOC.copy(ecu = "7E2"))
        val poller = DashPoller(ObdDriver(elm), std, listOf(ToyotaHybridPids.HV_CURRENT))
        poller.pollOnce()
        poller.pollOnce()
        // Cycle 2 starts on 7E2, where cycle 1 ended: one ATSH saved.
        assertEquals(listOf("ATSH 7E0", "ATSH 7E2", "ATSH 7E0"), elm.sent.filter { it.startsWith("ATSH") })
    }
}
