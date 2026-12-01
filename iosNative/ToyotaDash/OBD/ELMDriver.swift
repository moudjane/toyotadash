import Foundation

/// ELM327 / OBD2 protocol layer over any `ELMTransport`. An actor: one command at a time.
actor ELMDriver {

    private let transport: ELMTransport

    /// ECU currently addressed (nil before the first `setHeader`).
    private(set) var header: String?

    /// CAN frames of each command's answer, learnt from its first reply (key = header + command).
    /// Appending that count to the request ("2198" → "21982") makes the ELM327 return as soon
    /// as the answer is complete instead of waiting for other ECUs: ~30 % less time per request.
    private var frameCounts: [String: Int] = [:]

    /// Silence after which the dongle is considered gone (ATZ can take ~1 s).
    static let answerTimeout: Duration = .seconds(8)

    init(transport: ELMTransport) { self.transport = transport }

    // MARK: Init

    /// Mandatory init sequence. Returns false when the dongle does not answer.
    func initialize() async -> Bool {
        do {
            let id = try await sendRaw("ATZ")
            if !id.uppercased().contains("ELM") { _ = try await sendRaw("ATZ") } // clones drop the first one
            for cmd in ["ATE0", "ATL0", "ATS0", "ATH0", "ATAT1", "ATSP0",
                        // Accept every diagnostic answer 7C0-7FF once for all, so switching
                        // ECU costs a single ATSH instead of ATSH + ATCRA.
                        "ATCF 7C0", "ATCM 7C0"] {
                _ = try await sendRaw(cmd)
            }
            header = nil
            frameCounts.removeAll()
            return true
        } catch {
            return false
        }
    }

    /// Battery voltage measured by the dongle itself (ATRV), e.g. 14.1.
    func readAdapterVoltage() async throws -> Double? {
        let raw = try await sendRaw("ATRV")
        let digits = raw.filter { $0.isNumber || $0 == "." }
        return Double(digits)
    }

    // MARK: PIDs

    /// Supported Mode 01 PID numbers of the ECU(s) currently addressed. Hybrids answer from
    /// several ECUs at once on the broadcast: their bitmasks are merged.
    func discoverSupportedPids() async throws -> Set<Int> {
        var supported = Set<Int>()
        var base = 0
        while base < 0xE0 {
            let raw = try await sendRaw("01" + ELMResponse.hex2(base))
            let answers = ELMResponse.extractAll(raw, mode: 0x41, pid: base).filter { $0.count >= 4 }
            if answers.isEmpty { break }
            var nextBlock = false
            for data in answers {
                supported.formUnion(Self.supportedInBlock(data, base: base))
                if data[3] & 0x01 != 0 { nextBlock = true } // PID base+0x20 exists
            }
            if !nextBlock { break }
            base += 0x20
        }
        return supported
    }

    /// Sends a command ("0105", "2181"…) and returns the raw answer, nil on NO DATA / error.
    func readPid(_ command: String) async throws -> String? {
        let key = "\(header ?? "-") \(command)"
        let frames = frameCounts[key]
        let raw = try await sendRaw(frames.map { command + String($0, radix: 16).uppercased() } ?? command)
        if ELMResponse.isError(raw) {
            frameCounts[key] = nil // relearn
            return nil
        }
        if frames == nil, let n = ELMResponse.frameCount(raw), (1...15).contains(n) { frameCounts[key] = n }
        return raw
    }

    // MARK: ECU targeting

    func setHeader(_ address: String) async throws {
        guard header != address else { return }
        _ = try await sendRaw("ATSH \(address)")
        header = address
    }

    func resetHeader() async throws { try await setHeader("7DF") }

    nonisolated func close() { transport.close() }

    // MARK: I/O

    private func sendRaw(_ command: String) async throws -> String {
        transport.clearInput() // leftovers of a timed-out answer would shift every answer by one
        try await transport.write(Data((command + "\r").utf8))
        return try await readUntilPrompt()
    }

    /// Reads until the ">" prompt, one line per CR (several ECUs or frames = several lines).
    private func readUntilPrompt() async throws -> String {
        var out = ""
        while true {
            guard let chunk = try await transport.read(timeout: Self.answerTimeout) else {
                throw ELMError("Pas de réponse du dongle ELM327")
            }
            for byte in chunk {
                switch byte {
                case UInt8(ascii: ">"): return out.trimmingCharacters(in: .whitespacesAndNewlines)
                case 0x0D, 0x0A: if !out.isEmpty, out.last != "\n" { out.append("\n") }
                default: out.append(Character(UnicodeScalar(byte)))
                }
            }
        }
    }

    /// PID numbers flagged in a 4-byte "supported PIDs" bitmask starting at `base`.
    static func supportedInBlock(_ data: [UInt8], base: Int) -> Set<Int> {
        var out = Set<Int>()
        for byteIndex in 0..<4 {
            for bit in (0...7).reversed() where data[byteIndex] & (1 << bit) != 0 {
                out.insert(base + byteIndex * 8 + (8 - bit))
            }
        }
        return out
    }
}
