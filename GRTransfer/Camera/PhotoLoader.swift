import Observation
import UIKit

/// Fetches pictures and details, one request at a time, most useful first: the photo that's open,
/// what's on screen, then dates and small pictures of everything else. What arrives is kept in the
/// catalogue, so nothing is asked for twice.
///
/// During a transfer it asks the camera for nothing at all (`pause`), so browsing can't slow a
/// transfer down. It then shows what's already on the iPhone.
@MainActor
@Observable
final class PhotoLoader {
    /// Goes up whenever a picture arrives.
    private(set) var version = 0

    /// Called when a photo's details arrive, to spot reused file names.
    @ObservationIgnored var onInfo: ((CameraPhoto, PhotoInfo) -> Void)?
    /// Called after details arrived, at most about once a second: the grid regroups by day each time.
    @ObservationIgnored var onDetails: (() -> Void)?
    /// Called when the camera stops answering.
    @ObservationIgnored var onLost: (() -> Void)?
    /// The copy in Photos, for photos that are already transferred.
    @ObservationIgnored var savedCopy: ((CameraPhoto) async -> UIImage?)?

    @ObservationIgnored private let camera: CameraAPI
    @ObservationIgnored private let catalog: Catalog
    @ObservationIgnored private let small = NSCache<NSString, UIImage>()
    @ObservationIgnored private let sharp = NSCache<NSString, UIImage>()
    /// 1920 px, for zooming.
    @ObservationIgnored private let zoom = NSCache<NSString, UIImage>()
    @ObservationIgnored private var visible: [CameraPhoto] = []
    @ObservationIgnored private var wanted: [CameraPhoto] = []
    @ObservationIgnored private var everything: [CameraPhoto] = []
    /// How far through `everything` the details and small pictures are.
    @ObservationIgnored private var detailsAt = 0
    @ObservationIgnored private var picturesAt = 0
    @ObservationIgnored private var open: [CameraPhoto] = []
    @ObservationIgnored private var mayZoom = false
    @ObservationIgnored private var settling: Task<Void, Never>?
    @ObservationIgnored private var tries: [String: Int] = [:]
    @ObservationIgnored private var reading: Set<String> = []
    @ObservationIgnored private var worker: Task<Void, Never>?
    @ObservationIgnored private var telling: Task<Void, Never>?
    /// Starts paused: there's no camera until `resume`.
    @ObservationIgnored private var paused = true

    private enum Job { case info(CameraPhoto), thumb(CameraPhoto), view(CameraPhoto), zoom(CameraPhoto) }

    init(camera: CameraAPI, catalog: Catalog) {
        self.camera = camera
        self.catalog = catalog
        small.countLimit = 1500
        sharp.countLimit = 150
        zoom.countLimit = 6
    }

    var info: [String: PhotoInfo] { catalog.info }

    // MARK: What the screens show

    /// The best grid picture in memory. One that's only on disk arrives a moment later.
    func image(_ id: String) -> UIImage? {
        if let image = sharp.object(forKey: id as NSString) ?? small.object(forKey: id as NSString) { return image }
        if catalog.picture(.thumb, id) != nil { read(.thumb, id) }
        return nil
    }

    /// The best picture for the whole screen.
    func large(_ id: String) -> UIImage? {
        if let image = zoom.object(forKey: id as NSString) ?? sharp.object(forKey: id as NSString) { return image }
        if catalog.picture(.view, id) != nil { read(.view, id) }
        return image(id)
    }

    /// Nothing to show, and no more tries.
    func gaveUp(_ id: String) -> Bool { !isOpen("v", id) && large(id) == nil }

    func show(_ photos: [CameraPhoto]) {
        visible = photos
        for photo in photos where sharp.object(forKey: photo.id as NSString) == nil && catalog.picture(.view, photo.id) != nil {
            read(.view, photo.id)
        }
        start()
    }

    /// The photo that's open full screen comes first, then its neighbours. Empty when it's closed.
    func focus(_ photos: [CameraPhoto]) {
        guard photos != open else { return }
        open = photos
        mayZoom = false
        settling?.cancel()
        guard let photo = photos.first else { return }
        settling = Task { [weak self] in
            // Swiping past quickly shouldn't fetch a megabyte for every photo.
            try? await Task.sleep(for: .milliseconds(500))
            guard !Task.isCancelled, let self else { return }
            if self.zoom.object(forKey: photo.id as NSString) == nil, let image = await self.savedCopy?(photo) {
                self.zoom.setObject(image, forKey: photo.id as NSString)
                self.version += 1
            }
            guard !Task.isCancelled else { return }
            self.mayZoom = true
            self.start()
        }
        start()
    }

    /// Asks for details of these photos before the rest.
    func wantDetails(_ photos: [CameraPhoto]) {
        wanted = photos.filter { info[$0.id] == nil }
        start()
    }

    /// Everything on the camera, in the order to work through when nothing on screen needs loading.
    func fill(_ photos: [CameraPhoto]) {
        everything = photos
        detailsAt = 0
        picturesAt = 0
        start()
    }

    /// Pictures in memory may belong to other photos now.
    func forgetPictures() {
        small.removeAllObjects()
        sharp.removeAllObjects()
        zoom.removeAllObjects()
        tries = [:]
        version += 1
    }

    // MARK: Working with the camera

    /// Leaves the camera to a transfer. The request in progress may finish, because nobody knows how
    /// the camera takes being cut off. If that takes long, it's cut off after all.
    func pause() async {
        paused = true
        guard let running = worker else { return }
        let patience = Task {
            try? await Task.sleep(for: .seconds(3))
            if !Task.isCancelled { running.cancel() }
        }
        await running.value
        patience.cancel()
    }

    func resume() {
        paused = false
        tries = [:]
        detailsAt = 0
        picturesAt = 0
        start()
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

    private func isOpen(_ kind: String, _ id: String) -> Bool { tries[kind + id, default: 0] < 2 }

    private func nextJob() -> Job? {
        func needsInfo(_ photo: CameraPhoto) -> Bool { info[photo.id] == nil && isOpen("i", photo.id) }
        func needsView(_ photo: CameraPhoto) -> Bool {
            sharp.object(forKey: photo.id as NSString) == nil && catalog.picture(.view, photo.id) == nil && isOpen("v", photo.id)
        }
        func needsThumb(_ photo: CameraPhoto) -> Bool { catalog.picture(.thumb, photo.id) == nil && isOpen("t", photo.id) }

        // Details come first: they say which way up the picture goes.
        for (index, photo) in open.enumerated() {
            if needsInfo(photo) { return .info(photo) }
            if needsView(photo) { return .view(photo) }
            if index == 0, mayZoom, zoom.object(forKey: photo.id as NSString) == nil, isOpen("z", photo.id) { return .zoom(photo) }
        }
        for photo in visible {
            if needsInfo(photo) { return .info(photo) }
            if needsThumb(photo) { return .thumb(photo) }
        }
        if let photo = visible.first(where: needsView) { return .view(photo) }
        wanted.removeAll { !needsInfo($0) }
        if let photo = wanted.first { return .info(photo) }
        while detailsAt < everything.count {
            if needsInfo(everything[detailsAt]) { return .info(everything[detailsAt]) }
            detailsAt += 1
        }
        while picturesAt < everything.count {
            if needsThumb(everything[picturesAt]) { return .thumb(everything[picturesAt]) }
            picturesAt += 1
        }
        return nil
    }

    private func run(_ job: Job) async {
        do {
            switch job {
            case .info(let photo):
                tries["i" + photo.id, default: 0] += 1
                let details = try await camera.info(photo)
                keep(details, for: photo)
            case .thumb(let photo):
                tries["t" + photo.id, default: 0] += 1
                let data = try await camera.image(photo, size: .thumb)
                catalog.store(data, .thumb, photo.id)
                // Off screen, being on disk is enough.
                if visible.contains(photo) || open.contains(photo) { try await decode(data, photo.id, into: small) }
            case .view(let photo):
                tries["v" + photo.id, default: 0] += 1
                let data = try await camera.image(photo, size: .view)
                try await decode(data, photo.id, into: sharp)
                catalog.store(data, .view, photo.id)
            case .zoom(let photo):
                tries["z" + photo.id, default: 0] += 1
                try await decode(try await camera.image(photo, size: .xs), photo.id, into: zoom)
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
        catalog.keep(details, for: photo)
        // A picture from before the details may be lying on its side.
        if (details.orientation ?? 1) != 1 {
            small.removeObject(forKey: photo.id as NSString)
            sharp.removeObject(forKey: photo.id as NSString)
        }
        onInfo?(photo, details)
        guard telling == nil else { return }
        // The first few at once, a big card in steps.
        let pause: Duration = everything.count > 200 ? .seconds(1) : .milliseconds(100)
        telling = Task { [weak self] in
            try? await Task.sleep(for: pause)
            self?.telling = nil
            self?.onDetails?()
        }
    }

    // MARK: Decoding

    private func read(_ kind: Catalog.Picture, _ id: String) {
        guard let url = catalog.picture(kind, id), reading.insert(kind.rawValue + id).inserted else { return }
        Task {
            let data = await Task.detached { try? Data(contentsOf: url) }.value
            if let data { try? await decode(data, id, into: kind == .thumb ? small : sharp) }
            // A file that can't be read stays in `reading`, or every redraw would try it again.
            if (kind == .thumb ? small : sharp).object(forKey: id as NSString) != nil { reading.remove(kind.rawValue + id) }
        }
    }

    private func decode(_ data: Data, _ id: String, into cache: NSCache<NSString, UIImage>) async throws {
        let orientation = info[id]?.orientation
        guard let image = await Task.detached(operation: { Self.decode(data, orientation: orientation) }).value else {
            throw CameraError.notAnImage
        }
        cache.setObject(image, forKey: id as NSString)
        version += 1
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
