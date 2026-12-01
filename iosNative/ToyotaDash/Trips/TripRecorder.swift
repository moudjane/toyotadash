import Foundation
import SwiftData

/// Records the live OBD session as a trip.
///  - The first live frame after a connection opens a trip; `finish()` (disconnection, lost
///    link) closes and saves it.
///  - The trip in progress is saved every `autosave`, so a crash loses at most that much.
///  - Frames after a long silence (car parked, dongle asleep) start a new trip.
///  - Trips too short to mean anything are dropped.
/// Never fed by the demo mode.
@MainActor
@Observable
final class TripRecorder {
    static let autosave: TimeInterval = 30
    static let newTripGap: TimeInterval = 5 * 60

    /// The trip being recorded, refreshed about once a second.
    private(set) var current: TripStats?

    private let context: ModelContext
    private var accumulator: TripAccumulator?
    private var saved: Trip?
    private var lastSave = Date.distantPast
    private var lastPublish = Date.distantPast

    init(context: ModelContext) { self.context = context }

    func frame(_ values: DashValues, at now: Date = .now) {
        if let a = accumulator, now.timeIntervalSince(a.lastFrame) > Self.newTripGap { finish() }
        if accumulator == nil {
            accumulator = TripAccumulator(start: now)
            lastSave = now
        }
        accumulator!.add(now, values)
        if now.timeIntervalSince(lastPublish) >= 1 {
            lastPublish = now
            current = accumulator!.current
        }
        if now.timeIntervalSince(lastSave) >= Self.autosave {
            lastSave = now
            persist(final: false)
        }
    }

    /// Closes the trip in progress.
    func finish() {
        guard accumulator != nil else { return }
        persist(final: true)
        accumulator = nil
        saved = nil
        current = nil
    }

    private func persist(final: Bool) {
        guard let a = accumulator else { return }
        let stats = a.current
        if stats.isMeaningful {
            if let saved {
                saved.update(stats: stats, points: a.points)
            } else {
                let trip = Trip(stats: stats, points: a.points)
                context.insert(trip)
                saved = trip
            }
        } else if final, let saved {
            context.delete(saved) // a blip: drop any autosave of it
        }
        try? context.save()
    }
}
