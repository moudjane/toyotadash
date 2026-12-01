import Foundation
import Testing
@testable import ToyotaDash

/// Scripted ELM327: `answer` maps a command to its response (nil = silence). Records what was sent.
final class FakeELM: ELMTransport, @unchecked Sendable {
    private let lock = NSLock()
    private var pending: [Data] = []
    private var _sent: [String] = []
    private let answer: @Sendable (String) -> String?

    init(answer: @escaping @Sendable (String) -> String? = FakeELM.defaultAnswer) { self.answer = answer }

    var sent: [String] { lock.withLock { _sent } }
    func clearSent() { lock.withLock { _sent.removeAll() } }

    static let defaultAnswer: @Sendable (String) -> String? = { cmd in
        switch cmd {
        case "ATZ": "ELM327 v1.5"
        case "ATRV": "14.1V"
        case _ where cmd.hasPrefix("AT"): "OK"
        default: "NO DATA"
        }
    }

    func write(_ data: Data) async throws {
        let cmd = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .newlines)
        lock.withLock {
            _sent.append(cmd)
            if let a = answer(cmd) { pending.append(Data((a + "\r\r>").utf8)) }
        }
    }
    func read(timeout: Duration) async throws -> Data? { lock.withLock { pending.isEmpty ? nil : pending.removeFirst() } }
    func clearInput() { lock.withLock { pending.removeAll() } }
    func close() {}
}

/// Real answers read on the car (Yaris III 100h).
enum Frames {
    static let hv2181 = "01A\n0:618133333333\n1:336C3343333333\n2:1A335C33433333\n3:3333ADEB064000"
    static let hv2198 = "00A\n0:619880925D9E\n1:006C8C4E000000"
    static let fastGroup = "00C\n0:410C00000D00\n1:11310400492800"
}

struct ELMResponseTests {
    @Test func singleFrame() {
        #expect(ELMResponse.extractData("41057B", mode: 0x41, pid: 0x05) == [0x7B])
    }

    @Test func multiFrameIsReassembledAndCutToLength() {
        let data = ELMResponse.extractData(Frames.hv2181, mode: 0x61, pid: 0x81)
        #expect(data?.count == 24) // 0x1A = 26 bytes, minus 61 81
    }

    @Test func multiPidAnswerIsSplitByLength() {
        let d = ELMResponse.extractMulti(Frames.fastGroup, lengths: [0x0C: 2, 0x0D: 1, 0x11: 1, 0x04: 1, 0x49: 1])
        #expect(d[0x0C] == [0, 0])
        #expect(d[0x11] == [0x31])
        #expect(d[0x49] == [0x28])
    }

    @Test func frameCount() {
        #expect(ELMResponse.frameCount("410D2A") == 1)
        #expect(ELMResponse.frameCount(Frames.hv2181) == 4)
        #expect(ELMResponse.frameCount("414C32\n415B76") == nil) // two ECUs
    }

    @Test func errors() {
        #expect(ELMResponse.isError("NO DATA"))
        #expect(ELMResponse.isError("CAN ERROR"))
        #expect(!ELMResponse.isError("410D2A"))
    }
}

struct PIDTests {
    func toyota(_ name: String) -> ToyotaPID { ToyotaPIDs.all.first { $0.name == name }! }

    @Test func standardFormulas() {
        let rpm = StandardPIDs.all.first { $0.command == "010C" }!
        #expect(rpm.reading(raw: "410C1AF8").value == 1726)
        let soc = StandardPIDs.all.first { $0.command == "015B" }!
        #expect(abs(soc.reading(raw: "415B99").value! - 60) < 0.01)
    }

    @Test func hybridBattery() {
        let pack = toyota("Tension batterie HV").reading(raw: Frames.hv2181).value!
        let blocks = (1...10).map { toyota("Bloc \($0)").reading(raw: Frames.hv2181).value! }
        #expect(abs(pack - blocks.reduce(0, +)) < 0.2) // pack = sum of the blocks
        let amps = toyota("Courant batterie HV").reading(raw: Frames.hv2198).value!
        #expect(abs(amps - 1.46) < 0.01) // 0x8092 − 32768 = 146 → 1.46 A
    }

    @Test func fuelLevelFromTheMeter() {
        // 0x16 = 22 → 11 L of a 36 L tank.
        #expect(abs(toyota("Niveau essence").reading(raw: "612916").value! - 30.56) < 0.01)
        #expect(toyota("Niveau essence").reading(raw: "7F2112").value == nil)
    }
}

struct DriverTests {
    @Test func answerSizeIsLearntThenSent() async throws {
        let elm = FakeELM { cmd in
            switch cmd {
            case "2181", "21814": Frames.hv2181
            case "010D", "010D1": "410D2A"
            default: FakeELM.defaultAnswer(cmd)
            }
        }
        let d = ELMDriver(transport: elm)
        try await d.setHeader("7E2")
        _ = try await d.readPid("2181")
        _ = try await d.readPid("2181")
        try await d.setHeader("7DF")
        _ = try await d.readPid("010D")
        _ = try await d.readPid("010D")
        #expect(elm.sent.filter { !$0.hasPrefix("AT") } == ["2181", "21814", "010D", "010D1"])
    }

    @Test func headerIsSentOnlyWhenItChanges() async throws {
        let elm = FakeELM()
        let d = ELMDriver(transport: elm)
        try await d.setHeader("7E2")
        try await d.setHeader("7E2")
        try await d.setHeader("7C0")
        #expect(elm.sent == ["ATSH 7E2", "ATSH 7C0"])
    }

    @Test func sessionRoutesPidsHybridFirst() async throws {
        let header = LockedBox("7DF")
        let elm = FakeELM { cmd in
            if cmd.hasPrefix("ATSH ") { header.value = String(cmd.dropFirst(5)) }
            guard cmd == "0100" else { return FakeELM.defaultAnswer(cmd) }
            return switch header.value {
            case "7E0": "410008080000" // engine: 05 and 0D
            case "7E2": "410000080000" // hybrid: 0D only
            default: "410008080000"
            }
        }
        let pids = try await openSession(ELMDriver(transport: elm))
        #expect(Dictionary(uniqueKeysWithValues: pids.map { ($0.command, $0.ecu) }) == ["0105": "7E0", "010D": "7E2"])
    }
}

struct PollerTests {
    func routed(_ cmds: [String], _ ecu: String) -> [StandardPID] {
        StandardPIDs.all.filter { cmds.contains($0.command) }.map { var p = $0; p.ecu = ecu; return p }
    }

    @Test func needlesAreReadInOneGroupedRequest() async throws {
        let elm = FakeELM { $0 == "01040C0D1149" ? Frames.fastGroup : FakeELM.defaultAnswer($0) }
        let poller = DashPoller(driver: ELMDriver(transport: elm),
                                standardPids: routed(["0104", "010C", "010D", "0111", "0149"], "7E0"), toyotaPids: [])
        try await poller.pollOnce()
        #expect(elm.sent.filter { $0.hasPrefix("01") }.count == 1)
        let v = DashValues.from(standard: poller.snapshot().standard, toyota: [])
        #expect(v.speed == 0)
        #expect(abs(v.pedal! - 15.7) < 0.1)
    }

    @Test func slowPidsAreSpreadNotBurst() async throws {
        let elm = FakeELM { $0.hasPrefix("01") ? "41" + $0.dropFirst(2).prefix(2) + "00" : FakeELM.defaultAnswer($0) }
        let poller = DashPoller(driver: ELMDriver(transport: elm),
                                standardPids: routed(["010D", "0105", "0146"], "7E2"), toyotaPids: [])
        for _ in 0..<DashPoller.slowEvery { try await poller.pollOnce() }
        elm.clearSent()
        try await poller.pollOnce() // the slow group is due again: it runs alone after the needles
        #expect(elm.sent.filter { $0.hasPrefix("01") } == ["010D1", "0105461"])
    }

    @Test func silentECURests() async throws {
        let elm = FakeELM()
        let poller = DashPoller(driver: ELMDriver(transport: elm), standardPids: [])
        try await poller.pollOnce()
        elm.clearSent()
        for _ in 0..<9 { try await poller.pollOnce() }
        let hybrid: Set<String> = ["2198", "2181", "2187", "2161", "2162"]
        #expect(elm.sent.filter(hybrid.contains).isEmpty)
    }
}

struct TripTests {
    func frame(speed: Double? = nil, rpm: Double? = nil, soc: Double? = nil, volt: Double? = nil,
               amp: Double? = nil, fuel: Double? = nil, maf: Double? = nil) -> DashValues {
        DashValues(speed: speed, rpm: rpm, fuel: fuel, soc: soc, hvVolt: volt, hvAmp: amp,
                   fuelRate: DashValues.fuelRate(rpm: rpm, maf: maf))
    }

    func drive(_ acc: inout TripAccumulator, from: Int, seconds: Int, _ f: DashValues) {
        for s in from..<(from + seconds) { acc.add(Date(timeIntervalSince1970: Double(s)), f) }
    }

    @Test func distanceAndEVShare() {
        var acc = TripAccumulator(start: Date(timeIntervalSince1970: 0))
        drive(&acc, from: 0, seconds: 1801, frame(speed: 60, rpm: 2000)) // 30 km
        drive(&acc, from: 1801, seconds: 600, frame(speed: 36, rpm: 0))   // 6 km EV
        let s = acc.current
        #expect(abs(s.distanceKm - 36) < 0.05)
        #expect(abs(s.evKm - 6) < 0.05)
        #expect(abs(s.avgSpeed! - 54) < 0.2)
    }

    @Test func fuelFromMAFAndZeroWithEngineOff() {
        var acc = TripAccumulator(start: Date(timeIntervalSince1970: 0))
        let maf = 14.7 * 740 / 3600 // exactly 1 L/h of petrol
        drive(&acc, from: 0, seconds: 3601, frame(speed: 50, rpm: 1500, maf: maf))
        drive(&acc, from: 3601, seconds: 600, frame(speed: 20, rpm: 0, maf: maf))
        #expect(acc.current.fuelSource == .maf)
        #expect(abs(acc.current.fuelUsedL - 1) < 0.01)
    }

    @Test func tankIsTheFallback() {
        var acc = TripAccumulator(start: Date(timeIntervalSince1970: 0), tankLitres: 36)
        drive(&acc, from: 0, seconds: 600, frame(speed: 80, fuel: 50))
        acc.add(Date(timeIntervalSince1970: 600), frame(speed: 80, fuel: 45))
        #expect(acc.current.fuelSource == .tank)
        #expect(abs(acc.current.fuelUsedL - 1.8) < 0.01)
    }

    @Test func batteryEnergySplit() {
        var acc = TripAccumulator(start: Date(timeIntervalSince1970: 0))
        drive(&acc, from: 0, seconds: 3601, frame(volt: 200, amp: 10))    // 2 kW
        drive(&acc, from: 3601, seconds: 1800, frame(volt: 200, amp: -20)) // −4 kW
        #expect(abs(acc.current.kwhOut - 2) < 0.01)
        #expect(abs(acc.current.kwhRegen - 2) < 0.01)
    }

    @Test func gapsAreNotStretched() {
        var acc = TripAccumulator(start: Date(timeIntervalSince1970: 0))
        acc.add(Date(timeIntervalSince1970: 0), frame(speed: 100))
        acc.add(Date(timeIntervalSince1970: 600), frame(speed: 100))
        #expect(abs(acc.current.distanceKm - 100 * 5 / 3600) < 0.001)
    }

    @Test func longTripsStayBounded() {
        var acc = TripAccumulator(start: Date(timeIntervalSince1970: 0))
        drive(&acc, from: 0, seconds: 4 * 3600, frame(speed: 50))
        #expect(acc.points.count <= TripAccumulator.maxPoints)
    }

    @Test func shortBlipsAreNotKept() {
        var acc = TripAccumulator(start: Date(timeIntervalSince1970: 0))
        drive(&acc, from: 0, seconds: 20, frame(speed: 0))
        #expect(!acc.current.isMeaningful)
    }
}

final class LockedBox<T>: @unchecked Sendable {
    private let lock = NSLock()
    private var _value: T
    init(_ v: T) { _value = v }
    var value: T {
        get { lock.withLock { _value } }
        set { lock.withLock { _value = newValue } }
    }
}
