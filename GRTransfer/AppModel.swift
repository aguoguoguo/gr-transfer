import Observation
import UIKit

/// The app's state: the link to the camera, the photos and what's shown of them, and the current transfer.
@MainActor
@Observable
final class AppModel {
    enum Tab: Hashable { case photos, transfers, camera }
    /// The three choices above the grid.
    enum Show: Hashable, CaseIterable { case all, new, transferred }
    enum Only: Hashable { case favourites, skipped }
    enum Mark: Equatable {
        case new, skipped
        /// "XS" or "Full", or nil for photos saved by version 1, which didn't write it down.
        case transferred(TransferSize?)
    }

    enum Connection: Equatable {
        case idle
        /// Trying by itself. The text says what it's doing.
        case working(String)
        /// Austin is joining the camera's Wi-Fi in Settings, and the app waits for it to answer.
        case manual
        case failed(title: String, message: String)
    }

    struct ShareFiles: Identifiable {
        let id = UUID()
        let files: [URL]
    }

    // MARK: State

    var tab: Tab = .photos
    /// The Connect screen covers everything.
    private(set) var showsConnect: Bool
    /// The transfer screen covers everything. Hidden, the transfer goes on.
    var showsTransfer = false
    /// The photo that's open full screen.
    var viewing: CameraPhoto? { didSet { if viewing != oldValue { focusLoader() } } }

    private(set) var connection: Connection = .idle
    private(set) var isConnected = false
    /// The camera was there and stopped answering.
    private(set) var wasCutOff = false
    private(set) var status: CameraStatus?

    /// Everything on the camera, newest first.
    private(set) var photos: [CameraPhoto] = []
    /// What the grid shows.
    private(set) var sections: [PhotoSection] = []
    /// The same photos in one row, for swiping.
    private(set) var order: [CameraPhoto] = []
    private(set) var newPhotos: [CameraPhoto] = []
    private(set) var transferredCount = 0
    var show: Show = .all { didSet { if show != oldValue { rebuild() } } }
    var only: Only? { didSet { if only != oldValue { rebuild() } } }
    var oldestFirst = false { didSet { if oldestFirst != oldValue { rebuild(); fillLoader() } } }

    private(set) var isSelecting = false
    var selection: Set<String> = [] { didSet { if selection != oldValue { loadSizes() } } }
    var size: TransferSize {
        didSet {
            UserDefaults.standard.set(size.rawValue, forKey: Keys.size)
            loadSizes()
        }
    }

    private(set) var session: TransferSession?
    /// Photos can't be saved until Austin allows it in Settings.
    var photosDenied = false
    /// A short message to show in an alert.
    var notice: String?
    var shareFiles: ShareFiles?
    private(set) var isPreparingShare = false

    // Settings
    var albumName: String {
        didSet {
            UserDefaults.standard.set(albumName, forKey: Keys.album)
            saver.albumName = albumName
        }
    }
    var connectsOnOpen: Bool { didSet { UserDefaults.standard.set(connectsOnOpen, forKey: Keys.connectsOnOpen) } }
    var turnsOffWhenFinished: Bool { didSet { UserDefaults.standard.set(turnsOffWhenFinished, forKey: Keys.turnsOff) } }

    /// Goes up when the ledger, the library or the catalogue changes, because those aren't observable.
    private var revision = 0

    let loader: PhotoLoader
    @ObservationIgnored private let camera: CameraAPI
    @ObservationIgnored private let ledger: TransferLedger
    @ObservationIgnored private let library: Library
    @ObservationIgnored private let catalog: Catalog
    @ObservationIgnored private let saver = PhotoSaver()
    @ObservationIgnored private let bluetooth = CameraBluetooth()
    @ObservationIgnored private var probing: Task<Void, Never>?
    @ObservationIgnored private var joining: Task<Void, Never>?
    @ObservationIgnored private var transferring: Task<Void, Never>?
    /// Connecting by itself when the app opens. Not finding the camera is no news then.
    @ObservationIgnored private var isQuiet = false
    /// Austin tapped "Connect and transfer".
    @ObservationIgnored private var transfersWhenConnected = false
    /// Photos to transfer right after the current batch.
    @ObservationIgnored private var nextUp: Set<String> = []
    @ObservationIgnored private var leftAt: Date?
    /// Saves without Photos, for tests.
    @ObservationIgnored private let testSave: ((URL, CameraPhoto) async throws -> String?)?

    private enum Keys {
        static let size = "transferSize"
        static let connectedBefore = "connectedBefore"
        /// Written by CameraBluetooth once a camera is paired.
        static let paired = "cameraPeripheral"
        static let album = "albumName"
        static let connectsOnOpen = "connectsOnOpen"
        static let turnsOff = "turnsOffWhenFinished"
    }

    init(camera: CameraAPI = CameraClient(), ledger savedLedger: TransferLedger? = nil, library savedLibrary: Library? = nil,
         catalog savedCatalog: Catalog? = nil, testSave: ((URL, CameraPhoto) async throws -> String?)? = nil) {
        let ledger = savedLedger ?? .standard()
        let catalog = savedCatalog ?? .standard()
        let defaults = UserDefaults.standard
        self.camera = camera
        self.ledger = ledger
        self.library = savedLibrary ?? .standard()
        self.catalog = catalog
        self.testSave = testSave
        size = TransferSize(rawValue: defaults.string(forKey: Keys.size) ?? "") ?? .xs
        albumName = defaults.string(forKey: Keys.album) ?? PhotoSaver.defaultAlbum
        connectsOnOpen = defaults.object(forKey: Keys.connectsOnOpen) as? Bool ?? true
        turnsOffWhenFinished = defaults.bool(forKey: Keys.turnsOff)
        photos = catalog.photos
        showsConnect = catalog.photos.isEmpty
        loader = PhotoLoader(camera: camera, catalog: catalog)
        saver.albumName = albumName
        loader.onInfo = { [weak self] photo, info in
            guard let self, self.ledger.check(photo, taken: info.taken) else { return }
            log("\(photo.id) is a different photo from the one saved before")
        }
        loader.onDetails = { [weak self] in self?.rebuild() }
        loader.onLost = { [weak self] in self?.lostWhileBrowsing() }
        loader.savedCopy = { [weak self] photo in
            guard let self, let asset = self.ledger.record(of: photo)?.asset else { return nil }
            return await self.saver.image(asset)
        }
        // The check from last time isn't written in the ledger.
        for photo in photos { ledger.check(photo, taken: catalog.info[photo.id]?.taken) }
        rebuild()
        let info = Bundle.main.infoDictionary
        log("app \(info?["CFBundleShortVersionString"] ?? "?"), iOS \(UIDevice.current.systemVersion), "
            + "Wi-Fi permission in profile: \(WiFiJoiner.profileAllowsJoining.map(String.init) ?? "no profile"), "
            + "\(ledger.count) photos saved before, \(photos.count) known")
    }

    var isPaired: Bool { UserDefaults.standard.string(forKey: Keys.paired) != nil }
    /// "GR III"
    var cameraName: String {
        guard let model = status?.model else { return "GR III" }
        return model.replacingOccurrences(of: "RICOH ", with: "", options: .caseInsensitive)
    }
    /// When the camera last sent its list.
    var lastSeen: Date? { _ = revision; return catalog.seen }
    var isTransferring: Bool { session?.phase == .running || session?.phase == .ready }

    // MARK: Connecting

    /// When the app opens: if the phone is already on the camera's Wi-Fi, use it. Otherwise look for
    /// the camera, if Settings says so. Not on the very first launch, so the local network question
    /// doesn't come out of nowhere.
    func launch() async {
        guard UserDefaults.standard.bool(forKey: Keys.connectedBefore), isAway else { return }
        let answer = try? await camera.status(timeout: 2)
        guard isAway else { return }
        if let answer { return await connected(answer) }
        if connectsOnOpen, isPaired { connect(quietly: true) }
    }

    /// Not connected, and nobody is busy connecting.
    private var isAway: Bool { !isConnected && connection == .idle && probing == nil && session == nil }

    /// The Connect button: Bluetooth wakes the camera, then iOS joins its Wi-Fi. Meanwhile the app
    /// keeps looking for the camera, so joining by hand works at any moment too.
    func connect(quietly: Bool = false) {
        stopConnecting()
        log(quietly ? "connect on open" : "connect")
        isQuiet = quietly
        if !quietly { coverWithConnect() }
        connection = .working("Looking for your camera…")
        probe()
        joining = Task { [weak self] in await self?.joinAutomatically() }
    }

    func joinMyself() {
        stopConnecting()
        log("join by hand")
        isQuiet = false
        coverWithConnect()
        connection = .manual
        probe()
    }

    /// After a dropout the transfer screen shows how connecting goes.
    private func coverWithConnect() {
        if session?.phase == .lost { showsTransfer = true } else { showsConnect = true }
    }

    func cancelConnecting() {
        stopConnecting()
        bluetooth.disconnect()
        transfersWhenConnected = false
        connection = .idle
    }

    func browseWithoutCamera() {
        cancelConnecting()
        showsConnect = false
        tab = .photos
    }

    func openConnect() {
        coverWithConnect()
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
            let wifi = try await bluetooth.startWiFi { [weak self] step in self?.follow(step) }
            try Task.checkCancellation()
            // iOS can report success without really being on the network, so ask again if the
            // camera hasn't answered. `probe` ends this task when it does.
            for _ in 1...4 {
                connection = .working("Joining its Wi-Fi…")
                try await WiFiJoiner.join(wifi)
                try await Task.sleep(for: .seconds(12))
                log("joined, but the camera hasn't answered yet")
            }
            fail("Couldn’t connect", "The iPhone joined the camera’s Wi-Fi, but the camera isn’t answering. If iOS asked about the local network, it needs to be allowed in Settings, Apps, GR Transfer.")
        } catch {
            guard !Task.isCancelled else { return }
            log("connect failed: \(error)")
            var title = "Couldn’t connect"
            if case BluetoothError.notFound = error { title = "Couldn’t find your GR III" }
            fail(title, Self.explain(error))
        }
    }

    private func follow(_ step: CameraBluetooth.Step) {
        guard joining?.isCancelled == false else { return }
        switch step {
        case .searching: connection = .working("Looking for your camera…")
        case .connecting: connection = .working("Connecting to your camera…")
        case .pairing:
            coverWithConnect()
            connection = .working("Enter the code shown on the camera")
        case .waking: connection = .working("Waking the camera…")
        case .startingWiFi: connection = .working("Turning on its Wi-Fi…")
        }
    }

    private func fail(_ title: String, _ message: String) {
        joining = nil
        if isQuiet, !showsConnect {
            stopConnecting()
            connection = .idle
        } else {
            // `probe` keeps going, so joining by hand from here still works.
            connection = .failed(title: title, message: message)
        }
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
        log("connected: \(status.model), firmware \(status.firmware ?? "?"), battery \(status.battery.map(String.init) ?? "?"), "
            + "shots left \(status.shotsLeft.map(String.init) ?? "?")")
        UserDefaults.standard.set(true, forKey: Keys.connectedBefore)
        self.status = status
        wasCutOff = false
        if let session, session.phase == .lost {
            isConnected = true
            connection = .idle
            showsConnect = false
            return run(session)
        }
        connection = .working("Reading the photo list…")
        do {
            try await loadPhotos()
        } catch {
            log("photo list: \(error)")
            transfersWhenConnected = false
            connection = .failed(title: "Couldn’t read the photos", message: "The camera is connected, but it didn’t send its photo list. Connect again.")
            showsConnect = true
            return
        }
        isConnected = true
        connection = .idle
        showsConnect = false
        loader.resume()
        if transfersWhenConnected {
            transfersWhenConnected = false
            await transferWaiting()
        }
    }

    private func lostWhileBrowsing() {
        guard isConnected, !isTransferring else { return }
        log("camera lost while browsing")
        isConnected = false
        wasCutOff = true
        probe()
    }

    /// The app came back to the front or left it.
    func becameActive(_ active: Bool) {
        guard active else {
            leftAt = .now
            catalog.save()
            // Polling in the background would only drain both batteries.
            if joining == nil { probing?.cancel(); probing = nil }
            return
        }
        // Also called at launch, which `launch` looks after.
        guard let leftAt else { return }
        self.leftAt = nil
        guard transferring == nil else { return }
        if isConnected { return Task { await refresh() }.void }
        switch connection {
        case .manual, .failed: probe()
        case .working: break
        case .idle:
            // A broken-off transfer waits for "Reconnect".
            if wasCutOff { return session == nil ? probe() : () }
            // A quick look at another app isn't opening this one.
            guard Date.now.timeIntervalSince(leftAt) > 300 else { return }
            Task { await launch() }
        }
    }

    func turnOffCamera() async {
        await switchOff()
        if session?.phase != .running { session = nil }
        showsTransfer = false
        tab = .photos
    }

    private func switchOff() async {
        log("turn off camera")
        await loader.pause()
        do { try await camera.powerOff() } catch { log("turn off: \(error)") }
        bluetooth.disconnect()
        isConnected = false
        wasCutOff = false
        connection = .idle
    }

    // MARK: Photos

    func refresh() async {
        guard isConnected, transferring == nil else { return }
        do {
            status = try await camera.status(timeout: 5)
            try await loadPhotos()
            if transferring == nil { loader.resume() }
        } catch {
            if (try? await camera.status(timeout: 5)) == nil { lostWhileBrowsing() }
        }
    }

    private func loadPhotos() async throws {
        let list = try await camera.photos()
        // After a card is formatted or swapped, names can start again. If the newest photo we know in
        // a folder is really another picture, nothing we know about that folder is right.
        for folder in Set(list.map(\.folder)) {
            let known = list.filter { $0.folder == folder && (ledger.contains($0) || catalog.info[$0.id] != nil) }
            guard let newest = known.first, let info = try? await camera.info(newest) else { continue }
            let before = catalog.info[newest.id]?.taken
            let isOtherCard = before != nil && info.taken != nil && before != info.taken
            if isOtherCard {
                log("another card: forgetting \(folder)")
                catalog.forget(folder: folder)
                library.forget(folder: folder)
                loader.forgetPictures()
            }
            catalog.keep(info, for: newest)
            guard ledger.check(newest, taken: info.taken) || isOtherCard else { continue }
            log("file names were reused in \(folder), checking \(known.count)")
            for photo in known.dropFirst() where ledger.contains(photo) {
                guard let info = try? await camera.info(photo) else { continue }
                catalog.keep(info, for: photo)
                ledger.check(photo, taken: info.taken)
            }
        }
        catalog.listed(list)
        photos = list.sorted(by: CameraPhoto.newestFirst)
        rebuild()
        fillLoader()
        log("\(newPhotos.count) new, \(transferredCount) already transferred")
    }

    private func fillLoader() { loader.fill(oldestFirst ? photos.reversed() : photos) }

    /// Works out what the grid shows.
    private func rebuild() {
        revision += 1
        let skipped = library.skipped, favourites = library.favourites
        let new = photos.filter { !ledger.contains($0) }
        newPhotos = new.filter { !skipped.contains($0.id) }
        transferredCount = photos.count - new.count
        var list = photos
        switch only {
        case .favourites: list = list.filter { favourites.contains($0.id) }
        case .skipped: list = list.filter { skipped.contains($0.id) }
        case nil: break
        }
        switch show {
        case .all: break
        case .new: list = list.filter { !ledger.contains($0) && (only == .skipped || !skipped.contains($0.id)) }
        case .transferred: list = list.filter { ledger.contains($0) }
        }
        if oldestFirst { list.reverse() }
        let made = PhotoSection.make(list, oldestFirst: oldestFirst) { CameraDate.dayID(catalog.info[$0.id]?.taken) }
        if made != sections {
            sections = made
            order = made.flatMap(\.photos)
        }
        let ids = Set(photos.map(\.id))
        if !selection.isSubset(of: ids) { selection.formIntersection(ids) }
    }

    func count(_ show: Show) -> Int {
        switch show {
        case .all: photos.count
        case .new: newPhotos.count
        case .transferred: transferredCount
        }
    }

    func mark(_ photo: CameraPhoto) -> Mark {
        _ = revision
        if let record = ledger.record(of: photo) {
            return .transferred(record.sizes.contains(.full) ? .full : record.sizes.first)
        }
        return library.skipped.contains(photo.id) ? .skipped : .new
    }
    func isTransferred(_ photo: CameraPhoto) -> Bool { if case .transferred = mark(photo) { true } else { false } }
    func isFavourite(_ photo: CameraPhoto) -> Bool { _ = revision; return library.favourites.contains(photo.id) }
    func isSkipped(_ photo: CameraPhoto) -> Bool { _ = revision; return library.skipped.contains(photo.id) }
    func info(_ photo: CameraPhoto) -> PhotoInfo? { _ = revision; return catalog.info[photo.id] }
    var favouriteCount: Int { _ = revision; return photos.count { library.favourites.contains($0.id) } }
    var skippedCount: Int { _ = revision; return photos.count { library.skipped.contains($0.id) } }

    func toggleFavourite(_ photo: CameraPhoto) {
        library.toggleFavourite(photo.id)
        rebuild()
        if let asset = ledger.record(of: photo)?.asset {
            let favourite = library.favourites.contains(photo.id)
            Task { await saver.setFavourite(asset, favourite) }
        }
    }

    /// Skipping goes on to the next photo.
    func toggleSkipped(_ photo: CameraPhoto) {
        let before = order
        library.toggleSkipped(photo.id)
        rebuild()
        guard library.skipped.contains(photo.id) || !order.contains(photo), viewing == photo,
              let index = before.firstIndex(of: photo) else { return }
        let next = index + 1 < before.count ? before[index + 1] : index > 0 ? before[index - 1] : nil
        viewing = next ?? (order.contains(photo) ? photo : nil)
    }

    private func focusLoader() {
        guard let viewing, let index = order.firstIndex(of: viewing) else { return loader.focus(viewing.map { [$0] } ?? []) }
        loader.focus([viewing] + [index + 1, index - 1].filter(order.indices.contains).map { order[$0] })
    }

    // MARK: Selecting

    func startSelecting(_ ids: Set<String> = []) {
        selection = ids
        isSelecting = true
    }

    func stopSelecting() {
        isSelecting = false
        selection = []
    }

    /// Back from the photo that was open. What was picked there stays picked.
    func closePhoto() {
        viewing = nil
        if !selection.isEmpty { isSelecting = true }
    }

    var allNewSelected: Bool { !newPhotos.isEmpty && newPhotos.allSatisfy { selection.contains($0.id) } }
    func toggleAllNew() { selection = allNewSelected ? [] : selection.union(newPhotos.map(\.id)) }

    func isSelected(_ section: PhotoSection) -> Bool { section.photos.allSatisfy { selection.contains($0.id) } }
    func toggle(_ section: PhotoSection) {
        let ids = section.photos.map(\.id)
        if isSelected(section) { selection.subtract(ids) } else { selection.formUnion(ids) }
    }

    /// Not transferred first, each part newest first.
    private var selectedPhotos: [CameraPhoto] {
        let picked = photos.filter { selection.contains($0.id) }
        return picked.filter { !ledger.contains($0) } + picked.filter(ledger.contains)
    }

    /// Real size of the selection, or nil while any of it is unknown. The camera only gives sizes
    /// for full files.
    var selectedBytes: Int? {
        _ = revision
        guard size == .full else { return nil }
        var total = 0
        for id in selection {
            guard let bytes = catalog.info[id]?.size else { return nil }
            total += bytes
        }
        return total
    }

    private func loadSizes() { loader.wantDetails(size == .full ? selectedPhotos : []) }

    // MARK: Transferring

    func transferSelection() async {
        await transfer(selectedPhotos.map { Library.Waiting(id: $0.id, size: size) })
    }

    /// Starts now, after the current batch, or waits until the camera is connected.
    func transfer(_ wanted: [Library.Waiting]) async {
        guard !wanted.isEmpty else { return }
        guard isConnected, session == nil || session?.phase == .done else {
            library.wait(for: wanted)
            if isTransferring { nextUp.formUnion(wanted.map(\.id)) }
            stopSelecting()
            viewing = nil
            tab = .transfers
            return rebuild()
        }
        await start(wanted)
    }

    func transferWaiting() async { await start(library.waiting) }

    /// "Connect and transfer" on the Transfers page.
    func connectAndTransfer() {
        if isConnected { return Task { await transferWaiting() }.void }
        connect()
        transfersWhenConnected = true
    }

    func retryFailed() {
        let failed = library.failed
        if isConnected { return Task { await transfer(failed) }.void }
        library.wait(for: failed)
        rebuild()
        connectAndTransfer()
    }

    func stopWaiting() {
        library.stopWaiting(for: Set(library.waiting.map(\.id)))
        rebuild()
    }

    private func start(_ wanted: [Library.Waiting]) async {
        let byID = Dictionary(photos.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let gone = Set(wanted.map(\.id)).subtracting(byID.keys)
        if !gone.isEmpty {
            log("\(gone.count) waiting photos are no longer on the camera")
            library.stopWaiting(for: gone)
            library.forgetFailed(gone)
            rebuild()
        }
        let list = wanted.compactMap { byID[$0.id] }
        guard !list.isEmpty else { return }
        if testSave == nil {
            do { try await saver.requestAccess() } catch {
                photosDenied = true
                return
            }
        }
        // A second tap can get here while the permission question is up.
        guard isConnected, transferring == nil else { return }
        let sizes = list.reduce(into: [String: Int]()) { $0[$1.id] = catalog.info[$1.id]?.size }
        let session = TransferSession(photos: list, wanted: Dictionary(wanted.map { ($0.id, $0.size) }, uniquingKeysWith: { $1 }),
                                      sizes: sizes, camera: camera, ledger: ledger) { [weak self] file, photo in
            guard let self else { throw CancellationError() }
            if let testSave = self.testSave { return try await testSave(file, photo) }
            return try await self.saver.save(file, name: photo.file, favourite: self.library.favourites.contains(photo.id))
        }
        session.onSaved = { [weak self] photo in
            self?.library.photoSaved(photo.id)
            self?.rebuild()
        }
        self.session = session
        showsTransfer = true
        viewing = nil
        stopSelecting()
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
            await self?.loader.pause()
            await session.run()
            UIApplication.shared.isIdleTimerDisabled = false
            endBackground()
            guard let self else { return }
            self.transferring = nil
            await self.ended(session)
        }
    }

    private func ended(_ session: TransferSession) async {
        writeHistory(session)
        rebuild()
        switch session.phase {
        case .done:
            let next = library.waiting.filter { nextUp.contains($0.id) }
            nextUp = []
            if !next.isEmpty {
                self.session = nil
                let wasShown = showsTransfer
                await start(next)
                showsTransfer = wasShown && self.session != nil
                return
            }
            if turnsOffWhenFinished { await switchOff() } else { loader.resume() }
            // Nobody is looking at the transfer screen, so there's no Done to show.
            if !showsTransfer { self.session = nil }
        case .stopped:
            let waiting = Set(library.waiting.map(\.id))
            let left = Set(session.remaining.map(\.id)).subtracting(waiting)
            nextUp = []
            finishSession()
            if !left.isEmpty, tab == .photos, viewing == nil { startSelecting(left) }
        case .lost:
            isConnected = false
            wasCutOff = true
        default: break
        }
    }

    private func writeHistory(_ session: TransferSession) {
        func items(_ ids: Set<String>) -> [Library.Waiting] {
            session.photos.filter { ids.contains($0.id) }.map { .init(id: $0.id, size: session.size(of: $0)) }
        }
        library.finished(batch: session.id, saved: items(session.saved), failed: items(session.skipped))
    }

    private func finishSession() {
        session = nil
        showsTransfer = false
        if isConnected { loader.resume() }
    }

    func stopTransfer() { transferring?.cancel() }

    /// From the Dropout screen: find the camera again, then carry on with the rest.
    func reconnect() {
        if isPaired { connect() } else { joinMyself() }
    }

    /// After Photos refused a picture, or the iPhone was full.
    func retrySaving(asXS: Bool = false) async {
        guard let session, transferring == nil else { return }
        if testSave == nil {
            do { try await saver.requestAccess() } catch {
                photosDenied = true
                return
            }
        }
        if asXS { session.sendRestAsXS() }
        run(session)
    }

    /// Puts what's left of a broken-off transfer on the waiting list.
    func keepRestForLater() {
        guard let session, transferring == nil else { return }
        if !isConnected { cancelConnecting() }
        library.wait(for: session.remaining.map { .init(id: $0.id, size: session.size(of: $0)) })
        nextUp = []
        finishSession()
        tab = .transfers
        rebuild()
    }

    /// From the Done screen.
    func backToPhotos() {
        guard transferring == nil else { return showsTransfer = false }
        finishSession()
        tab = .photos
    }

    // MARK: Transfers page

    var waiting: [Library.Waiting] { _ = revision; return library.waiting }
    var failed: [Library.Waiting] { _ = revision; return library.failed }
    var history: [Library.Batch] { _ = revision; return library.history }
    /// Photos saved by version 1, which kept no history.
    var savedBefore: Int {
        _ = revision
        return ledger.countWithoutSize
    }

    // MARK: Sharing

    /// A transferred photo comes from Photos. Otherwise the camera sends an XS copy first.
    func share(_ list: [CameraPhoto]) async {
        guard !isPreparingShare, !list.isEmpty else { return }
        isPreparingShare = true
        defer { isPreparingShare = false }
        let folder = URL.temporaryDirectory.appending(path: "share")
        try? FileManager.default.removeItem(at: folder)
        var files: [URL] = []
        for photo in list {
            if let record = ledger.record(of: photo),
               let file = await saver.export(record.asset, name: photo.file, to: folder.appending(path: photo.folder)) {
                files.append(file)
                continue
            }
            guard transferring == nil else {
                notice = "You can share this photo when the transfer is finished."
                return
            }
            guard isConnected else {
                notice = "Connect the camera to share this photo."
                return
            }
            let file = folder.appending(path: photo.folder).appending(path: photo.file)
            do {
                _ = try await camera.download(photo, size: .xs, to: file, progress: nil)
                files.append(file)
            } catch {
                log("share \(photo.id): \(error)")
            }
        }
        if files.isEmpty { notice = "Couldn’t get this photo. Try again." } else { shareFiles = ShareFiles(files: files) }
    }
}

private extension Task {
    /// For starting something at the end of a function: `return Task { … }.void`.
    var void: Void { () }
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
