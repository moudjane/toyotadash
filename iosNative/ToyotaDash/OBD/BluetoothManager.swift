@preconcurrency import CoreBluetooth
import Foundation

/// An ELM327 dongle seen while scanning.
struct Dongle: Identifiable, Hashable, Sendable {
    let id: UUID
    let name: String
    let rssi: Int

    /// Names BLE ELM327 clones advertise with (NORAUTO, Vgate, Veepeak, "OBD BLE"…).
    var looksLikeOBD: Bool {
        let n = name.uppercased()
        return ["OBD", "ELM", "NORAUTO", "VGATE", "VEEPEAK", "VLINK", "IOS-VLINK", "KONNWEI", "OBDLINK"].contains { n.contains($0) }
    }

    /// 0-4 bars, −60 dBm and better = full.
    var bars: Int {
        switch rssi {
        case (-60)...: 4
        case (-70)...: 3
        case (-80)...: 2
        case (-90)...: 1
        default: 0
        }
    }
}

/// CoreBluetooth central for BLE ELM327 dongles. All CoreBluetooth state lives on `queue`;
/// the public API is async.
final class BluetoothManager: NSObject, @unchecked Sendable {

    static let shared = BluetoothManager()

    /// "Serial over GATT" layouts used by BLE ELM327 dongles: (service, notify, write).
    private static let knownLayouts: [(CBUUID, CBUUID, CBUUID)] = [
        (CBUUID(string: "FFF0"), CBUUID(string: "FFF1"), CBUUID(string: "FFF2")), // most clones, NORAUTO
        (CBUUID(string: "FFE0"), CBUUID(string: "FFE1"), CBUUID(string: "FFE1")), // HM-10 style
        (CBUUID(string: "18F0"), CBUUID(string: "2AF0"), CBUUID(string: "2AF1")), // Vgate, Veepeak
        (CBUUID(string: "E7810A71-73AE-499D-8C15-FAA9AEF0C3F2"),                   // OBDLink CX / MX+
         CBUUID(string: "BEF8D6C9-9C21-4C9E-B632-BD58C1009F9F"),
         CBUUID(string: "BEF8D6C9-9C21-4C9E-B632-BD58C1009F9F")),
    ]

    private let queue = DispatchQueue(label: "toyotadash.ble")
    private var central: CBCentralManager!
    private var stateWaiters: [CheckedContinuation<Void, Error>] = []

    private var discovered: [UUID: (peripheral: CBPeripheral, dongle: Dongle)] = [:]
    private var onScanUpdate: (@Sendable ([Dongle]) -> Void)?

    private var connecting: CBPeripheral?
    private var connectContinuation: CheckedContinuation<BLELink, Error>?
    private var pendingServices = 0
    private var link: BLELink?

    override private init() {
        super.init()
        central = CBCentralManager(delegate: self, queue: queue)
    }

    // MARK: Scan

    /// Scans for `duration`, reporting what is found as it comes. Returns the final list, OBD-looking first.
    func scan(for duration: Duration, onUpdate: @escaping @Sendable ([Dongle]) -> Void) async throws -> [Dongle] {
        try await waitPoweredOn()
        queue.sync {
            discovered.removeAll()
            onScanUpdate = onUpdate
            central.scanForPeripherals(withServices: nil, options: [CBCentralManagerScanOptionAllowDuplicatesKey: false])
        }
        try? await Task.sleep(for: duration)
        return queue.sync {
            central.stopScan()
            onScanUpdate = nil
            return sortedDongles()
        }
    }

    private func sortedDongles() -> [Dongle] {
        discovered.values.map(\.dongle).sorted {
            $0.looksLikeOBD != $1.looksLikeOBD ? $0.looksLikeOBD : $0.rssi > $1.rssi
        }
    }

    // MARK: Connect

    /// Connects to a dongle (seen in a scan, or remembered from a previous session) and returns
    /// the serial link once notifications are on.
    func connect(to id: UUID) async throws -> BLELink {
        try await waitPoweredOn()
        let link = try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<BLELink, Error>) in
            queue.async { [self] in
                let peripheral = discovered[id]?.peripheral
                    ?? central.retrievePeripherals(withIdentifiers: [id]).first
                guard let peripheral else {
                    continuation.resume(throwing: ELMError("Dongle introuvable — relance une recherche"))
                    return
                }
                self.link?.closeOnQueue()
                connectContinuation = continuation
                connecting = peripheral
                peripheral.delegate = self
                central.connect(peripheral)
                queue.asyncAfter(deadline: .now() + 15) { [self] in
                    guard connecting === peripheral else { return }
                    fail("Délai de connexion dépassé")
                }
            }
        }
        self.queue.sync { self.link = link }
        return link
    }

    private func fail(_ message: String) {
        if let p = connecting { central.cancelPeripheralConnection(p) }
        connecting = nil
        connectContinuation?.resume(throwing: ELMError(message))
        connectContinuation = nil
    }

    fileprivate func disconnect(_ peripheral: CBPeripheral) {
        central.cancelPeripheralConnection(peripheral)
    }

    // MARK: State

    private func waitPoweredOn() async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            queue.async { [self] in
                if let error = stateError(central.state) {
                    continuation.resume(throwing: error)
                } else if central.state == .poweredOn {
                    continuation.resume()
                } else {
                    stateWaiters.append(continuation) // .unknown / .resetting: wait for the update
                }
            }
        }
    }

    private func stateError(_ state: CBManagerState) -> Error? {
        switch state {
        case .poweredOff: ELMError("Bluetooth désactivé")
        case .unauthorized: ELMError("Autorise le Bluetooth dans Réglages › ToyotaDash")
        case .unsupported: ELMError("Bluetooth indisponible sur cet appareil")
        default: nil
        }
    }

    fileprivate var queueForLink: DispatchQueue { queue }
}

// MARK: - CBCentralManagerDelegate

extension BluetoothManager: CBCentralManagerDelegate {

    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        let error = stateError(central.state)
        guard error != nil || central.state == .poweredOn else { return }
        let waiters = stateWaiters
        stateWaiters.removeAll()
        for w in waiters {
            if let error { w.resume(throwing: error) } else { w.resume() }
        }
    }

    func centralManager(_ central: CBCentralManager, didDiscover peripheral: CBPeripheral,
                        advertisementData: [String: Any], rssi RSSI: NSNumber) {
        let name = peripheral.name ?? advertisementData[CBAdvertisementDataLocalNameKey] as? String
        guard let name, !name.isEmpty else { return } // nameless beacons are never dongles
        discovered[peripheral.identifier] = (peripheral, Dongle(id: peripheral.identifier, name: name, rssi: RSSI.intValue))
        onScanUpdate?(sortedDongles())
    }

    func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        guard peripheral === connecting else { return }
        peripheral.discoverServices(nil)
    }

    func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?) {
        guard peripheral === connecting else { return }
        fail(error?.localizedDescription ?? "Connexion impossible")
    }

    func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: Error?) {
        if peripheral === connecting { fail("Dongle déconnecté") }
        if let link, link.peripheral === peripheral {
            link.inbox.close()
            self.link = nil
        }
    }
}

// MARK: - CBPeripheralDelegate

extension BluetoothManager: CBPeripheralDelegate {

    func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        guard peripheral === connecting else { return }
        let services = peripheral.services ?? []
        guard !services.isEmpty else { return fail("Aucun service Bluetooth sur ce dongle") }
        pendingServices = services.count
        for s in services { peripheral.discoverCharacteristics(nil, for: s) }
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        guard peripheral === connecting else { return }
        pendingServices -= 1
        guard pendingServices == 0 else { return }
        guard let (notify, write) = pickCharacteristics(peripheral) else {
            return fail("Ce n'est pas un dongle OBD (pas de port série Bluetooth)")
        }
        let newLink = BLELink(manager: self, peripheral: peripheral, write: write)
        link = newLink
        peripheral.setNotifyValue(true, for: notify)
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateNotificationStateFor characteristic: CBCharacteristic, error: Error?) {
        guard peripheral === connecting, let link else { return }
        if let error { return fail("Notifications refusées : \(error.localizedDescription)") }
        connecting = nil
        connectContinuation?.resume(returning: link)
        connectContinuation = nil
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?) {
        guard let link, link.peripheral === peripheral, let value = characteristic.value else { return }
        link.inbox.push(value)
    }

    func peripheral(_ peripheral: CBPeripheral, didWriteValueFor characteristic: CBCharacteristic, error: Error?) {
        link?.writeAcknowledged()
    }

    /// Known layouts first, then any service having both a notify and a write characteristic.
    private func pickCharacteristics(_ p: CBPeripheral) -> (CBCharacteristic, CBCharacteristic)? {
        let services = p.services ?? []
        for (service, notify, write) in Self.knownLayouts {
            guard let s = services.first(where: { $0.uuid == service }),
                  let n = s.characteristics?.first(where: { $0.uuid == notify }),
                  let w = s.characteristics?.first(where: { $0.uuid == write }) else { continue }
            return (n, w)
        }
        for s in services {
            let chars = s.characteristics ?? []
            guard let n = chars.first(where: { $0.properties.contains(.notify) || $0.properties.contains(.indicate) }),
                  let w = chars.first(where: { $0.properties.contains(.write) || $0.properties.contains(.writeWithoutResponse) })
            else { continue }
            return (n, w)
        }
        return nil
    }
}

// MARK: - Link

/// The serial link to a connected dongle, as an `ELMTransport`.
final class BLELink: ELMTransport, @unchecked Sendable {
    fileprivate let peripheral: CBPeripheral
    fileprivate let inbox = ByteInbox()
    private unowned let manager: BluetoothManager
    private let writeCharacteristic: CBCharacteristic
    private let writeType: CBCharacteristicWriteType
    private let ackLock = NSLock()
    private var ackContinuation: CheckedContinuation<Void, Never>?

    fileprivate init(manager: BluetoothManager, peripheral: CBPeripheral, write: CBCharacteristic) {
        self.manager = manager
        self.peripheral = peripheral
        self.writeCharacteristic = write
        // Without response when the dongle allows it: no wait for the ATT acknowledgement.
        self.writeType = write.properties.contains(.writeWithoutResponse) ? .withoutResponse : .withResponse
    }

    var name: String { peripheral.name ?? "Dongle" }

    func write(_ data: Data) async throws {
        guard !inbox.isClosed else { throw ELMError("Liaison Bluetooth perdue") }
        if writeType == .withoutResponse {
            manager.queueForLink.async { [self] in
                peripheral.writeValue(data, for: writeCharacteristic, type: .withoutResponse)
            }
        } else {
            await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
                ackLock.withLock { ackContinuation = c }
                manager.queueForLink.async { [self] in
                    peripheral.writeValue(data, for: writeCharacteristic, type: .withResponse)
                }
            }
        }
    }

    fileprivate func writeAcknowledged() {
        let c = ackLock.withLock { () -> CheckedContinuation<Void, Never>? in
            defer { ackContinuation = nil }
            return ackContinuation
        }
        c?.resume()
    }

    func read(timeout: Duration) async throws -> Data? {
        if let d = await inbox.next(timeout: timeout) { return d }
        if inbox.isClosed { throw ELMError("Liaison Bluetooth perdue") }
        return nil
    }

    func clearInput() { inbox.clear() }

    func close() {
        manager.queueForLink.async { [self] in closeOnQueue() }
    }

    fileprivate func closeOnQueue() {
        inbox.close()
        writeAcknowledged()
        manager.disconnect(peripheral)
    }
}
