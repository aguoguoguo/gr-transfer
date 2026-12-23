import Observation
import UIKit

/// The app's state: which screen is showing, the link to the camera, the photo lists and the
/// current transfer.
@MainActor
@Observable
final class AppModel {
    enum Screen: Equatable { case connect, pick, transfer }

    enum Connection: Equatable {
        case idle
        /// Trying by itself. The text says what it's doing.
        case working(String)
        /// Austin is joining the camera's Wi-Fi in Settings, and the app waits for it to answer.
        case manual
        case failed(title: String, message: String)
    }

    private(set) var screen: Screen = .connect
    private(set) var connection: Connection = .idle
    private(set) var battery: Int?
    private(set) var newPhotos: [CameraPhoto] = []
    private(set) var oldPhotos: [CameraPhoto] = []
    var selection: Set<String> = [] { didSet { if selection != oldValue { loadSizes() } } }
    var size: TransferSize {
        didSet {
            UserDefaults.standard.set(size.rawValue, forKey: Keys.size)
            loadSizes()
        }
    }
    private(set) var session: TransferSession?
    /// A problem to show in an alert.
    var alert: String?

    let loader: PhotoLoader
    @ObservationIgnored private let camera: CameraAPI
    @ObservationIgnored private let ledger: TransferLedger
    @ObservationIgnored private let saver = PhotoSaver()
    @ObservationIgnored private let bluetooth = CameraBluetooth()
    @ObservationIgnored private var probing: Task<Void, Never>?
    @ObservationIgnored private var joining: Task<Void, Never>?
    @ObservationIgnored private var transferring: Task<Void, Never>?

    private enum Keys {
        static let size = "transferSize"
        static let connectedBefore = "connectedBefore"
        /// Written by CameraBluetooth once a camera is paired.
        static let paired = "cameraPeripheral"
    }

    init(camera: CameraAPI = CameraClient(), ledger saved: TransferLedger? = nil) {
        let ledger = saved ?? .standard()
        self.camera = camera
        self.ledger = ledger
        size = TransferSize(rawValue: UserDefaults.standard.string(forKey: Keys.size) ?? "") ?? .xs
        loader = PhotoLoader(camera: camera)
        loader.onInfo = { [weak self] photo, info in
            guard let self, self.ledger.check(photo, taken: info.taken) else { return }
            log("\(photo.id) is a different photo from the one saved before")
            self.sort(self.newPhotos + self.oldPhotos)
        }
        loader.onLost = { [weak self] in self?.lostWhilePicking() }
        let info = Bundle.main.infoDictionary
        log("app \(info?["CFBundleShortVersionString"] ?? "?"), iOS \(UIDevice.current.systemVersion), "
            + "Wi-Fi permission in profile: \(WiFiJoiner.profileAllowsJoining.map(String.init) ?? "no profile"), "
            + "\(ledger.count) photos saved before")
    }

    var isPaired: Bool { UserDefaults.standard.string(forKey: Keys.paired) != nil }

    // MARK: Connecting

    /// At launch: if the phone is already on the camera's Wi-Fi, go straight to the photos.
    /// Not on the very first launch, so the local network question doesn't come out of nowhere.
    func launch() async {
        guard UserDefaults.standard.bool(forKey: Keys.connectedBefore), screen == .connect, connection == .idle,
              let status = try? await camera.status(timeout: 2) else { return }
        if connection == .idle { await connected(status) }
    }

    /// The Connect button: Bluetooth wakes the camera, then iOS joins its Wi-Fi. Meanwhile the app
    /// keeps looking for the camera, so joining by hand works at any moment too.
    func connect() {
        stopConnecting()
        log("connect")
        connection = .working("Looking for your camera…")
        probe()
        joining = Task { [weak self] in await self?.joinAutomatically() }
    }

    func joinMyself() {
        stopConnecting()
        log("join by hand")
        connection = .manual
        probe()
    }

    func cancelConnecting() {
        stopConnecting()
        bluetooth.disconnect()
        connection = .idle
    }

    private func stopConnecting() {
        probing?.cancel()
        joining?.cancel()
        probing = nil
        joining = nil
    }

    private func probe() {
        probing?.cancel()
        probing = Task { [weak self] in
            while !Task.isCancelled {
                guard let camera = self?.camera else { return }
                do {
                    let status = try await camera.status(timeout: 3)
                    guard !Task.isCancelled else { return }
                    // A new task, because connecting cancels this one.
                    Task { await self?.connected(status) }
                    return
                } catch {
                    try? await Task.sleep(for: .seconds(1.5))
                }
            }
        }
    }

    private func joinAutomatically() async {
        do {
            let wifi = try await bluetooth.startWiFi { [weak self] step in self?.show(step) }
            try Task.checkCancellation()
            // iOS can report success without really being on the network, so ask again if the
            // camera hasn't answered. `probe` ends this task when it does.
            for _ in 1...4 {
                connection = .working("Joining its Wi-Fi…")
                try await WiFiJoiner.join(wifi)
                try await Task.sleep(for: .seconds(12))
                log("joined, but the camera hasn't answered yet")
            }
            fail("The iPhone joined the camera’s Wi-Fi, but the camera isn’t answering. If iOS asked about the local network, it needs to be allowed in Settings, Apps, GR Transfer.")
        } catch {
            guard !Task.isCancelled else { return }
            log("connect failed: \(error)")
            fail(Self.explain(error))
        }
    }

    private func show(_ step: CameraBluetooth.Step) {
        guard joining?.isCancelled == false else { return }
        switch step {
        case .searching: connection = .working("Looking for your camera…")
        case .connecting: connection = .working("Connecting to your camera…")
        case .pairing: connection = .working("Enter the code shown on the camera")
        case .waking: connection = .working("Waking the camera…")
        case .startingWiFi: connection = .working("Turning on its Wi-Fi…")
        }
    }

    private func fail(_ message: String) {
        // `probe` keeps going, so joining by hand from here still works.
        joining = nil
        connection = .failed(title: "Couldn’t connect", message: message)
    }

    static func explain(_ error: Error) -> String {
        switch error {
        case BluetoothError.off, BluetoothError.unsupported:
            return "Bluetooth is off. Turn it on, or join the camera’s Wi-Fi yourself."
        case BluetoothError.denied:
            return "GR Transfer isn’t allowed to use Bluetooth. Allow it in Settings, Apps, GR Transfer, or join the camera’s Wi-Fi yourself."
        case BluetoothError.notFound:
            return "No camera found over Bluetooth. On the camera, open MENU, E6, Bluetooth Setting and set Action Mode to On anytime."
        case BluetoothError.pairingFailed:
            return "Pairing didn’t work. In iPhone Settings, Bluetooth, forget the GR if it’s listed. Then choose Execute Pairing on the camera and connect again."
        case WiFiJoiner.JoinError.declined:
            return "The iPhone wasn’t allowed to join the camera’s Wi-Fi. Connect again and tap Join."
        case WiFiJoiner.JoinError.noPermission:
            return "This copy of the app can’t join Wi-Fi by itself. The camera’s Wi-Fi is on, so join it yourself."
        case WiFiJoiner.JoinError.notFound:
            return "The camera’s Wi-Fi didn’t show up. Connect again, or join it yourself."
        default:
            return "The camera stopped answering over Bluetooth. Turn it on and connect again, or join its Wi-Fi yourself."
        }
    }

    private func connected(_ status: CameraStatus) async {
        stopConnecting()
        log("connected: \(status.model), firmware \(status.firmware ?? "?"), battery \(status.battery.map(String.init) ?? "?")")
        UserDefaults.standard.set(true, forKey: Keys.connectedBefore)
        battery = status.battery
        if let session, session.phase == .lost {
            connection = .idle
            return run(session)
        }
        connection = .working("Reading the photo list…")
        do {
            try await loadPhotos()
            connection = .idle
            screen = .pick
            loader.resume()
        } catch {
            log("photo list: \(error)")
            connection = .failed(title: "Couldn’t read the photos", message: "The camera is connected, but it didn’t send its photo list. Connect again.")
        }
    }

    private func lostWhilePicking() {
        guard screen == .pick else { return }
        log("camera lost while picking")
        screen = .connect
        connection = .failed(title: "Camera disconnected", message: "Turn it back on and connect again. Your selection is kept.")
        probe()
    }

    /// The app came back to the front or left it.
    func becameActive(_ active: Bool) {
        guard active else {
            // Polling in the background would only drain both batteries.
            if joining == nil { probing?.cancel() }
            return
        }
        switch (screen, connection) {
        case (.connect, .manual), (.connect, .failed), (.transfer, .manual), (.transfer, .failed): probe()
        case (.pick, _): Task { await refresh() }
        default: break
        }
    }

    func turnOffCamera() async {
        log("turn off camera")
        do { try await camera.powerOff() } catch { log("turn off: \(error)") }
        bluetooth.disconnect()
        session = nil
        selection = []
        connection = .idle
        screen = .connect
    }

    // MARK: Picking

    var allNewSelected: Bool { !newPhotos.isEmpty && newPhotos.allSatisfy { selection.contains($0.id) } }

    func toggleAll() {
        selection = allNewSelected ? [] : selection.union(newPhotos.map(\.id))
    }

    private var selectedPhotos: [CameraPhoto] { (newPhotos + oldPhotos).filter { selection.contains($0.id) } }

    /// Real size of the selection, or nil while any of it is unknown. The camera only gives sizes
    /// for full files.
    var selectedBytes: Int? {
        _ = loader.version
        guard size == .full else { return nil }
        var total = 0
        for id in selection {
            guard let bytes = loader.info[id]?.size else { return nil }
            total += bytes
        }
        return total
    }

    private func loadSizes() {
        loader.wantDetails(size == .full ? selectedPhotos : [])
    }

    func refresh() async {
        guard screen == .pick else { return }
        do {
            battery = try await camera.status(timeout: 5).battery
            try await loadPhotos()
            loader.resume()
        } catch {
            if (try? await camera.status(timeout: 5)) == nil { lostWhilePicking() }
        }
    }

    private func loadPhotos() async throws {
        let photos = try await camera.photos()
        // After a card is formatted, names can start again. If the newest "already transferred"
        // photo of a folder is really another picture, check the whole folder.
        for folder in Set(photos.map(\.folder)) {
            let known = photos.filter { $0.folder == folder && ledger.contains($0) }
            guard let newest = known.first, let info = try? await camera.info(newest),
                  ledger.check(newest, taken: info.taken) else { continue }
            log("file names were reused in \(folder), checking \(known.count)")
            for photo in known.dropFirst() {
                if let info = try? await camera.info(photo) { ledger.check(photo, taken: info.taken) }
            }
        }
        sort(photos)
        log("\(newPhotos.count) new, \(oldPhotos.count) already transferred")
    }

    private func sort(_ photos: [CameraPhoto]) {
        newPhotos = photos.filter { !ledger.contains($0) }.sorted(by: CameraPhoto.newestFirst)
        oldPhotos = photos.filter { ledger.contains($0) }.sorted(by: CameraPhoto.newestFirst)
        selection.formIntersection(photos.map(\.id))
    }

    // MARK: Transferring

    func transfer() async {
        let photos = selectedPhotos
        guard !photos.isEmpty else { return }
        do { try await saver.requestAccess() } catch {
            alert = error.localizedDescription
            return
        }
        // A second tap can get here while the permission question is up.
        guard screen == .pick, transferring == nil else { return }
        let sizes = photos.reduce(into: [String: Int]()) { $0[$1.id] = loader.info[$1.id]?.size }
        let session = TransferSession(photos: photos, size: size, sizes: sizes, camera: camera, ledger: ledger) { [saver] file, photo in
            try await saver.save(file, name: photo.file)
        }
        self.session = session
        screen = .transfer
        await loader.pause()
        run(session)
    }

    private func run(_ session: TransferSession) {
        guard transferring == nil else { return }
        UIApplication.shared.isIdleTimerDisabled = true
        // Gives iOS a reason to let the current photo finish if the app leaves the screen.
        var background = UIBackgroundTaskIdentifier.invalid
        let endBackground = {
            UIApplication.shared.endBackgroundTask(background)
            background = .invalid
        }
        // iOS ends the whole app if this isn't given back in time.
        background = UIApplication.shared.beginBackgroundTask { endBackground() }
        transferring = Task { [weak self] in
            await session.run()
            UIApplication.shared.isIdleTimerDisabled = false
            endBackground()
            guard let self else { return }
            self.transferring = nil
            self.sort(self.newPhotos + self.oldPhotos)
            if session.phase == .stopped { self.backToPhotos() }
        }
    }

    func stopTransfer() { transferring?.cancel() }

    /// From the Dropout screen: find the camera again, then carry on with the rest.
    func reconnect() {
        if isPaired { connect() } else { joinMyself() }
    }

    /// After Photos refused a picture.
    func retrySaving() async {
        guard let session else { return }
        do { try await saver.requestAccess() } catch {
            alert = error.localizedDescription
            return
        }
        run(session)
    }

    func backToPhotos() {
        stopConnecting()
        connection = .idle
        if let session { selection.subtract(session.saved) }
        session = nil
        screen = .pick
        loader.resume()
    }
}

extension CameraPhoto {
    /// Folders count up (100RICOH, 101RICOH), and so do file names inside them.
    static func newestFirst(_ a: CameraPhoto, _ b: CameraPhoto) -> Bool {
        if a.folder != b.folder {
            let x = Int(a.folder.prefix { $0.isNumber }) ?? 0, y = Int(b.folder.prefix { $0.isNumber }) ?? 0
            return x == y ? a.folder > b.folder : x > y
        }
        return a.file > b.file
    }
}
