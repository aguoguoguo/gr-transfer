import Observation
import UIKit

/// Fetches grid pictures one at a time, most useful first: a tiny picture and the details for
/// everything on screen, then a sharper picture, then file sizes for selected photos.
@MainActor
@Observable
final class PhotoLoader {
    /// Goes up whenever a picture or detail arrives.
    private(set) var version = 0
    @ObservationIgnored private(set) var info: [String: PhotoInfo] = [:]
    /// Called when a photo's details arrive, to spot reused file names.
    @ObservationIgnored var onInfo: ((CameraPhoto, PhotoInfo) -> Void)?
    /// Called when the camera stops answering.
    @ObservationIgnored var onLost: (() -> Void)?

    @ObservationIgnored private let camera: CameraAPI
    @ObservationIgnored private let small = NSCache<NSString, UIImage>()
    @ObservationIgnored private let sharp = NSCache<NSString, UIImage>()
    @ObservationIgnored private var visible: [CameraPhoto] = []
    @ObservationIgnored private var wantInfo: [CameraPhoto] = []
    @ObservationIgnored private var tries: [String: Int] = [:]
    @ObservationIgnored private var worker: Task<Void, Never>?
    @ObservationIgnored private var paused = false

    private enum Job { case small(CameraPhoto), info(CameraPhoto), sharp(CameraPhoto) }

    init(camera: CameraAPI) {
        self.camera = camera
        small.countLimit = 3000
        sharp.countLimit = 150
    }

    func image(_ id: String) -> UIImage? {
        sharp.object(forKey: id as NSString) ?? small.object(forKey: id as NSString)
    }

    func show(_ photos: [CameraPhoto]) {
        visible = photos
        start()
    }

    /// Asks for details of these photos when nothing on screen needs loading.
    func wantDetails(_ photos: [CameraPhoto]) {
        wantInfo = photos.filter { info[$0.id] == nil }
        start()
    }

    /// Leaves the camera to a transfer. Waits for the request in progress to end.
    func pause() async {
        paused = true
        let running = worker
        running?.cancel()
        await running?.value
    }

    func resume() {
        paused = false
        tries = [:]
        start()
    }

    /// The hold-to-view picture. Shows what's in memory first if there's a sharp one.
    func large(_ photo: CameraPhoto) async -> UIImage? {
        if let image = sharp.object(forKey: photo.id as NSString) { return image }
        if info[photo.id] == nil, let details = try? await camera.info(photo) { keep(details, for: photo) }
        guard !Task.isCancelled else { return nil }
        do {
            return try await fetch(photo, size: .view, into: sharp)
        } catch {
            log("view \(photo.id): \(error)")
            return nil
        }
    }

    private func start() {
        guard worker == nil, !paused, nextJob() != nil else { return }
        worker = Task { [weak self] in
            while let self, !Task.isCancelled, !self.paused, let job = self.nextJob() { await self.run(job) }
            guard let self else { return }
            self.worker = nil
            // Something may have been asked for while the last request was ending.
            if !Task.isCancelled { self.start() }
        }
    }

    private func nextJob() -> Job? {
        func open(_ kind: String, _ photo: CameraPhoto) -> Bool { tries[kind + photo.id, default: 0] < 2 }
        // Details come first: they say which way up the picture goes.
        for photo in visible {
            if info[photo.id] == nil, open("i", photo) { return .info(photo) }
            if image(photo.id) == nil, open("t", photo) { return .small(photo) }
        }
        if let photo = visible.first(where: { sharp.object(forKey: $0.id as NSString) == nil && open("v", $0) }) {
            return .sharp(photo)
        }
        wantInfo.removeAll { info[$0.id] != nil || !open("i", $0) }
        return wantInfo.first.map(Job.info)
    }

    private func run(_ job: Job) async {
        do {
            switch job {
            case .info(let photo):
                tries["i" + photo.id, default: 0] += 1
                keep(try await camera.info(photo), for: photo)
            case .small(let photo):
                tries["t" + photo.id, default: 0] += 1
                _ = try await fetch(photo, size: .thumb, into: small)
            case .sharp(let photo):
                tries["v" + photo.id, default: 0] += 1
                _ = try await fetch(photo, size: .view, into: sharp)
            }
        } catch {
            guard !Task.isCancelled else { return }
            log("grid: \(error)")
            // One bad picture is no reason to leave the grid. A silent camera is.
            for _ in 1...2 {
                if (try? await camera.status(timeout: 4)) != nil { return }
                if Task.isCancelled { return }
            }
            paused = true
            onLost?()
        }
    }

    private func keep(_ details: PhotoInfo, for photo: CameraPhoto) {
        info[photo.id] = details
        version += 1
        onInfo?(photo, details)
    }

    private func fetch(_ photo: CameraPhoto, size: ImageSize, into cache: NSCache<NSString, UIImage>) async throws -> UIImage {
        let data = try await camera.image(photo, size: size)
        let orientation = info[photo.id]?.orientation
        guard let image = await Task.detached(operation: { Self.decode(data, orientation: orientation) }).value else {
            throw CameraError.notAnImage
        }
        cache.setObject(image, forKey: photo.id as NSString)
        version += 1
        return image
    }

    /// Turns the picture the right way up and cuts off the black bars the camera puts above and
    /// below its 4:3 thumbnails.
    nonisolated static func decode(_ data: Data, orientation: Int?) -> UIImage? {
        guard let raw = UIImage(data: data), var picture = raw.cgImage else { return nil }
        let width = picture.width, height = picture.height
        if width == 160, height == 120, let cut = picture.cropping(to: CGRect(x: 0, y: 8, width: 160, height: 104)) {
            picture = cut
        }
        var turn = raw.imageOrientation
        if turn == .up, let orientation, let exif = CGImagePropertyOrientation(rawValue: UInt32(orientation)) {
            turn = UIImage.Orientation(exif)
        }
        return UIImage(cgImage: picture, scale: 1, orientation: turn).preparingForDisplay()
    }
}

extension UIImage.Orientation {
    init(_ exif: CGImagePropertyOrientation) {
        switch exif {
        case .up: self = .up
        case .upMirrored: self = .upMirrored
        case .down: self = .down
        case .downMirrored: self = .downMirrored
        case .left: self = .left
        case .leftMirrored: self = .leftMirrored
        case .right: self = .right
        case .rightMirrored: self = .rightMirrored
        }
    }
}
