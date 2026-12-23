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
        /// Photos refused a picture (no permission, no space). `run()` again retries.
        case cannotSave(String)
    }

    let photos: [CameraPhoto]
    let size: TransferSize
    private(set) var phase: Phase = .ready
    private(set) var saved: Set<String> = []
    /// Photos the camera is still there for, but couldn't deliver after two tries.
    private(set) var skipped: Set<String> = []
    /// Bytes per photo from the camera, for the "MB left" line. Only known for full size.
    private(set) var sizes: [String: Int]

    private let camera: CameraAPI
    private let ledger: TransferLedger
    private let folder: URL
    private let save: (URL, CameraPhoto) async throws -> Void
    /// How long to wait between checks that the camera is really gone.
    private let checkPause: Duration

    init(photos: [CameraPhoto], size: TransferSize, sizes: [String: Int] = [:],
         camera: CameraAPI, ledger: TransferLedger,
         folder: URL = URL.temporaryDirectory.appending(path: "transfer"),
         checkPause: Duration = .seconds(2),
         save: @escaping (URL, CameraPhoto) async throws -> Void) {
        self.photos = photos
        self.size = size
        self.sizes = sizes
        self.camera = camera
        self.ledger = ledger
        self.folder = folder
        self.checkPause = checkPause
        self.save = save
    }

    var remaining: [CameraPhoto] { photos.filter { !saved.contains($0.id) && !skipped.contains($0.id) } }

    /// Real bytes still to copy, or nil when any size is unknown. The camera never says how big an
    /// XS copy will be, so there's no guess for those.
    var bytesLeft: Int? {
        guard size == .full else { return nil }
        var total = 0
        for photo in remaining {
            guard let bytes = sizes[photo.id] else { return nil }
            total += bytes
        }
        return total
    }

    /// Runs until everything is copied, the camera is lost, or the task is cancelled.
    func run() async {
        guard phase != .running else { return }
        phase = .running
        // Leftovers from a crash or an interrupted copy.
        try? FileManager.default.removeItem(at: folder)
        log("transfer: \(remaining.count) of \(photos.count) photos, \(size.rawValue)")
        for photo in remaining {
            if Task.isCancelled { return finish(.stopped) }
            if let end = await copy(photo) { return finish(end) }
        }
        finish(.done)
    }

    private func finish(_ end: Phase) {
        phase = end
        log("transfer ended: \(end), \(saved.count) saved, \(skipped.count) skipped")
    }

    /// Returns nil to go on to the next photo.
    private func copy(_ photo: CameraPhoto) async -> Phase? {
        for attempt in 1...2 {
            let temporary = folder.appending(path: photo.file)
            do {
                let info = try await camera.info(photo)
                if let bytes = info.size { sizes[photo.id] = bytes }
                _ = try await camera.download(photo, size: size.imageSize, to: temporary)
                if Task.isCancelled {
                    try? FileManager.default.removeItem(at: temporary)
                    return .stopped
                }
                do {
                    try await save(temporary, photo)
                } catch {
                    try? FileManager.default.removeItem(at: temporary)
                    log("couldn't save \(photo.id): \(error)")
                    return .cannotSave(error.localizedDescription)
                }
                saved.insert(photo.id)
                do { try ledger.record(photo, taken: info.taken) } catch { log("ledger: \(error)") }
                return nil
            } catch {
                if Task.isCancelled { return .stopped }
                log("\(photo.id) try \(attempt) failed: \(error)")
                guard await cameraAnswers() else { return Task.isCancelled ? .stopped : .lost }
            }
        }
        skipped.insert(photo.id)
        return nil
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
