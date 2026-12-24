import Photos
import UIKit

/// Puts finished files into Photos, in the album from Settings ("GR" unless Austin changes it).
@MainActor
final class PhotoSaver {
    enum SaveError: LocalizedError {
        case notAllowed
        var errorDescription: String? {
            "GR Transfer needs access to Photos. Turn it on in Settings, Apps, GR Transfer."
        }
    }

    nonisolated static let defaultAlbum = "GR"
    var albumName = PhotoSaver.defaultAlbum { didSet { if albumName != oldValue { album = nil } } }
    private var album: PHAssetCollection?
    /// False when iOS only lets us add photos, not manage albums ("Limited Access").
    private(set) var usesAlbum = true

    /// Asks once. Full access is needed to find and fill the album.
    func requestAccess() async throws {
        let status = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
        log("Photos access: \(status.rawValue)")
        switch status {
        case .authorized: usesAlbum = true
        case .limited: usesAlbum = false
        default: throw SaveError.notAllowed
        }
    }

    /// Never asks. Looking through photos shouldn't bring up a question.
    private var mayRead: Bool {
        [.authorized, .limited].contains(PHPhotoLibrary.authorizationStatus(for: .readWrite))
    }

    /// Returns how Photos finds the picture again.
    @discardableResult
    func save(_ file: URL, name: String, favourite: Bool = false) async throws -> String? {
        let album = usesAlbum ? try await findOrCreateAlbum() : nil
        let made = Made()
        try await PHPhotoLibrary.shared().performChanges { @Sendable in // runs on Photos' own queue
            let request = PHAssetCreationRequest.forAsset()
            let options = PHAssetResourceCreationOptions()
            options.originalFilename = name
            // Moving avoids a second copy of every file on disk.
            options.shouldMoveFile = true
            request.addResource(with: .photo, fileURL: file, options: options)
            request.isFavorite = favourite
            made.id = request.placeholderForCreatedAsset?.localIdentifier
            if let album, let asset = request.placeholderForCreatedAsset {
                PHAssetCollectionChangeRequest(for: album)?.addAssets([asset] as NSArray)
            }
        }
        return made.id
    }

    /// Written on Photos' queue, read after it's done.
    private final class Made: @unchecked Sendable { var id: String? }

    private func findOrCreateAlbum() async throws -> PHAssetCollection? {
        // Look it up again each time it might be stale: Austin can delete the album at any moment.
        if let id = album?.localIdentifier,
           let found = PHAssetCollection.fetchAssetCollections(withLocalIdentifiers: [id], options: nil).firstObject {
            return found
        }
        let name = albumName
        album = Self.existingAlbum(name)
        if album == nil {
            try await PHPhotoLibrary.shared().performChanges { @Sendable in
                PHAssetCollectionChangeRequest.creationRequestForAssetCollection(withTitle: name)
            }
            album = Self.existingAlbum(name)
        }
        return album
    }

    static func existingAlbum(_ name: String = PhotoSaver.defaultAlbum) -> PHAssetCollection? {
        let options = PHFetchOptions()
        options.predicate = NSPredicate(format: "title = %@", name)
        return PHAssetCollection.fetchAssetCollections(with: .album, subtype: .albumRegular, options: options).firstObject
    }

    // MARK: Photos that are already there

    private func find(_ id: String?) -> PHAsset? {
        guard let id, mayRead else { return nil }
        return PHAsset.fetchAssets(withLocalIdentifiers: [id], options: nil).firstObject
    }

    /// Version 1 didn't write down which picture in Photos is which, so look for the file name.
    private func find(name: String) -> PHAsset? {
        guard mayRead, let album = Self.existingAlbum(albumName) else { return nil }
        let options = PHFetchOptions()
        options.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: false)]
        let assets = PHAsset.fetchAssets(in: album, options: options)
        var found: PHAsset?
        assets.enumerateObjects { asset, _, stop in
            if PHAssetResource.assetResources(for: asset).contains(where: { $0.originalFilename == name }) {
                found = asset
                stop.pointee = true
            }
        }
        return found
    }

    func image(_ id: String?) async -> UIImage? {
        guard let asset = find(id) else { return nil }
        let options = PHImageRequestOptions()
        options.deliveryMode = .highQualityFormat // answers exactly once
        options.isNetworkAccessAllowed = false
        return await withCheckedContinuation { continuation in
            PHImageManager.default().requestImage(for: asset, targetSize: CGSize(width: 1920, height: 1920),
                                                  contentMode: .aspectFit, options: options) { image, _ in
                continuation.resume(returning: image)
            }
        }
    }

    /// Copies the original file out of Photos, to share it.
    func export(_ id: String?, name: String, to folder: URL) async -> URL? {
        guard let asset = find(id) ?? find(name: name),
              let resource = PHAssetResource.assetResources(for: asset).first(where: { $0.type == .photo }) else { return nil }
        let file = folder.appending(path: name)
        let options = PHAssetResourceRequestOptions()
        options.isNetworkAccessAllowed = true
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try? FileManager.default.removeItem(at: file)
            try await PHAssetResourceManager.default().writeData(for: resource, toFile: file, options: options)
            return file
        } catch {
            log("share \(name): \(error)")
            return nil
        }
    }

    func setFavourite(_ id: String?, _ favourite: Bool) async {
        guard let asset = find(id), asset.isFavorite != favourite else { return }
        do {
            try await PHPhotoLibrary.shared().performChanges { @Sendable in
                PHAssetChangeRequest(for: asset).isFavorite = favourite
            }
        } catch { log("favourite: \(error)") }
    }
}
