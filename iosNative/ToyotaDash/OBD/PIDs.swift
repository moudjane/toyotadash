import Foundation

// Every PID ToyotaDash reads. Formulas for the Toyota ones were decoded and checked on the car
// (Yaris III 100h), see docs/OBD2.md.

/// One decoded value, as shown on the dashboard and in the raw-data view.
struct PidReading: Sendable, Identifiable, Equatable {
    let id: String       // "0105" or "2181@7E2"
    let name: String
    let unit: String
    let value: Double?   // nil = NO DATA or unreadable
    let raw: String
}

/// Standard OBD2 PID (mode 01).
struct StandardPID: Sendable, Identifiable {
    let command: String           // "0105"
    let name: String
    let unit: String
    var bytes = 1                 // data bytes in the answer, to split multi-PID answers
    var ecu = "7DF"               // set per car by `openSession` (7E2 hybrid, 7E0 engine)
    let parse: @Sendable ([UInt8]) -> Double

    var id: String { command }
    var number: Int { Int(command.dropFirst(2), radix: 16) ?? 0 }

    func reading(data: [UInt8]?, raw: String?) -> PidReading {
        let value = data.flatMap { $0.count >= bytes ? parse($0) : nil }
        return PidReading(id: command, name: name, unit: unit, value: value, raw: raw ?? "NO DATA")
    }

    func reading(raw: String?) -> PidReading {
        reading(data: ELMResponse.extractData(raw, mode: 0x41, pid: number), raw: raw)
    }
}

/// Toyota manufacturer PID (mode 21), asked to a specific ECU.
struct ToyotaPID: Sendable, Identifiable {
    let ecu: String               // "7E2"
    let command: String           // "2181"
    let name: String
    let unit: String
    var everyCycles = 1           // slow-moving values are read less often
    let parse: @Sendable ([UInt8]) -> Double?

    var id: String { "\(command)@\(ecu)|\(name)" }

    func reading(raw: String?) -> PidReading {
        let mode = Int(command.prefix(2), radix: 16) ?? 0x21
        let pid = Int(command.dropFirst(2), radix: 16) ?? 0
        let data = ELMResponse.extractData(raw, mode: 0x40 + mode, pid: pid)
        return PidReading(id: "\(command)@\(ecu)", name: name, unit: unit,
                          value: data.flatMap(parse), raw: raw ?? "NO DATA")
    }
}

private func b(_ d: [UInt8], _ i: Int) -> Double { Double(d[i]) }
private func u16(_ d: [UInt8], _ i: Int) -> Double { Double(d[i]) * 256 + Double(d[i + 1]) }

enum StandardPIDs {
    static let all: [StandardPID] = [
        StandardPID(command: "0104", name: "Charge moteur", unit: "%") { b($0, 0) * 100 / 255 },
        StandardPID(command: "0105", name: "Liquide de refroidissement", unit: "°C") { b($0, 0) - 40 },
        StandardPID(command: "0106", name: "Correction courte", unit: "%") { (b($0, 0) - 128) * 100 / 128 },
        StandardPID(command: "0107", name: "Correction longue", unit: "%") { (b($0, 0) - 128) * 100 / 128 },
        StandardPID(command: "010A", name: "Pression essence", unit: "kPa") { b($0, 0) * 3 },
        StandardPID(command: "010C", name: "Régime moteur", unit: "tr/min", bytes: 2) { u16($0, 0) / 4 },
        StandardPID(command: "010D", name: "Vitesse", unit: "km/h") { b($0, 0) },
        StandardPID(command: "010E", name: "Avance allumage", unit: "°") { b($0, 0) / 2 - 64 },
        StandardPID(command: "010F", name: "Air admission", unit: "°C") { b($0, 0) - 40 },
        StandardPID(command: "0110", name: "Débit d'air (MAF)", unit: "g/s", bytes: 2) { u16($0, 0) / 100 },
        StandardPID(command: "0111", name: "Papillon", unit: "%") { b($0, 0) * 100 / 255 },
        StandardPID(command: "011F", name: "Temps moteur", unit: "s", bytes: 2) { u16($0, 0) },
        StandardPID(command: "012F", name: "Niveau essence", unit: "%") { b($0, 0) * 100 / 255 },
        StandardPID(command: "0133", name: "Pression atmosphérique", unit: "kPa") { b($0, 0) },
        StandardPID(command: "013C", name: "Catalyseur", unit: "°C", bytes: 2) { u16($0, 0) / 10 - 40 },
        StandardPID(command: "0142", name: "Tension 12 V", unit: "V", bytes: 2) { u16($0, 0) / 1000 },
        StandardPID(command: "0146", name: "Température extérieure", unit: "°C") { b($0, 0) - 40 },
        StandardPID(command: "0149", name: "Pédale", unit: "%") { b($0, 0) * 100 / 255 },
        StandardPID(command: "014A", name: "Pédale (capteur E)", unit: "%") { b($0, 0) * 100 / 255 },
        StandardPID(command: "014C", name: "Commande papillon", unit: "%") { b($0, 0) * 100 / 255 },
        StandardPID(command: "015B", name: "Batterie hybride", unit: "%") { b($0, 0) * 100 / 255 },
    ]
}

/// Toyota hybrid PIDs — Yaris III 100h (THS-II, 1NZ-FXE, NiMH 10 blocks).
enum ToyotaPIDs {
    static let hv = "7E2"
    /// Yaris III Hybrid fuel tank, litres.
    static let tankLitres = 36.0

    private static func blockVolts(_ d: [UInt8], _ i: Int) -> Double { u16(d, i * 2) * 79.99 / 65535 }
    private static func temp(_ d: [UInt8], _ i: Int) -> Double { u16(d, i) * 255.9 / 65535 - 50 }

    static let all: [ToyotaPID] = {
        var list: [ToyotaPID] = [
            ToyotaPID(ecu: hv, command: "2181", name: "Tension batterie HV", unit: "V", everyCycles: 3) { d in
                d.count >= 24 ? u16(d, 22) / 10 : nil
            },
            ToyotaPID(ecu: hv, command: "2198", name: "Courant batterie HV", unit: "A") { d in
                d.count >= 2 ? (u16(d, 0) - 32768) / 100 : nil // positive = discharge
            },
            ToyotaPID(ecu: hv, command: "2187", name: "Air batterie", unit: "°C", everyCycles: 20) { d in
                d.count >= 2 ? temp(d, 0) : nil
            },
            ToyotaPID(ecu: hv, command: "2187", name: "Température batterie HV", unit: "°C", everyCycles: 20) { d in
                d.count >= 8 ? max(temp(d, 2), temp(d, 4), temp(d, 6)) : nil
            },
            ToyotaPID(ecu: hv, command: "2161", name: "Régime MG1", unit: "tr/min", everyCycles: 12) { d in
                d.count >= 5 ? u16(d, 3) - 32768 : nil
            },
            ToyotaPID(ecu: hv, command: "2162", name: "Régime MG2", unit: "tr/min", everyCycles: 12) { d in
                d.count >= 5 ? u16(d, 3) - 32768 : nil
            },
            // Combination meter: the car has no standard 012F. A / 2 = litres in the tank.
            ToyotaPID(ecu: "7C0", command: "2129", name: "Niveau essence", unit: "%", everyCycles: 40) { d in
                d.isEmpty ? nil : min(Double(d[0]) / 2 / tankLitres * 100, 100)
            },
        ]
        for n in 1...10 {
            list.append(ToyotaPID(ecu: hv, command: "2181", name: "Bloc \(n)", unit: "V", everyCycles: 3) { d in
                d.count >= 20 ? blockVolts(d, n - 1) : nil
            })
        }
        return list
    }()
}
