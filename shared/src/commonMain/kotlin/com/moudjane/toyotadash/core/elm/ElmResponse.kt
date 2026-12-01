package com.moudjane.toyotadash.core.elm

/** Parsing of raw ELM327 answers (headers off, spaces off). No I/O, easy to test. */
object ElmResponse {

    private val WHITESPACE = Regex("\\s")
    private val FRAME_LINE = Regex("^([0-9A-F]):([0-9A-F]+)$")

    /**
     * Extracts the data bytes of the first answer to a request.
     *
     * Example: response "41057B" for command "0105"
     *   response mode = 0x41 (= 0x40 + 0x01), PID = 0x05, data = [0x7B] = 123 → 83 °C
     */
    fun extractData(raw: String?, responseMode: Int, pid: Int): ByteArray? =
        extractAllData(raw, responseMode, pid).firstOrNull()

    /**
     * Every answer to the request, one ByteArray per responding ECU. Multi-frame
     * responses (Toyota 2181…) are reassembled from their "0:", "1:"… lines.
     */
    fun extractAllData(raw: String?, responseMode: Int, pid: Int): List<ByteArray> {
        val prefix = responseMode.hex(2) + pid.hex(2)
        return messages(raw).mapNotNull { msg ->
            val start = msg.indexOf(prefix)
            if (start < 0) return@mapNotNull null
            hexBytes(msg.substring(start + prefix.length))
        }
    }

    /**
     * Answer to a multi-PID request ("010C0D11" → "410C1AF80D2A1133"): the data of each PID,
     * cut using its known length ([lengths]: PID number → data bytes). Merges every ECU's
     * answer. Stops at an unknown PID (padding, or a PID the caller didn't ask for).
     */
    fun extractMultiPid(raw: String?, lengths: Map<Int, Int>): Map<Int, ByteArray> {
        val out = LinkedHashMap<Int, ByteArray>()
        for (msg in messages(raw)) {
            if (!msg.startsWith("41")) continue
            val b = hexBytes(msg.substring(2)) ?: continue
            var i = 0
            while (i < b.size) {
                val pid = b[i].toInt() and 0xFF
                val len = lengths[pid] ?: break
                if (i + 1 + len > b.size) break
                out[pid] = b.copyOfRange(i + 1, i + 1 + len)
                i += 1 + len
            }
        }
        return out
    }

    /**
     * How many CAN frames the answer took, when a single ECU answered (1 for a single frame,
     * 4 for a 0:…3: multi-frame). Null when several ECUs answered: then the count would not
     * tell the ELM327 when the answer is complete.
     */
    fun frameCount(raw: String?): Int? {
        val lines = dataLines(raw ?: return null)
        val frames = lines.filter { FRAME_LINE.matches(it) }
        if (frames.isEmpty()) return if (lines.size == 1) 1 else null
        val starts = frames.count { it.startsWith("0:") }
        val strays = lines.count { !FRAME_LINE.matches(it) && it.length > 3 }
        return if (starts == 1 && strays == 0) frames.size else null
    }

    private fun dataLines(raw: String): List<String> = raw.uppercase().lines()
        .map { it.replace(WHITESPACE, "") }
        .filter { it.isNotEmpty() && !it.startsWith("SEARCHING") }

    /**
     * One hex string per answer. ISO-TP multi-frame with headers off: "00C" (byte count),
     * "0:410C...", "1:..." — frames are joined and cut to the byte count (drops padding).
     */
    private fun messages(raw: String?): List<String> {
        if (raw == null || isError(raw)) return emptyList()
        val lines = dataLines(raw)
        if (lines.none { FRAME_LINE.matches(it) }) return lines
        val result = mutableListOf<String>()
        val joined = StringBuilder()
        var length: Int? = null
        var pendingLength: Int? = null
        fun flush() {
            if (joined.isEmpty()) return
            val l = length
            result += if (l != null && l * 2 <= joined.length) joined.substring(0, l * 2) else joined.toString()
            joined.clear()
        }
        for (line in lines) {
            val m = FRAME_LINE.matchEntire(line)
            when {
                m != null -> {
                    if (m.groupValues[1] == "0") { flush(); length = pendingLength; pendingLength = null }
                    joined.append(m.groupValues[2])
                }
                line.length <= 3 -> pendingLength = line.toIntOrNull(16) // byte count line
                else -> result += line // a single-frame answer from another ECU
            }
        }
        flush()
        return result
    }

    private fun hexBytes(hex: String): ByteArray? {
        if (!hex.all { it in '0'..'9' || it in 'A'..'F' }) return null
        return hex.chunked(2).filter { it.length == 2 }.map { it.toInt(16).toByte() }.toByteArray()
    }

    /** NO DATA, CAN ERROR, "?"… : the request reached the dongle but got no usable answer. */
    fun isError(raw: String): Boolean {
        val up = raw.uppercase().replace(WHITESPACE, "")
        return up.isEmpty()
            || up.contains("NODATA")
            || up.contains("ERROR")
            || up.contains("UNABLETOCONNECT")
            || up.contains("STOPPED")
            || up.contains("BUSBUSY")
            || up == "?"
    }
}
