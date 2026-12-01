import Foundation
import SwiftData
import UIKit

/// App state shared by every screen: the dongle connection, the live values, the trip being
/// recorded. All OBD work runs off the main actor; frames are published here.
@MainActor
@Observable
final class AppModel {

    enum Phase: Equatable {
        case idle                 // not connected
        case connecting(String)   // with the current step
        case live                 // real data from the car
        case demo
    }

    private(set) var phase: Phase = .idle
    private(set) var values: DashValues?
    private(set) var standardReadings: [PidReading] = []
    private(set) var toyotaReadings: [PidReading] = []
    private(set) var refreshHz: Double?
    private(set) var deviceName = ""
    private(set) var error: String?

    /// Battery power over the last minute (2 samples / s), for the energy chart.
    private(set) var kwHistory: [Double] = []
    static let historySize = 120
    private var lastSample = Date.distantPast

    private(set) var dongles: [Dongle] = []
    private(set) var isScanning = false

    let recorder: TripRecorder
    private var session: Task<Void, Never>?
    private var adapterVoltage: Double?

    var isConnected: Bool { phase == .live || phase == .demo }

    init(context: ModelContext) {
        recorder = TripRecorder(context: context)
    }

    // MARK: Remembered dongle

    var lastDongle: (id: UUID, name: String)? {
        guard let s = UserDefaults.standard.string(forKey: "lastDongleID"), let id = UUID(uuidString: s) else { return nil }
        return (id, UserDefaults.standard.string(forKey: "lastDongleName") ?? "Dongle")
    }

    func forgetDongle() {
        UserDefaults.standard.removeObject(forKey: "lastDongleID")
        UserDefaults.standard.removeObject(forKey: "lastDongleName")
    }

    // MARK: Scan

    func scan() {
        guard !isScanning else { return }
        isScanning = true
        error = nil
        Task {
            do {
                dongles = try await BluetoothManager.shared.scan(for: .seconds(6)) { found in
                    Task { @MainActor in self.dongles = found }
                }
            } catch {
                self.error = error.localizedDescription
            }
            isScanning = false
        }
    }

    // MARK: Session

    /// Reconnects to the last dongle, once per launch, so the dash comes up by itself.
    func autoConnect() {
        guard phase == .idle, let last = lastDongle else { return }
        connect(id: last.id, name: last.name)
    }

    func connect(id: UUID, name: String) {
        if case .connecting = phase { return }
        stop()
        error = nil
        deviceName = name
        phase = .connecting("Connexion à \(name)…")
        session = Task.detached { [weak self] in
            await self?.runLive(id: id, name: name)
        }
    }

    nonisolated private func runLive(id: UUID, name: String) async {
        var driver: ELMDriver?
        do {
            let link = try await connectWithRetry(id: id)
            let d = ELMDriver(transport: link)
            driver = d
            let pids = try await openSession(d) { step in
                Task { @MainActor [weak self] in self?.phase = .connecting(step) }
            }
            await MainActor.run {
                UserDefaults.standard.set(id.uuidString, forKey: "lastDongleID")
                UserDefaults.standard.set(name, forKey: "lastDongleName")
                self.phase = .live
                UIApplication.shared.isIdleTimerDisabled = true
            }
            let poller = DashPoller(driver: d, standardPids: pids)
            try await poller.run { [weak self] snap in
                await self?.apply(snap, live: true)
            }
        } catch is CancellationError {
        } catch {
            let message = error.localizedDescription
            await MainActor.run {
                if self.phase != .idle { self.error = message }
            }
        }
        driver?.close()
        await MainActor.run { self.sessionEnded() }
    }

    /// The first BLE connection to a clone often fails: a few attempts, spaced out.
    nonisolated private func connectWithRetry(id: UUID) async throws -> BLELink {
        var lastError: Error = ELMError("Connexion impossible")
        for attempt in 0..<3 {
            try Task.checkCancellation()
            do { return try await BluetoothManager.shared.connect(to: id) } catch { lastError = error }
            try await Task.sleep(for: .milliseconds(600 * (attempt + 1)))
        }
        throw lastError
    }

    func disconnect() {
        stop()
        sessionEnded()
    }

    private func stop() {
        session?.cancel()
        session = nil
    }

    private func sessionEnded() {
        recorder.finish()
        phase = .idle
        values = nil
        standardReadings = []
        toyotaReadings = []
        refreshHz = nil
        kwHistory = []
        adapterVoltage = nil
        UIApplication.shared.isIdleTimerDisabled = false
    }

    // MARK: Demo

    func toggleDemo() {
        if phase == .demo { disconnect(); return }
        stop()
        sessionEnded()
        phase = .demo
        deviceName = "Démo"
        session = Task { [weak self] in
            var tick = 0
            while !Task.isCancelled {
                tick += 1
                let f = DemoDrive.frame(tick)
                self?.apply(DashPoller.Snapshot(standard: f.standard, toyota: f.toyota,
                                                      adapterVoltage: 14.1, refreshHz: 10), live: false)
                try? await Task.sleep(for: .milliseconds(100))
            }
        }
    }

    // MARK: Frames

    private func apply(_ snap: DashPoller.Snapshot, live: Bool) {
        guard isConnected else { return }
        if let v = snap.adapterVoltage { adapterVoltage = v }
        if let hz = snap.refreshHz { refreshHz = hz }
        standardReadings = snap.standard
        toyotaReadings = snap.toyota
        let v = DashValues.from(standard: snap.standard, toyota: snap.toyota, adapterVoltage: adapterVoltage)
        values = v
        let now = Date.now
        if now.timeIntervalSince(lastSample) >= 0.5 {
            lastSample = now
            kwHistory.append(v.kw ?? 0)
            if kwHistory.count > Self.historySize { kwHistory.removeFirst(kwHistory.count - Self.historySize) }
        }
        if live { recorder.frame(v, at: now) }
    }
}
