import Foundation

/// What the hybrid powertrain is doing right now.
enum HybridState: Sendable {
    case ev, hybrid, regen, ready

    static func from(rpm: Double?, speed: Double?, amps: Double?) -> HybridState {
        // Regen = braking energy only: with the engine running, a negative current is the engine charging.
        if (amps ?? 0) < -2, (speed ?? 0) > 3, (rpm ?? 0) <= 200 { return .regen }
        if (rpm ?? 0) > 200 { return .hybrid }
        if (speed ?? 0) > 1 { return .ev }
        return .ready
    }

    var label: String {
        switch self {
        case .ev: "Électrique"
        case .hybrid: "Hybride"
        case .regen: "Récupération"
        case .ready: "Ready"
        }
    }
}

/// Where energy is going. Several flows can be on at once.
struct EnergyFlows: Sendable, Equatable {
    var engineToWheels = false
    var engineToBattery = false
    var batteryToWheels = false
    var wheelsToBattery = false

    static func from(rpm: Double?, speed: Double?, amps: Double?) -> EnergyFlows {
        let engine = (rpm ?? 0) > 200
        let moving = (speed ?? 0) > 2
        let a = amps ?? 0
        return EnergyFlows(
            engineToWheels: engine && moving,
            engineToBattery: engine && a < -1,
            batteryToWheels: a > 1 && moving,
            wheelsToBattery: !engine && moving && a < -1
        )
    }

    var sentence: String {
        switch true {
        case engineToWheels && engineToBattery: "Le moteur fait avancer la voiture et recharge la batterie"
        case engineToWheels && batteryToWheels: "Moteur et batterie font avancer la voiture ensemble"
        case engineToWheels: "Le moteur thermique fait avancer la voiture"
        case batteryToWheels: "La batterie fait avancer la voiture"
        case wheelsToBattery: "Le freinage recharge la batterie"
        case engineToBattery: "Le moteur recharge la batterie à l'arrêt"
        default: "Aucun échange d'énergie"
        }
    }
}

/// Everything the screens show, computed from the raw readings. Nil = not available.
struct DashValues: Sendable, Equatable {
    var speed: Double?        // km/h
    var rpm: Double?          // petrol engine
    var pedal: Double?        // %
    var coolant: Double?      // °C
    var fuel: Double?         // % of the tank
    var ambient: Double?      // °C
    var volts12: Double?      // 12 V battery
    var soc: Double?          // hybrid battery %
    var hvVolt: Double?
    var hvAmp: Double?        // + = discharge
    var hvTemp: Double?       // hottest pack sensor
    var blocks: [Double?] = Array(repeating: nil, count: 10)
    var fuelRate: Double?     // L/h, 0 with the engine off

    var kw: Double? {
        guard let v = hvVolt, let a = hvAmp else { return nil }
        return v * a / 1000
    }
    var state: HybridState { .from(rpm: rpm, speed: speed, amps: hvAmp) }
    var flows: EnergyFlows { .from(rpm: rpm, speed: speed, amps: hvAmp) }
    var fuelLitres: Double? { fuel.map { $0 / 100 * ToyotaPIDs.tankLitres } }

    static func from(standard: [PidReading], toyota: [PidReading], adapterVoltage: Double? = nil) -> DashValues {
        func std(_ cmd: String) -> Double? { standard.first { $0.id == cmd }?.value }
        func hv(_ name: String) -> Double? { toyota.first { $0.name == name }?.value }
        let rpm = std("010C")
        return DashValues(
            speed: std("010D"),
            rpm: rpm,
            pedal: std("0149") ?? std("0111"),
            coolant: std("0105"),
            fuel: std("012F") ?? hv("Niveau essence"),
            ambient: std("0146"),
            volts12: std("0142") ?? adapterVoltage,
            soc: std("015B"),
            hvVolt: hv("Tension batterie HV"),
            hvAmp: hv("Courant batterie HV"),
            hvTemp: hv("Température batterie HV"),
            blocks: (1...10).map { hv("Bloc \($0)") },
            fuelRate: fuelRate(rpm: rpm, maf: std("0110"))
        )
    }

    /// Petrol flow from the MAF: air g/s ÷ 14.7 (stoichiometric) ÷ 740 g/L → L/h.
    /// Engine stopped (EV) = 0, even if a stale MAF value is still around.
    static func fuelRate(rpm: Double?, maf: Double?) -> Double? {
        if let rpm, rpm < 200 { return 0 }
        guard let maf else { return nil }
        return maf / 14.7 / 740 * 3600
    }
}
