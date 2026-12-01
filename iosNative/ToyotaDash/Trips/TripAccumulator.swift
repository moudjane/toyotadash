import Foundation

/// One point of a trip's charts, ~1 per second (fewer on long trips).
struct TripPoint: Codable, Sendable, Identifiable {
    var t: Double          // seconds since the start
    var speed: Double?
    var kw: Double?        // + = drawn from the hybrid battery, − = regen
    var soc: Double?
    var rpm: Double?
    var fuelRate: Double?  // L/h

    var id: Double { t }
    /// Moving with the petrol engine stopped.
    var isEV: Bool { (speed ?? 0) >= TripAccumulator.movingKmh && (rpm.map { $0 < TripAccumulator.engineOnRpm } ?? false) }
}

/// How the fuel used was measured.
enum FuelSource: String, Codable, Sendable {
    case maf, tank, none

    var label: String {
        switch self {
        case .maf: "débit d'air"
        case .tank: "jauge"
        case .none: "non mesurée"
        }
    }
}

/// Everything shown about a trip.
struct TripStats: Sendable, Equatable {
    var start: Date
    var end: Date
    var distanceKm = 0.0
    var movingS = 0.0      // speed ≥ 3 km/h
    var evS = 0.0          // moving with the engine stopped
    var evKm = 0.0
    var engineS = 0.0      // petrol engine running
    var maxSpeed = 0.0
    var fuelUsedL = 0.0
    var fuelSource = FuelSource.none
    var fuelStartPct: Double?
    var fuelEndPct: Double?
    var socStart: Double?
    var socEnd: Double?
    var socMin: Double?
    var socMax: Double?
    var kwhOut = 0.0
    var kwhRegen = 0.0
    var maxKw = 0.0
    var maxRegenKw = 0.0
    var coolantMax: Double?
    var hvTempMax: Double?
    var ambient: Double?

    var durationS: Double { end.timeIntervalSince(start) }
    /// Average speed while moving (traffic lights excluded).
    var avgSpeed: Double? { movingS >= 10 ? distanceKm / (movingS / 3600) : nil }
    /// L/100 km, once the trip is long enough to mean something.
    var consumption: Double? { distanceKm >= 0.5 && fuelSource != .none ? fuelUsedL / distanceKm * 100 : nil }
    /// Share of the distance driven on electricity alone, 0-100.
    var evDistancePct: Double? { distanceKm >= 0.1 ? evKm / distanceKm * 100 : nil }
    /// A real drive, not a reconnection blip or a minute parked with the engine on.
    var isMeaningful: Bool { distanceKm >= 0.2 || durationS >= 300 }
}

/// Accumulates live frames into `TripStats` and chart points.
struct TripAccumulator: Sendable {
    static let maxGapS = 5.0
    static let movingKmh = 3.0
    static let engineOnRpm = 200.0
    static let maxPoints = 3600

    let start: Date
    private let tankLitres: Double
    private(set) var lastFrame: Date
    private var lastSpeed: Double?
    private var hasFrame = false
    private var mafFuel = 0.0
    private var mafSeen = false
    private var ambientSum = 0.0
    private var ambientN = 0
    private var stats: TripStats
    private(set) var points: [TripPoint] = []
    private var pointEvery = 1.0
    private var lastPointT = -1e9

    init(start: Date, tankLitres: Double = ToyotaPIDs.tankLitres) {
        self.start = start
        self.tankLitres = tankLitres
        lastFrame = start
        stats = TripStats(start: start, end: start)
    }

    mutating func add(_ now: Date, _ v: DashValues) {
        // A long gap (link hiccup) counts at most maxGapS: a frozen value is never stretched.
        let dt = hasFrame ? min(max(now.timeIntervalSince(lastFrame), 0), Self.maxGapS) : 0
        hasFrame = true
        lastFrame = now

        if let speed = v.speed {
            let km = ((lastSpeed ?? speed) + speed) / 2 * dt / 3600 // trapezoid
            stats.distanceKm += km
            if speed >= Self.movingKmh {
                stats.movingS += dt
                if let rpm = v.rpm, rpm < Self.engineOnRpm { stats.evS += dt; stats.evKm += km }
            }
            stats.maxSpeed = max(stats.maxSpeed, speed)
            lastSpeed = speed
        }
        if let rpm = v.rpm, rpm >= Self.engineOnRpm { stats.engineS += dt }
        if let rate = v.fuelRate { mafSeen = true; mafFuel += rate * dt / 3600 }
        if let fuel = v.fuel {
            if stats.fuelStartPct == nil { stats.fuelStartPct = fuel }
            stats.fuelEndPct = fuel
        }
        if let soc = v.soc {
            if stats.socStart == nil { stats.socStart = soc }
            stats.socEnd = soc
            stats.socMin = min(stats.socMin ?? soc, soc)
            stats.socMax = max(stats.socMax ?? soc, soc)
        }
        if let kw = v.kw {
            if kw >= 0 { stats.kwhOut += kw * dt / 3600 } else { stats.kwhRegen += -kw * dt / 3600 }
            stats.maxKw = max(stats.maxKw, kw)
            stats.maxRegenKw = max(stats.maxRegenKw, -kw)
        }
        if let c = v.coolant { stats.coolantMax = max(stats.coolantMax ?? c, c) }
        if let h = v.hvTemp { stats.hvTempMax = max(stats.hvTempMax ?? h, h) }
        if let a = v.ambient { ambientSum += a; ambientN += 1 }

        let t = now.timeIntervalSince(start)
        if t - lastPointT >= pointEvery {
            points.append(TripPoint(t: t, speed: v.speed, kw: v.kw, soc: v.soc, rpm: v.rpm, fuelRate: v.fuelRate))
            lastPointT = t
            if points.count > Self.maxPoints {
                // Long trip: keep every other point and halve the sampling rate from now on.
                points = points.enumerated().filter { $0.offset % 2 == 0 }.map(\.element)
                pointEvery *= 2
            }
        }
    }

    var current: TripStats {
        var s = stats
        s.end = lastFrame
        s.ambient = ambientN > 0 ? ambientSum / Double(ambientN) : nil
        let tank: Double? = {
            guard let a = s.fuelStartPct, let b = s.fuelEndPct else { return nil }
            return max((a - b) / 100 * tankLitres, 0)
        }()
        if mafSeen {
            s.fuelUsedL = mafFuel; s.fuelSource = .maf
        } else if let tank, tank > 0 {
            s.fuelUsedL = tank; s.fuelSource = .tank
        } else {
            s.fuelUsedL = 0; s.fuelSource = .none
        }
        return s
    }
}

/// Totals over many trips.
struct TripTotals: Sendable {
    var count = 0
    var distanceKm = 0.0
    var durationS = 0.0
    var fuelL = 0.0
    var fuelKm = 0.0      // distance of the trips that measured fuel
    var evKm = 0.0
    var kwhRegen = 0.0

    /// Over the trips that measured fuel only, so unmeasured km don't dilute it.
    var consumption: Double? { fuelKm >= 1 && fuelL > 0 ? fuelL / fuelKm * 100 : nil }
    var evPct: Double? { distanceKm >= 0.1 ? evKm / distanceKm * 100 : nil }

    init(_ trips: [TripStats] = []) {
        for t in trips {
            count += 1
            distanceKm += t.distanceKm
            durationS += t.durationS
            evKm += t.evKm
            kwhRegen += t.kwhRegen
            if t.fuelSource != .none { fuelL += t.fuelUsedL; fuelKm += t.distanceKm }
        }
    }
}
