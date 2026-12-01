package com.moudjane.toyotadash.core.elm

import kotlinx.coroutines.CancellationException

/**
 * ELM327 / OBD2 protocol layer, over any [ElmTransport].
 *
 *  - initialize()           → ELM327 init sequence
 *  - discoverSupportedPids  → supported Mode 01 PID numbers
 *  - readPid()              → send a command, return the raw response
 *  - setHeader/resetHeader  → target a specific ECU (Toyota enhanced PIDs)
 *
 * Pure Kotlin: threading is the transport's business.
 */
class ObdDriver(private val transport: ElmTransport) {

    /** Last header set with ATSH, to skip redundant commands (each costs a BLE round trip). */
    private var currentHeader: String? = null

    /**
     * Number of CAN frames each command's answer takes, learnt from its first reply (key =
     * header + command). Appending that count to the request ("2198" → "21982") makes the
     * ELM327 return as soon as the answer is complete, instead of waiting out its timeout in
     * case another ECU replies: ~30 % less time per request, measured on the car.
     */
    private val frameCounts = HashMap<String, Int>()

    // ── Init ─────────────────────────────────────────────────────────────────

    /** Mandatory ELM327 init sequence before any OBD2 communication. Returns true on success. */
    suspend fun initialize(): Boolean = try {
        val id = sendRaw("ATZ")   // Full reset, answers "ELM327 vX.X"
        if (!id.uppercase().contains("ELM")) sendRaw("ATZ") // Some clones drop the first one
        sendRaw("ATE0")  // Echo off
        sendRaw("ATL0")  // Linefeeds off
        sendRaw("ATS0")  // Spaces off — bytes are concatenated without spaces
        sendRaw("ATH0")  // Headers off — hides CAN addresses in responses
        sendRaw("ATAT1") // Adaptive timing — shorter waits once the ECU timing is learnt
        sendRaw("ATSP0") // Auto-detect OBD2 protocol (ISO 15765-4 CAN for Toyota)
        // Listen to every diagnostic answer, 7C0-7FF (engine 7E8, hybrid 7EA, meter 7C8…),
        // once for all: switching ECU then costs a single ATSH instead of ATSH + ATCRA.
        sendRaw("ATCF 7C0")
        sendRaw("ATCM 7C0")
        currentHeader = null
        frameCounts.clear()
        true
    } catch (e: CancellationException) {
        throw e
    } catch (e: Exception) {
        false
    }

    /** Reads the battery voltage measured by the dongle itself (ATRV), e.g. 14.1. */
    suspend fun readAdapterVoltage(): Float? =
        VOLTS.find(sendRaw("ATRV"))?.groupValues?.get(1)?.toFloatOrNull()

    // ── PID discovery ────────────────────────────────────────────────────────

    /**
     * Asks the ECUs which Mode 01 PIDs they support.
     *
     * OBD2 uses PIDs "00", "20", "40"… as bitmasks: the response to "0100" is a 32-bit
     * integer where each bit = one supported PID (01-20). Hybrids answer from several
     * ECUs at once, so the bitmasks of every responding ECU are merged.
     * Returns supported PID numbers as 2-char hex strings (e.g. "05").
     */
    suspend fun discoverSupportedPids(): Set<String> {
        val supported = mutableSetOf<String>()
        var base = 0
        while (base < 0xE0) {
            val raw = sendRaw("01" + base.hex(2))
            val answers = ElmResponse.extractAllData(raw, 0x41, base).filter { it.size >= 4 }
            if (answers.isEmpty()) break
            var nextBlock = false
            for (data in answers) {
                supported += supportedInBlock(data, base)
                // Last bit of the block says whether the next block (PID 20, 40, 60…) exists.
                if (data[3].toInt() and 0x01 != 0) nextBlock = true
            }
            if (!nextBlock) break
            base += 0x20
        }
        return supported
    }

    // ── PID read ─────────────────────────────────────────────────────────────

    /**
     * Sends an OBD2 command (e.g. "0105") and returns the raw response, or null on error.
     * Once the size of the answer is known, the request carries it (see [frameCounts]).
     */
    suspend fun readPid(command: String): String? {
        val key = "$currentHeader $command"
        val frames = frameCounts[key]
        val raw = sendRaw(if (frames != null) command + frames.toString(16).uppercase() else command)
        if (ElmResponse.isError(raw)) {
            frameCounts.remove(key) // relearn: maybe the answer changed shape
            return null
        }
        if (frames == null) ElmResponse.frameCount(raw)?.takeIf { it in 1..15 }?.let { frameCounts[key] = it }
        return raw
    }

    // ── ECU targeting (Toyota enhanced) ──────────────────────────────────────

    /** Sets the CAN header to target a specific ECU for subsequent commands. */
    suspend fun setHeader(address: String) {
        if (currentHeader == address) return
        sendRaw("ATSH $address") // answers are already accepted by the 7C0-7FF filter (initialize)
        currentHeader = address
    }

    /** ECU currently addressed (null before the first [setHeader]). */
    val header: String? get() = currentHeader

    /** Resets the header back to the standard broadcast address (7DF). */
    suspend fun resetHeader() = setHeader("7DF")

    fun close() = transport.close()

    // ── Private helpers ───────────────────────────────────────────────────────

    /** Sends a command and reads the response until the ELM327 ">" prompt. */
    private suspend fun sendRaw(command: String): String {
        // Drop leftovers of a previous, timed-out answer so responses never shift by one.
        transport.clearInput()
        transport.write("$command\r".encodeToByteArray())
        return readUntilPrompt()
    }

    /** Reads until ">", keeping one response line per "\n" (several ECUs or frames = several lines). */
    private suspend fun readUntilPrompt(): String {
        val sb = StringBuilder()
        while (true) {
            val chunk = transport.read(ANSWER_TIMEOUT_MS) ?: throw ElmException("No answer from ELM327")
            for (byte in chunk) {
                when (val ch = (byte.toInt() and 0xFF).toChar()) {
                    '>' -> return sb.toString().trim()
                    '\r', '\n' -> if (sb.isNotEmpty() && sb.last() != '\n') sb.append('\n')
                    else -> sb.append(ch)
                }
            }
        }
    }

    internal companion object {
        /** Silence after which the dongle is considered gone (ATZ can take ~1 s, ECUs less). */
        const val ANSWER_TIMEOUT_MS = 8000L
        private val VOLTS = Regex("""(\d+(\.\d+)?)\s*V""")

        /** PID numbers flagged in a 4-byte "supported PIDs" bitmask starting at [base]. */
        fun supportedInBlock(data: ByteArray, base: Int): Set<String> {
            val out = mutableSetOf<String>()
            for (byteIdx in 0 until 4) {
                val byte = data[byteIdx].toInt() and 0xFF
                for (bit in 7 downTo 0) {
                    if (byte and (1 shl bit) != 0) out += (base + byteIdx * 8 + (8 - bit)).hex(2)
                }
            }
            return out
        }
    }
}
