import CoreBluetooth
import Foundation
struct WiFiCredentials {
    let ssid: String
    let passphrase: String
}
enum BluetoothError: Error, Equatable {
    case unsupported, off, denied, notFound
    case pairingFailed
    case timedOut(String)
    case disconnected
    case failed(String)
}
/// Finds a GR III over Bluetooth, wakes it and turns its Wi-Fi on.
@MainActor
final class CameraBluetooth: NSObject {
    enum Step: Equatable { case searching, connecting, pairing, waking, startingWiFi }
    private static let savedKey = "cameraPeripheral"
    private static let cameraInfo = CBUUID(string: "9A5ED1C5-74CC-4C50-B5B6-66A48E7CCFF1")
    private static let control = CBUUID(string: "0F291746-0C80-4726-87A7-3C501FD3B4B6")
    private static let cameraSvc = CBUUID(string: "4B445988-CAA0-4DD3-941D-37B4F52ACA86")
    private static let wlan = CBUUID(string: "F37F568F-9071-445D-A938-5441F2E82399")
    private static let pairedName = CBUUID(string: "FE3A32F8-A189-42DE-A391-BC81AE4DAA76")
    private static let modeUUID = CBUUID(string: "1452335A-EC7F-4877-B8AB-0F72E18BB295")
    private static let netType = CBUUID(string: "9111CDD0-9F01-45C4-A2D4-E09E8FB0424D")
    private static let ssidUUID = CBUUID(string: "90638E5A-E77D-409D-B550-78F7E1CA5AB4")
    private static let passUUID = CBUUID(string: "0F38279C-FE9E-461B-8596-81287E8C9A81")
    private enum Kind: Equatable {
        case powerOn, scan, connect, discoverServices
        case discoverCharacteristics(CBUUID), read(CBUUID), write(CBUUID)
        var needsLink: Bool {
            switch self { case .powerOn, .scan, .connect: return false; default: return true }
        }
    }
    private enum Response { case ok, read(Data?) }
    private struct Pending {
        let id: Int; let kind: Kind; let label: String
        let continuation: CheckedContinuation<Response, Error>
        var timeoutTask: Task<Void, Never>?
    }
    private var central: CBCentralManager?
    private var peripheral: CBPeripheral?
    private var pending: Pending?
    private var nextID = 0, runID = 0
    private var linkDown = false
    private var linkError: BluetoothError?
    // MARK: - Public
    /// Runs the full sequence. Keeps the link open on success.
    func startWiFi(onStep: @escaping (Step) -> Void) async throws -> WiFiCredentials {
        runID &+= 1
        let run = runID
        cancelPending(CancellationError()); stopScan(); dropLink()
        do {
            try Task.checkCancellation(); try await waitForBluetooth(); try Task.checkCancellation()
            onStep(.searching); log("searching for the camera")
            guard let central else { throw BluetoothError.failed("Bluetooth is not ready") }
            let camera = try await locateCamera(central, onStep: onStep)
            try Task.checkCancellation()
            let credentials = try await runSession(camera: camera, run: run, onStep: onStep)
            try Task.checkCancellation(); log("camera Wi-Fi is ready")
            return credentials
        } catch {
            if runID == run {
                log("Bluetooth setup failed: \(error)")
                stopScan(); cancelPending(error); dropLink()
                if (error as? BluetoothError) == .pairingFailed {
                    UserDefaults.standard.removeObject(forKey: Self.savedKey)
                    log("forgot the saved camera after a pairing failure")
                }
            }
            throw error
        }
    }
    /// Drops the link and fails any pending operation.
    func disconnect() {
        runID &+= 1
        stopScan(); cancelPending(BluetoothError.disconnected); dropLink()
    }
    // MARK: - Sequence
    private func waitForBluetooth() async throws {
        let manager = ensureCentral()
        _ = try await perform(.powerOn, timeout: 20, label: "Bluetooth starting") {
            self.handleState(manager.state)
        }
    }
    private func locateCamera(_ central: CBCentralManager, onStep: @escaping (Step) -> Void) async throws -> CBPeripheral {
        if let saved = UserDefaults.standard.string(forKey: Self.savedKey), let uuid = UUID(uuidString: saved),
           let camera = central.retrievePeripherals(withIdentifiers: [uuid]).first {
            log("trying the saved camera"); onStep(.connecting)
            do { try await connect(camera); return camera }
            catch let e as BluetoothError where e == .pairingFailed { throw e }
            catch is CancellationError { throw CancellationError() }
            catch {
                log("saved camera did not connect; scanning instead"); central.cancelPeripheralConnection(camera)
                peripheral = nil; linkDown = false; linkError = nil
            }
        } else if UserDefaults.standard.string(forKey: Self.savedKey) != nil {
            log("saved camera is not known to Bluetooth; scanning")
        }
        onStep(.searching); log("scanning for the camera")
        let found = try await scanForCamera(central)
        onStep(.connecting); try await connect(found)
        return found
    }
    private func scanForCamera(_ central: CBCentralManager) async throws -> CBPeripheral {
        do {
            _ = try await perform(.scan, timeout: 25, label: "looking for the camera") {
                central.scanForPeripherals(withServices: nil, options: nil)
            }
        } catch BluetoothError.timedOut(_) { stopScan(); throw BluetoothError.notFound }
        stopScan()
        guard let peripheral else { throw BluetoothError.notFound }
        return peripheral
    }
    private func connect(_ camera: CBPeripheral) async throws {
        peripheral = camera; camera.delegate = self; linkDown = false; linkError = nil
        log("connecting to the camera")
        do {
            _ = try await perform(.connect, timeout: 15, label: "connecting to the camera") {
                self.central?.connect(camera, options: nil)
            }
        } catch is CancellationError { throw CancellationError() }
        catch { central?.cancelPeripheralConnection(camera); throw error }
        linkDown = false; linkError = nil
        log("connected to the camera")
    }
    private func discover(_ camera: CBPeripheral) async throws {
        let wanted = [Self.cameraInfo, Self.control, Self.cameraSvc, Self.wlan]
        _ = try await perform(.discoverServices, timeout: 15, label: "finding the camera's services") {
            camera.discoverServices(wanted)
        }
        guard let services = camera.services else { throw BluetoothError.failed("The camera gave no Bluetooth services") }
        // A camera that is off may offer only some of them. `sequence` deals with what's missing.
        for uuid in wanted {
            guard let service = services.first(where: { $0.uuid == uuid }) else {
                log("a Bluetooth service is missing: \(uuid.uuidString.prefix(8))")
                continue
            }
            _ = try await perform(.discoverCharacteristics(uuid), timeout: 15, label: "finding the camera's settings") {
                camera.discoverCharacteristics(nil, for: service)
            }
        }
        log("camera settings found")
    }
    private func runSession(camera: CBPeripheral, run: Int, onStep: @escaping (Step) -> Void) async throws -> WiFiCredentials {
        var reconnects = 0, needsDiscover = true
        while true {
            if runID != run { throw CancellationError() }
            try Task.checkCancellation()
            do {
                if needsDiscover { try await discover(camera); needsDiscover = false }
                return try await sequence(camera: camera, run: run, onStep: onStep)
            } catch let error as BluetoothError where Self.isLinkTrouble(error) {
                if runID != run { throw error }
                // A silent camera can leave a dead link behind.
                central?.cancelPeripheralConnection(camera)
                while true {
                    guard reconnects < 5 else { throw BluetoothError.disconnected }
                    reconnects += 1; log("camera disconnected; reconnecting (\(reconnects) of 5)")
                    try await sleep(1)
                    if runID != run { throw CancellationError() }
                    onStep(.connecting)
                    do { try await connect(camera); needsDiscover = true; break }
                    catch let e as BluetoothError where e == .pairingFailed { throw e }
                    catch is CancellationError { throw CancellationError() }
                    catch { log("reconnect failed: \(error)") }
                }
            }
        }
    }
    private static func isLinkTrouble(_ error: BluetoothError) -> Bool {
        switch error {
        case .disconnected, .timedOut: return true
        default: return false
        }
    }
    /// Connecting alone is reported to wake a GR III, which then drops the link and offers all its
    /// services on the next one. Give it time, then start over.
    private func waitForFullCamera() async throws -> Never {
        log("the camera doesn't offer everything yet, waiting for it to start")
        try await sleep(6)
        throw BluetoothError.disconnected
    }
    private func sequence(camera: CBPeripheral, run: Int, onStep: @escaping (Step) -> Void) async throws -> WiFiCredentials {
        guard let modeChar = characteristic(Self.modeUUID, on: camera) else { try await waitForFullCamera() }
        let saved = UserDefaults.standard.string(forKey: Self.savedKey) == camera.identifier.uuidString
        if !saved { log("pairing with the camera"); onStep(.pairing) } else { log("reading the camera mode") }
        let mode: Int
        do { mode = try await readMode(modeChar, timeout: saved ? 10 : 90, label: "reading the camera mode") }
        catch let error as BluetoothError where !saved && Self.isLinkTrouble(error) {
            // The camera hangs up on phones that ask to pair while it isn't on Execute Pairing.
            // Asking again right away would only make it lock us out for a while.
            throw BluetoothError.pairingFailed
        }
        if !saved {
            UserDefaults.standard.set(camera.identifier.uuidString, forKey: Self.savedKey)
            log("camera paired and saved")
            try await writeDeviceName(camera)
        }
        if mode == 2 || mode == 4 {
            log("waking the camera"); onStep(.waking)
            do { try await write(modeChar, Data([1]), timeout: 10, label: "waking the camera") }
            catch let e as BluetoothError where e == .pairingFailed || e == .disconnected { throw e }
            catch is CancellationError { throw CancellationError() }
            catch { log("wake write failed; waiting") }
            let deadline = Date().addingTimeInterval(30)
            while true {
                try Task.checkCancellation(); try await sleep(1)
                if runID != run { throw CancellationError() }
                let remaining = deadline.timeIntervalSinceNow
                if remaining <= 0 { throw BluetoothError.timedOut("waking the camera") }
                let now: Int
                do { now = try await readMode(modeChar, timeout: min(10, remaining), label: "waking the camera") }
                catch BluetoothError.timedOut(_) { continue }
                if now == 0 || now == 1 || now == 3 { break }
            }
        }
        guard let netChar = characteristic(Self.netType, on: camera), let ssidChar = characteristic(Self.ssidUUID, on: camera),
              let passChar = characteristic(Self.passUUID, on: camera) else { try await waitForFullCamera() }
        log("starting the camera Wi-Fi"); onStep(.startingWiFi)
        let networkName = decodeText(try await read(ssidChar, timeout: 10, label: "reading the Wi-Fi name"))
        AppLog.shared.hide(networkName)
        let password = decodeText(try await read(passChar, timeout: 10, label: "reading the Wi-Fi password"))
        AppLog.shared.hide(password)
        try await enableWiFi(netChar, run: run)
        guard !networkName.isEmpty else { throw BluetoothError.failed("The camera gave no Wi-Fi name") }
        return WiFiCredentials(ssid: networkName, passphrase: password)
    }
    private func writeDeviceName(_ camera: CBPeripheral) async throws {
        guard let char = characteristic(Self.pairedName, on: camera) else { return }
        do { try await write(char, Data("iPhone".utf8), timeout: 10, label: "setting the camera name") }
        catch let e as BluetoothError where e == .pairingFailed || e == .disconnected { throw e }
        catch is CancellationError { throw CancellationError() }
        catch { log("could not set the camera's device name") }
    }
    private func enableWiFi(_ char: CBCharacteristic, run: Int) async throws {
        var retries = 0
        while true {
            do { try await write(char, Data([1]), timeout: 10, label: "starting the camera Wi-Fi"); return }
            catch let e as BluetoothError where e == .pairingFailed || e == .disconnected { throw e }
            catch is CancellationError { throw CancellationError() }
            catch {
                retries += 1; if retries > 10 { throw error }
                log("camera not ready for Wi-Fi yet; trying again"); try await sleep(1.5)
                if runID != run { throw CancellationError() }
            }
        }
    }
    // MARK: - Characteristics
    private func characteristic(_ uuid: CBUUID, on camera: CBPeripheral) -> CBCharacteristic? { camera.services?.flatMap { $0.characteristics ?? [] }.first { $0.uuid == uuid } }
    private func readMode(_ char: CBCharacteristic, timeout: TimeInterval, label: String) async throws -> Int {
        guard let data = try await read(char, timeout: timeout, label: label), let byte = data.first else { throw BluetoothError.failed("The camera gave no operation mode") }
        let mode = Int(Int8(bitPattern: byte))
        log("camera operation mode \(mode)")
        return mode
    }
    private func read(_ char: CBCharacteristic, timeout: TimeInterval, label: String) async throws -> Data? {
        guard let camera = peripheral else { throw BluetoothError.disconnected }
        let response = try await perform(.read(char.uuid), timeout: timeout, label: label) { camera.readValue(for: char) }
        guard case .read(let data) = response else { throw BluetoothError.failed("Unexpected Bluetooth reply") }
        return data
    }
    private func write(_ char: CBCharacteristic, _ data: Data, timeout: TimeInterval, label: String) async throws {
        guard let camera = peripheral else { throw BluetoothError.disconnected }
        _ = try await perform(.write(char.uuid), timeout: timeout, label: label) {
            camera.writeValue(data, for: char, type: .withResponse)
        }
    }
    private func decodeText(_ data: Data?) -> String { String(decoding: (data ?? Data()).prefix { $0 != 0 }, as: UTF8.self) }
    // MARK: - Bluetooth plumbing
    private func ensureCentral() -> CBCentralManager {
        if let central { return central }
        let manager = CBCentralManager(delegate: self, queue: .main)
        central = manager; return manager
    }
    private func stopScan() { if let central, central.isScanning { central.stopScan() } }
    private func dropLink() {
        if let peripheral { central?.cancelPeripheralConnection(peripheral) }
        peripheral = nil; linkDown = false; linkError = nil
    }
    private func sleep(_ seconds: TimeInterval) async throws {
        try await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
    }
    /// Starts one CoreBluetooth operation and waits for its one delegate callback.
    private func perform(_ kind: Kind, timeout: TimeInterval, label: String, start: @escaping () -> Void) async throws -> Response {
        cancelPending(CancellationError())
        if kind.needsLink, linkDown || linkError != nil { throw linkError ?? BluetoothError.disconnected }
        try Task.checkCancellation()
        let id = nextID; nextID &+= 1
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Response, Error>) in
                pending = Pending(id: id, kind: kind, label: label, continuation: continuation, timeoutTask: nil)
                let timer = Task { @MainActor [weak self] in
                    do { try await Task.sleep(nanoseconds: UInt64(max(0, timeout) * 1_000_000_000)) } catch { return }
                    self?.expire(id: id)
                }
                pending?.timeoutTask = timer; start()
            }
        } onCancel: {
            Task { @MainActor [weak self] in self?.cancelPending(CancellationError(), id: id) }
        }
    }
    private func succeed(_ kind: Kind, _ response: Response = .ok) {
        guard let p = pending, p.kind == kind else { return }
        pending = nil; p.timeoutTask?.cancel(); p.continuation.resume(returning: response)
    }
    private func fail(_ kind: Kind? = nil, _ error: Error) {
        guard let p = pending else { return }
        if let kind, p.kind != kind { return }
        pending = nil; p.timeoutTask?.cancel(); p.continuation.resume(throwing: error)
    }
    private func expire(id: Int) {
        guard let p = pending, p.id == id else { return }
        log("\(p.label) timed out")
        pending = nil; p.timeoutTask?.cancel()
        p.continuation.resume(throwing: BluetoothError.timedOut(p.label))
    }
    private func cancelPending(_ error: Error, id: Int? = nil) {
        guard let p = pending else { return }
        if let id, p.id != id { return }
        pending = nil; p.timeoutTask?.cancel(); p.continuation.resume(throwing: error)
    }
    private func isCamera(_ peripheral: CBPeripheral, advertisementData: [String: Any]) -> Bool {
        if let services = advertisementData[CBAdvertisementDataServiceUUIDsKey] as? [CBUUID],
           services.contains(Self.cameraInfo) || services.contains(Self.control) { return true }
        if let data = advertisementData[CBAdvertisementDataManufacturerDataKey] as? Data,
           data.prefix(2) == Data([0x5F, 0x06]) { return true }
        let name = (advertisementData[CBAdvertisementDataLocalNameKey] as? String) ?? peripheral.name ?? ""
        return name.hasPrefix("GR_") || name.hasPrefix("RICOH")
    }
    private func handleState(_ state: CBManagerState) {
        switch state {
        case .poweredOn: log("Bluetooth is on"); succeed(.powerOn)
        case .unknown, .resetting: log("Bluetooth is starting")
        case .unsupported: log("Bluetooth is not supported"); fail(nil, BluetoothError.unsupported)
        case .unauthorized: log("Bluetooth permission was denied"); fail(nil, BluetoothError.denied)
        case .poweredOff: log("Bluetooth is off"); fail(nil, BluetoothError.off)
        @unknown default: log("Bluetooth is in an unknown state")
        }
    }
    private func mapError(_ error: Error) -> BluetoothError {
        let ns = error as NSError
        log("Bluetooth error \(ns.domain) \(ns.code)")
        if ns.domain == CBATTErrorDomain {
            let code = CBATTError.Code(rawValue: ns.code)
            if code == .insufficientAuthentication || code == .insufficientEncryption || code == .insufficientAuthorization {
                return .pairingFailed
            }
        }
        if ns.domain == CBErrorDomain {
            let code = CBError.Code(rawValue: ns.code)
            if code == .peerRemovedPairingInformation || code == .encryptionTimedOut { return .pairingFailed }
        }
        return .failed("Bluetooth error \(ns.domain) \(ns.code)")
    }
}
extension CameraBluetooth: CBCentralManagerDelegate {
    nonisolated func centralManagerDidUpdateState(_ central: CBCentralManager) { MainActor.assumeIsolated { handleState(central.state) } }
    nonisolated func centralManager(_ central: CBCentralManager, didDiscover peripheral: CBPeripheral, advertisementData: [String: Any], rssi RSSI: NSNumber) {
        MainActor.assumeIsolated {
            guard pending?.kind == .scan, isCamera(peripheral, advertisementData: advertisementData) else { return }
            log("found a camera, signal \(RSSI.intValue)"); self.peripheral = peripheral; linkDown = false; linkError = nil; succeed(.scan)
        }
    }
    nonisolated func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        MainActor.assumeIsolated { guard peripheral === self.peripheral else { return }; linkDown = false; linkError = nil; succeed(.connect) }
    }
    nonisolated func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?) {
        MainActor.assumeIsolated {
            if peripheral !== self.peripheral { return }
            fail(.connect, error.map { mapError($0) } ?? BluetoothError.failed("The camera did not connect"))
        }
    }
    nonisolated func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: Error?) {
        MainActor.assumeIsolated {
            if peripheral !== self.peripheral { return }
            linkDown = true; linkError = (error.map { mapError($0) } == .pairingFailed) ? .pairingFailed : nil; log("camera disconnected")
            guard let p = pending, p.kind != .powerOn, p.kind != .scan else { return }
            fail(nil, linkError ?? BluetoothError.disconnected)
        }
    }
}
extension CameraBluetooth: CBPeripheralDelegate {
    nonisolated func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        MainActor.assumeIsolated { guard peripheral === self.peripheral else { return }; if let error { fail(.discoverServices, mapError(error)) } else { succeed(.discoverServices) } }
    }
    nonisolated func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        MainActor.assumeIsolated {
            guard service.peripheral === self.peripheral else { return }
            let kind = Kind.discoverCharacteristics(service.uuid); if let error { fail(kind, mapError(error)) } else { succeed(kind) }
        }
    }
    nonisolated func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?) {
        MainActor.assumeIsolated {
            guard characteristic.service?.peripheral === self.peripheral else { return }
            let kind = Kind.read(characteristic.uuid); if let error { fail(kind, mapError(error)) } else { succeed(kind, .read(characteristic.value)) }
        }
    }
    nonisolated func peripheral(_ peripheral: CBPeripheral, didWriteValueFor characteristic: CBCharacteristic, error: Error?) {
        MainActor.assumeIsolated {
            guard characteristic.service?.peripheral === self.peripheral else { return }
            let kind = Kind.write(characteristic.uuid); if let error { fail(kind, mapError(error)) } else { succeed(kind) }
        }
    }
}
