import Photos

/// Puts finished files into Photos, in an album called "GR".
@MainActor
final class PhotoSaver {
    enum SaveError: LocalizedError {
        case notAllowed
        var errorDescription: String? {
            "GR Transfer needs access to Photos. Turn it on in Settings, Apps, GR Transfer."
        }
    }

    nonisolated static let albumName = "GR"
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

    func save(_ file: URL, name: String) async throws {
        let album = usesAlbum ? try await findOrCreateAlbum() : nil
        try await PHPhotoLibrary.shared().performChanges { @Sendable in // runs on Photos' own queue
            let request = PHAssetCreationRequest.forAsset()
            let options = PHAssetResourceCreationOptions()
            options.originalFilename = name
            // Moving avoids a second copy of every file on disk.
            options.shouldMoveFile = true
            request.addResource(with: .photo, fileURL: file, options: options)
            if let album, let asset = request.placeholderForCreatedAsset {
                PHAssetCollectionChangeRequest(for: album)?.addAssets([asset] as NSArray)
            }
        }
    }

    private func findOrCreateAlbum() async throws -> PHAssetCollection? {
        // Look it up again each time it might be stale: Austin can delete the album at any moment.
        if let id = album?.localIdentifier,
           let found = PHAssetCollection.fetchAssetCollections(withLocalIdentifiers: [id], options: nil).firstObject {
            return found
        }
        album = Self.existingAlbum()
        if album == nil {
            try await PHPhotoLibrary.shared().performChanges { @Sendable in
                PHAssetCollectionChangeRequest.creationRequestForAssetCollection(withTitle: PhotoSaver.albumName)
            }
            album = Self.existingAlbum()
        }
        return album
    }

    static func existingAlbum() -> PHAssetCollection? {
        let options = PHFetchOptions()
        options.predicate = NSPredicate(format: "title = %@", albumName)
        return PHAssetCollection.fetchAssetCollections(with: .album, subtype: .albumRegular, options: options).firstObject
    }
}
