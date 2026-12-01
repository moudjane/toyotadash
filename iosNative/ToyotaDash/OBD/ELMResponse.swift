import Foundation

/// Parsing of raw ELM327 answers (headers off, spaces off). No I/O, unit tested.
enum ELMResponse {

    /// NO DATA, CAN ERROR, "?"… : the request reached the dongle but got no usable answer.
    static func isError(_ raw: String) -> Bool {
        let up = raw.uppercased().filter { !$0.isWhitespace }
        return up.isEmpty
            || up.contains("NODATA")
            || up.contains("ERROR")
            || up.contains("UNABLETOCONNECT")
            || up.contains("STOPPED")
            || up.contains("BUSBUSY")
            || up == "?"
    }

    /// Data bytes of the first answer to a request ("41057B" for 0105 → [0x7B]).
    static func extractData(_ raw: String?, mode: Int, pid: Int) -> [UInt8]? {
        extractAll(raw, mode: mode, pid: pid).first
    }

    /// Every answer to the request, one per responding ECU. Multi-frame answers are reassembled.
    static func extractAll(_ raw: String?, mode: Int, pid: Int) -> [[UInt8]] {
        let prefix = hex2(mode) + hex2(pid)
        return messages(raw).compactMap { msg in
            guard let r = msg.range(of: prefix) else { return nil }
            return hexBytes(String(msg[r.upperBound...]))
        }
    }

    /// Answer to a multi-PID request ("010C0D11" → "410C1AF80D2A1133"): the data of each PID,
    /// cut using its known length (`lengths`: PID number → data bytes). Stops at an unknown PID.
    static func extractMulti(_ raw: String?, lengths: [Int: Int]) -> [Int: [UInt8]] {
        var out: [Int: [UInt8]] = [:]
        for msg in messages(raw) where msg.hasPrefix("41") {
            guard let b = hexBytes(String(msg.dropFirst(2))) else { continue }
            var i = 0
            while i < b.count {
                let pid = Int(b[i])
                guard let len = lengths[pid], i + 1 + len <= b.count else { break }
                out[pid] = Array(b[(i + 1)..<(i + 1 + len)])
                i += 1 + len
            }
        }
        return out
    }

    /// CAN frames the answer took, when a single ECU answered (1, or 4 for "0:…3:").
    /// Nil when several ECUs answered: the count would not tell the ELM327 when it's complete.
    static func frameCount(_ raw: String?) -> Int? {
        guard let raw else { return nil }
        let lines = dataLines(raw)
        let frames = lines.filter(isFrameLine)
        if frames.isEmpty { return lines.count == 1 ? 1 : nil }
        let starts = frames.filter { $0.hasPrefix("0:") }.count
        let strays = lines.filter { !isFrameLine($0) && $0.count > 3 }.count
        return starts == 1 && strays == 0 ? frames.count : nil
    }

    // MARK: - Helpers

    private static func dataLines(_ raw: String) -> [String] {
        raw.uppercased()
            .split(whereSeparator: { $0 == "\n" || $0 == "\r" })
            .map { $0.filter { !$0.isWhitespace } }
            .filter { !$0.isEmpty && !$0.hasPrefix("SEARCHING") }
    }

    /// "0:410C1A" style line of an ISO-TP multi-frame answer.
    private static func isFrameLine(_ line: String) -> Bool {
        let c = Array(line)
        return c.count >= 3 && c[0].isHexDigit && c[1] == ":" && c[2...].allSatisfy(\.isHexDigit)
    }

    /// One hex string per answer. Multi-frame: "00C" (byte count), "0:…", "1:…" are joined
    /// and cut to the byte count (drops the padding).
    static func messages(_ raw: String?) -> [String] {
        guard let raw, !isError(raw) else { return [] }
        let lines = dataLines(raw)
        guard lines.contains(where: isFrameLine) else { return lines }

        var result: [String] = []
        var joined = ""
        var length: Int?
        var pendingLength: Int?
        func flush() {
            guard !joined.isEmpty else { return }
            if let l = length, l * 2 <= joined.count {
                result.append(String(joined.prefix(l * 2)))
            } else {
                result.append(joined)
            }
            joined = ""
        }
        for line in lines {
            if isFrameLine(line) {
                if line.hasPrefix("0:") { flush(); length = pendingLength; pendingLength = nil }
                joined += line.dropFirst(2)
            } else if line.count <= 3 {
                pendingLength = Int(line, radix: 16) // byte count line
            } else {
                result.append(line) // a single-frame answer from another ECU
            }
        }
        flush()
        return result
    }

    static func hexBytes(_ hex: String) -> [UInt8]? {
        guard hex.allSatisfy(\.isHexDigit) else { return nil }
        let chars = Array(hex)
        return stride(from: 0, to: chars.count - 1, by: 2).compactMap {
            UInt8(String(chars[$0...$0 + 1]), radix: 16)
        }
    }

    static func hex2(_ v: Int) -> String { String(format: "%02X", v) }
    static func hex3(_ v: Int) -> String { String(format: "%03X", v) }
}
