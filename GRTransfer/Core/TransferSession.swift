import Foundation
import Observation

/// Copies one batch of photos, one at a time: camera -> temporary file -> Photos -> ledger.
/// A photo counts as saved only once Photos has it, so whatever happens, the rest can be retried
/// without making duplicates.
@MainActor
@Observable
final class TransferSession {
    enum Phase: Equatable {
        case ready, running, done, stopped
        /// The camera stopped answering. `run()` again carries on with the rest.
        case lost
        /// Photos refused a picture. `run()` again retries.
        case cannotSave(String)
        /// No space left on the iPhone. `run()` again retries.
        case iPhoneFull
    }

    let id = UUID()
    let photos: [CameraPhoto]
    private(set) var phase: Phase = .ready
    private(set) var saved: Set<String> = []
    /// Photos the camera is still there for, but couldn't deliver after two tries.
    private(set) var skipped: Set<String> = []
    /// Bytes per photo from the camera, for the "MB left" line. Only known for full size.
    private(set) var sizes: [String: Int]
    /// The photo on its way, and how much of it has arrived, 0...1.
    private(set) var current: CameraPhoto?
    private(set) var fraction = 0.0
    /// Called after each photo that's safely in Photos.
    var onSaved: ((CameraPhoto) -> Void)?

    private var wanted: [String: TransferSize]
    private let camera: CameraAPI
    private let ledger: TransferLedger
    private let folder: URL
    /// Hands the file to Photos and returns how Photos finds it again.
    private let save: (URL, CameraPhoto) async throws -> String?
    /// How long to wait between checks that the camera is really gone.
    private let checkPause: Duration

    /// `wanted` is the size for each photo. Photos that aren't in it get `size`.
    init(photos: [CameraPhoto], size: TransferSize = .xs, wanted: [String: TransferSize] = [:], sizes: [String: Int] = [:],
         camera: CameraAPI, ledger: TransferLedger,
         folder: URL = URL.temporaryDirectory.appending(path: "transfer"),
         checkPause: Duration = .seconds(2),
         save: @escaping (URL, CameraPhoto) async throws -> String?) {
        self.photos = photos
        self.wanted = photos.reduce(into: [:]) { $0[$1.id] = wanted[$1.id] ?? size }
        self.sizes = sizes
        self.camera = camera
        self.ledger = ledger
        self.folder = folder
        self.checkPause = checkPause
        self.save = save
    }

    var remaining: [CameraPhoto] { photos.filter { !saved.contains($0.id) && !skipped.contains($0.id) } }
    /// Photos finished with, one way or the other.
    var finished: Int { saved.count + skipped.count }
    /// 0...1 for the whole batch.
    var progress: Double { (Double(finished) + (phase == .running ? fraction : 0)) / Double(max(photos.count, 1)) }

    func size(of photo: CameraPhoto) -> TransferSize { wanted[photo.id] ?? .xs }
    /// The one size of the whole batch, or nil when it's mixed.
    var size: TransferSize? {
        let all = Set(wanted.values)
        return all.count == 1 ? all.first : nil
    }

    /// Real bytes still to copy, or nil when any size is unknown. The camera never says how big an
    /// XS copy will be, so there's no guess for those.
    var bytesLeft: Int? {
        var total = 0
        for photo in remaining {
            guard size(of: photo) == .full, let bytes = sizes[photo.id] else { return nil }
            total += photo == current ? Int(Double(bytes) * (1 - fraction)) : bytes
        }
        return total
    }

    /// When the iPhone is full, the rest can go over small.
    func sendRestAsXS() { for photo in remaining { wanted[photo.id] = .xs } }

    /// Runs until everything is copied, the camera is lost, or the task is cancelled.
    func run() async {
        guard phase != .running else { return }
        phase = .running
        // Leftovers from a crash or an interrupted copy.
        try? FileManager.default.removeItem(at: folder)
        log("transfer: \(remaining.count) of \(photos.count) photos, \(size?.rawValue ?? "XS and Full")")
        for photo in remaining {
            if Task.isCancelled { return finish(.stopped) }
            current = photo
            fraction = 0
            if let end = await copy(photo) { return finish(end) }
        }
        finish(.done)
    }

    private func finish(_ end: Phase) {
        phase = end
        current = nil
        fraction = 0
        log("transfer ended: \(end), \(saved.count) saved, \(skipped.count) skipped")
    }

    /// Returns nil to go on to the next photo.
    private func copy(_ photo: CameraPhoto) async -> Phase? {
        let size = size(of: photo)
        for attempt in 1...2 {
            let temporary = folder.appending(path: photo.file)
            do {
                let info = try await camera.info(photo)
                if let bytes = info.size { sizes[photo.id] = bytes }
                _ = try await camera.download(photo, size: size.imageSize, to: temporary) { [weak self] part in
                    Task { @MainActor in self?.arrived(part, of: photo) }
                }
                if Task.isCancelled {
                    try? FileManager.default.removeItem(at: temporary)
                    return .stopped
                }
                let asset: String?
                do {
                    asset = try await save(temporary, photo)
                } catch {
                    try? FileManager.default.removeItem(at: temporary)
                    log("couldn't save \(photo.id): \(error)")
                    return Self.isFull(error) ? .iPhoneFull : .cannotSave(error.localizedDescription)
                }
                do { try ledger.record(photo, taken: info.taken, size: size, asset: asset) } catch { log("ledger: \(error)") }
                saved.insert(photo.id)
                fraction = 0
                onSaved?(photo)
                return nil
            } catch {
                if Task.isCancelled { return .stopped }
                log("\(photo.id) try \(attempt) failed: \(error)")
                if Self.isFull(error) { return .iPhoneFull }
                guard await cameraAnswers() else { return Task.isCancelled ? .stopped : .lost }
            }
        }
        skipped.insert(photo.id)
        return nil
    }

    /// Whole percents are enough for the screen. Reports can arrive after the next photo has started.
    private func arrived(_ part: Double, of photo: CameraPhoto) {
        guard phase == .running, current == photo, !saved.contains(photo.id), part >= fraction + 0.01 else { return }
        fraction = min(part, 1)
    }

    /// Photos, the file system and the downloader each say it their own way.
    static func isFull(_ error: Error) -> Bool {
        let error = error as NSError
        switch (error.domain, error.code) {
        case ("PHPhotosErrorDomain", 3305), (NSCocoaErrorDomain, NSFileWriteOutOfSpaceError), (NSPOSIXErrorDomain, Int(ENOSPC)),
             (NSURLErrorDomain, NSURLErrorCannotWriteToFile): return true
        default: return (error.userInfo[NSUnderlyingErrorKey] as? Error).map(isFull) ?? false
        }
    }

    private func cameraAnswers() async -> Bool {
        for _ in 1...3 {
            if (try? await camera.status(timeout: 4)) != nil { return true }
            if Task.isCancelled { return false }
            try? await Task.sleep(for: checkPause)
        }
        return false
    }
}
