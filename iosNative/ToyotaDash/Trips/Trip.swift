import Foundation
import SwiftData

/// A recorded drive, stored with SwiftData. The chart points are kept as one JSON blob
/// (external storage), loaded only when the trip is opened.
@Model
final class Trip {
    @Attribute(.unique) var id: UUID
    var start: Date
    var end: Date
    var distanceKm: Double
    var movingS: Double
    var evS: Double
    var evKm: Double
    var engineS: Double
    var maxSpeed: Double
    var fuelUsedL: Double
    var fuelSourceRaw: String
    var fuelStartPct: Double?
    var fuelEndPct: Double?
    var socStart: Double?
    var socEnd: Double?
    var socMin: Double?
    var socMax: Double?
    var kwhOut: Double
    var kwhRegen: Double
    var maxKw: Double
    var maxRegenKw: Double
    var coolantMax: Double?
    var hvTempMax: Double?
    var ambient: Double?
    @Attribute(.externalStorage) var pointsData: Data

    init(id: UUID = UUID(), stats: TripStats, points: [TripPoint]) {
        self.id = id
        start = stats.start
        end = stats.end
        distanceKm = 0; movingS = 0; evS = 0; evKm = 0; engineS = 0; maxSpeed = 0
        fuelUsedL = 0; fuelSourceRaw = FuelSource.none.rawValue
        kwhOut = 0; kwhRegen = 0; maxKw = 0; maxRegenKw = 0
        pointsData = Data()
        update(stats: stats, points: points)
    }

    func update(stats s: TripStats, points: [TripPoint]) {
        start = s.start; end = s.end
        distanceKm = s.distanceKm; movingS = s.movingS; evS = s.evS; evKm = s.evKm
        engineS = s.engineS; maxSpeed = s.maxSpeed
        fuelUsedL = s.fuelUsedL; fuelSourceRaw = s.fuelSource.rawValue
        fuelStartPct = s.fuelStartPct; fuelEndPct = s.fuelEndPct
        socStart = s.socStart; socEnd = s.socEnd; socMin = s.socMin; socMax = s.socMax
        kwhOut = s.kwhOut; kwhRegen = s.kwhRegen; maxKw = s.maxKw; maxRegenKw = s.maxRegenKw
        coolantMax = s.coolantMax; hvTempMax = s.hvTempMax; ambient = s.ambient
        pointsData = (try? JSONEncoder().encode(points)) ?? Data()
    }

    var stats: TripStats {
        TripStats(start: start, end: end, distanceKm: distanceKm, movingS: movingS, evS: evS, evKm: evKm,
                  engineS: engineS, maxSpeed: maxSpeed, fuelUsedL: fuelUsedL,
                  fuelSource: FuelSource(rawValue: fuelSourceRaw) ?? .none,
                  fuelStartPct: fuelStartPct, fuelEndPct: fuelEndPct,
                  socStart: socStart, socEnd: socEnd, socMin: socMin, socMax: socMax,
                  kwhOut: kwhOut, kwhRegen: kwhRegen, maxKw: maxKw, maxRegenKw: maxRegenKw,
                  coolantMax: coolantMax, hvTempMax: hvTempMax, ambient: ambient)
    }

    var points: [TripPoint] { (try? JSONDecoder().decode([TripPoint].self, from: pointsData)) ?? [] }
}
