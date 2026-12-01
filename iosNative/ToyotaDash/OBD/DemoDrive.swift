import Foundation

/// Fake drive for the demo mode and the simulator (no Bluetooth there): accelerate, cruise,
/// brake (regen), EV crawl, on a loop. Called ten times a second with an increasing tick.
enum DemoDrive {
    static func frame(_ tick: Int) -> (standard: [PidReading], toyota: [PidReading]) {
        let t = Double(tick)
        let phase = (sin(t / 40) + 1) / 2
        let speed = 90 * phase
        let engineOn = phase > 0.35
        let rpm = engineOn ? 1100 + 3200 * phase + 300 * sin(t / 3) : 0
        let current = 60 * sin(t / 25) // + discharge, − charge
        let packV = 165 - current * 0.12

        func r(_ id: String, _ name: String, _ v: Double) -> PidReading {
            PidReading(id: id, name: name, unit: "", value: v, raw: "SIM")
        }
        let standard: [PidReading] = [
            r("010C", "Régime moteur", max(rpm, 0)),
            r("010D", "Vitesse", speed),
            r("0105", "Liquide de refroidissement", 78 + 8 * sin(t / 200)),
            r("0110", "Débit d'air (MAF)", engineOn ? 2 + 9 * phase : 0.0),
            r("0149", "Pédale", 10 + 75 * phase),
            r("0142", "Tension 12 V", 14.1),
            r("0146", "Température extérieure", 17),
            r("015B", "Batterie hybride", 62 + 6 * sin(t / 90)),
        ]
        var toyota: [PidReading] = [
            r("2181@7E2", "Tension batterie HV", packV),
            r("2198@7E2", "Courant batterie HV", current),
            r("2187@7E2", "Température batterie HV", 34 + 2 * sin(t / 300)),
            r("2129@7C0", "Niveau essence", 63),
        ]
        for n in 1...10 {
            toyota.append(r("2181@7E2", "Bloc \(n)", packV / 10 + 0.04 * sin(t / 7 + Double(n))))
        }
        return (standard, toyota)
    }
}
