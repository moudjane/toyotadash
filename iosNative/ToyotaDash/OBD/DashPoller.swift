import Foundation

/// Brings the ELM327 up and finds which standard PIDs the car answers, and which ECU to ask
/// for each. `onStep` receives user-facing progress messages.
func openSession(_ driver: ELMDriver, onStep: @Sendable (String) -> Void = { _ in }) async throws -> [StandardPID] {
    onStep("Initialisation ELM327…")
    guard await driver.initialize() else { throw ELMError("Le dongle ne répond pas (ELM327)") }

    onStep("Recherche du protocole véhicule…")
    let supported = try await driver.discoverSupportedPids() // broadcast: also locks the protocol
    guard !supported.isEmpty else { throw ELMError("La voiture ne répond pas — moteur allumé / READY ?") }

    // Which ECU answers which PID, asked one ECU at a time. Hybrid first: it serves the needle
    // PIDs and every Toyota PID, so the fast loop never switches ECU (an ATSH costs a full
    // ~60 ms round trip with a BLE dongle). Asking ECUs directly also avoids two ECUs'
    // multi-frame answers interleaving, which can't be untangled with headers off.
    onStep("Recherche des calculateurs…")
    var byECU: [(ecu: String, pids: Set<Int>)] = []
    for ecu in ["7E2", "7E0"] {
        try await driver.setHeader(ecu)
        byECU.append((ecu, try await driver.discoverSupportedPids()))
    }
    try await driver.resetHeader()

    return StandardPIDs.all.compactMap { pid in
        guard supported.contains(pid.number) else { return nil }
        var routed = pid
        routed.ecu = byECU.first { $0.pids.contains(pid.number) }?.ecu ?? "7DF"
        return routed
    }
}

/// The reading loop. Every request costs ~60 ms with a BLE ELM327 (measured), so the design is
/// about sending as few as possible:
///  - every cycle: the needle PIDs (one grouped request) and the battery current;
///  - everything else becomes a task when due, spread one per cycle (a burst froze the needles);
///  - standard PIDs go up to 6 per request, to one ECU at a time;
///  - Toyota PIDs sharing a command are read with one request (2181 → voltage + 10 blocks);
///  - an ECU that stops answering is only retried every `retryEvery` cycles.
final class DashPoller {

    struct Snapshot: Sendable {
        let standard: [PidReading]
        let toyota: [PidReading]
        let adapterVoltage: Double?
        let refreshHz: Double?
    }

    private enum Task_ {
        case standard(ecu: String, pids: [StandardPID])
        case toyota(ecu: String, command: String, pids: [ToyotaPID])
        case adapterVoltage

        var key: String {
            switch self {
            case let .standard(ecu, pids): "std \(ecu) " + pids.map(\.command).joined()
            case let .toyota(ecu, command, _): "toy \(ecu) \(command)"
            case .adapterVoltage: "atrv"
            }
        }
    }

    static let fastCommands: Set<String> = ["010C", "010D", "0111", "0104", "0149"]
    static let slowEvery = 12
    static let mafEvery = 4
    static let multiMax = 6
    static let retryEvery = 40

    private let driver: ELMDriver
    private let fast: [StandardPID]
    private let maf: StandardPID?
    private let slow: [StandardPID]
    private let toyotaByECU: [(ecu: String, pids: [ToyotaPID])]

    private var standard: [String: PidReading] = [:]
    private var standardOrder: [String] = []
    private var toyota: [String: PidReading] = [:]
    private var toyotaOrder: [String] = []
    private var misses: [String: Int] = [:]
    private var tasks: [Task_] = []
    private(set) var cycle = 0
    private var multiPid = true

    init(driver: ELMDriver, standardPids: [StandardPID], toyotaPids: [ToyotaPID] = ToyotaPIDs.all) {
        self.driver = driver
        fast = standardPids.filter { Self.fastCommands.contains($0.command) }
        maf = standardPids.first { $0.command == "0110" }
        slow = standardPids.filter { !Self.fastCommands.contains($0.command) && $0.command != "0110" }
        var grouped: [(String, [ToyotaPID])] = []
        for pid in toyotaPids {
            if let i = grouped.firstIndex(where: { $0.0 == pid.ecu }) { grouped[i].1.append(pid) }
            else { grouped.append((pid.ecu, [pid])) }
        }
        toyotaByECU = grouped.map { (ecu: $0.0, pids: $0.1) }
    }

    /// Polls until the task is cancelled; a lost link ends it with an error.
    func run(onCycle: @Sendable (Snapshot) async -> Void) async throws {
        var mark = ContinuousClock.now
        var cyclesSinceMark = 0
        while !Task.isCancelled {
            let volts = try await pollOnce()
            cyclesSinceMark += 1
            let elapsed = ContinuousClock.now - mark
            var hz: Double?
            if elapsed >= .seconds(2) {
                hz = Double(cyclesSinceMark) / (Double(elapsed.components.seconds) + Double(elapsed.components.attoseconds) / 1e18)
                mark = .now
                cyclesSinceMark = 0
            }
            await onCycle(snapshot(volts: volts, hz: hz))
        }
    }

    func snapshot(volts: Double? = nil, hz: Double? = nil) -> Snapshot {
        Snapshot(standard: standardOrder.compactMap { standard[$0] },
                 toyota: toyotaOrder.compactMap { toyota[$0] },
                 adapterVoltage: volts, refreshHz: hz)
    }

    /// One cycle. Returns the adapter voltage when it was read this time.
    @discardableResult
    func pollOnce() async throws -> Double? {
        queueDueTasks()

        // Every cycle: needles + per-cycle Toyota PIDs, one visit per ECU, current one first.
        var visits: [(ecu: String, std: [StandardPID], toy: [ToyotaPID])] = []
        func visit(_ ecu: String) -> Int {
            if let i = visits.firstIndex(where: { $0.ecu == ecu }) { return i }
            visits.append((ecu, [], [])); return visits.count - 1
        }
        for pid in fast { visits[visit(pid.ecu)].std.append(pid) }
        for (ecu, pids) in toyotaByECU where !isResting(ecu) {
            let now = pids.filter { $0.everyCycles <= 1 }
            if !now.isEmpty { visits[visit(ecu)].toy += now }
        }
        let current = await driver.header
        visits = visits.filter { $0.ecu == current } + visits.filter { $0.ecu != current }
        for v in visits {
            try await driver.setHeader(v.ecu)
            if !v.std.isEmpty { try await readStandard(ecu: v.ecu, pids: v.std) }
            if !v.toy.isEmpty { await readToyota(ecu: v.ecu, pids: v.toy) }
        }

        // Slow work, spread out. The first cycle runs it all so the screen fills at once;
        // a backlog is drained two at a time.
        let budget = cycle == 0 ? tasks.count : (tasks.count > 3 ? 2 : 1)
        var volts: Double?
        for _ in 0..<budget {
            guard !tasks.isEmpty else { break }
            switch tasks.removeFirst() {
            case .adapterVoltage:
                volts = try await driver.readAdapterVoltage()
            case let .standard(ecu, pids):
                try await driver.setHeader(ecu)
                try await readStandard(ecu: ecu, pids: pids)
            case let .toyota(ecu, _, pids):
                guard !isResting(ecu) else { continue }
                try await driver.setHeader(ecu)
                await readToyota(ecu: ecu, pids: pids)
            }
        }
        cycle += 1
        return volts
    }

    /// Adds what became due this cycle; something already waiting is not queued twice.
    private func queueDueTasks() {
        func add(_ t: Task_) { if !tasks.contains(where: { $0.key == t.key }) { tasks.append(t) } }
        if cycle % Self.slowEvery == 0 {
            var byECU: [(String, [StandardPID])] = []
            for pid in slow {
                if let i = byECU.firstIndex(where: { $0.0 == pid.ecu }) { byECU[i].1.append(pid) }
                else { byECU.append((pid.ecu, [pid])) }
            }
            for (ecu, pids) in byECU {
                let size = multiPid && ecu != "7DF" ? Self.multiMax : 1
                for chunk in pids.chunked(size) { add(.standard(ecu: ecu, pids: chunk)) }
            }
            add(.adapterVoltage)
        }
        // Air flow is needed often for the fuel consumption, but only while the petrol engine runs.
        let rpm = standard["010C"]?.value
        if let maf, cycle % Self.mafEvery == 0, rpm == nil || rpm! >= 200 {
            add(.standard(ecu: maf.ecu, pids: [maf]))
        }
        for (ecu, pids) in toyotaByECU where !isResting(ecu) {
            let due = pids.filter { $0.everyCycles > 1 && cycle % $0.everyCycles == 0 }
            var commands: [String] = []
            for p in due where !commands.contains(p.command) { commands.append(p.command) }
            for c in commands { add(.toyota(ecu: ecu, command: c, pids: due.filter { $0.command == c })) }
        }
    }

    /// An ECU that missed 3 times in a row is left alone, except for a retry now and then.
    private func isResting(_ ecu: String) -> Bool {
        (misses[ecu] ?? 0) >= 3 && cycle % Self.retryEvery != 0
    }

    private func store(_ r: PidReading) {
        if standard[r.id] == nil { standardOrder.append(r.id) }
        standard[r.id] = r
    }

    private func readToyota(ecu: String, pids: [ToyotaPID]) async {
        var anyOK = false
        var commands: [String] = []
        for p in pids where !commands.contains(p.command) { commands.append(p.command) }
        for command in commands {
            // A Toyota PID that times out must not end the session: it just reads as missing.
            let raw = try? await driver.readPid(command)
            for pid in pids where pid.command == command {
                let r = pid.reading(raw: raw ?? nil)
                anyOK = anyOK || r.value != nil
                if toyota[pid.name] == nil { toyotaOrder.append(pid.name) }
                toyota[pid.name] = r
            }
        }
        misses[ecu] = anyOK ? 0 : (misses[ecu] ?? 0) + 1
    }

    private func readStandard(ecu: String, pids: [StandardPID]) async throws {
        // Grouped only when talking to one ECU: on the broadcast several ECUs answer and their
        // multi-frame answers can interleave.
        guard multiPid, pids.count > 1, ecu != "7DF" else {
            for pid in pids { store(pid.reading(raw: try await driver.readPid(pid.command))) }
            return
        }
        for chunk in pids.chunked(Self.multiMax) {
            let raw = try await driver.readPid("01" + chunk.map { String($0.command.dropFirst(2)) }.joined())
            let data = ELMResponse.extractMulti(raw, lengths: Dictionary(uniqueKeysWithValues: chunk.map { ($0.number, $0.bytes) }))
            if data.isEmpty {
                // Grouped request refused? Read one by one; if that works, stop grouping.
                var singles: [PidReading] = []
                for pid in chunk { singles.append(pid.reading(raw: try await driver.readPid(pid.command))) }
                singles.forEach(store)
                if singles.contains(where: { $0.value != nil }) { multiPid = false }
                continue
            }
            for pid in chunk { store(pid.reading(data: data[pid.number], raw: raw)) }
        }
    }
}

extension Array {
    func chunked(_ size: Int) -> [[Element]] {
        stride(from: 0, to: count, by: Swift.max(size, 1)).map { Array(self[$0..<Swift.min($0 + size, count)]) }
    }
}
