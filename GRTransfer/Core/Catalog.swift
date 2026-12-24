import Foundation

/// Everything the camera has told us about its photos: the list, their details and small pictures.
/// It stays on the iPhone, so photos can be looked through while the camera is off.
@MainActor
final class Catalog {
    /// `thumb` is kept for every photo, `view` (720 px) only for the ones looked at last.
    enum Picture: String, CaseIterable { case thumb, view }

    private struct Saved: Codable, Sendable {
        var photos: [String] = []
        var info: [String: PhotoInfo] = [:]
        var seen: Date?
    }

    private(set) var photos: [CameraPhoto]
    private(set) var info: [String: PhotoInfo]
    /// When the camera last sent its list.
    private(set) var seen: Date?

    private let folder: URL
    private let viewLimit: Int
    /// Names of the pictures on disk, oldest first.
    private var names: [Picture: [String]] = [:]
    private var have: [Picture: Set<String>] = [:]
    private var saving: Task<Void, Never>?
    private static let disk = DispatchQueue(label: "catalog")

    init(folder: URL, viewLimit: Int = 400) {
        self.folder = folder
        self.viewLimit = viewLimit
        let saved = (try? Data(contentsOf: folder.appending(path: "catalog.json")))
            .flatMap { try? JSONDecoder().decode(Saved.self, from: $0) } ?? Saved()
        photos = saved.photos.compactMap(CameraPhoto.init(id:))
        info = saved.info
        seen = saved.seen
        for kind in Picture.allCases {
            let place = folder.appending(path: kind.rawValue)
            try? FileManager.default.createDirectory(at: place, withIntermediateDirectories: true)
            let files = (try? FileManager.default.contentsOfDirectory(at: place, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
            let dated = files.map { ($0.lastPathComponent, (try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast) }
            names[kind] = dated.sorted { $0.1 < $1.1 }.map(\.0)
            have[kind] = Set(names[kind] ?? [])
        }
        // The camera has the originals, so none of this belongs in an iCloud backup.
        var place = folder
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? place.setResourceValues(values)
    }

    static func standard() -> Catalog { Catalog(folder: URL.applicationSupportDirectory.appending(path: "catalog")) }

    func listed(_ list: [CameraPhoto], at date: Date = .now) {
        let ids = Set(list.map(\.id))
        for photo in photos where !ids.contains(photo.id) { remove(photo.id) }
        info = info.filter { ids.contains($0.key) }
        photos = list
        seen = date
        save()
    }

    func keep(_ details: PhotoInfo, for photo: CameraPhoto) {
        info[photo.id] = details
        saveSoon()
    }

    /// Another card, or a formatted one, uses the same names for different photos.
    func forget(folder name: String) {
        for photo in photos where photo.folder == name {
            remove(photo.id)
            info[photo.id] = nil
        }
        save()
    }

    // MARK: Pictures

    /// Where the picture is, or nil if it isn't on the iPhone.
    func picture(_ kind: Picture, _ id: String) -> URL? {
        let name = Self.name(id)
        return have[kind]?.contains(name) == true ? url(kind, name) : nil
    }

    func store(_ data: Data, _ kind: Picture, _ id: String) {
        let name = Self.name(id)
        do { try data.write(to: url(kind, name), options: .atomic) } catch { return log("catalog: \(error)") }
        guard have[kind, default: []].insert(name).inserted else { return }
        names[kind, default: []].append(name)
        if kind == .view, let list = names[.view], list.count > viewLimit { drop(.view, list[0]) }
    }

    private func remove(_ id: String) { for kind in Picture.allCases { drop(kind, Self.name(id)) } }

    private func drop(_ kind: Picture, _ name: String) {
        guard have[kind]?.remove(name) != nil else { return }
        names[kind]?.removeAll { $0 == name }
        try? FileManager.default.removeItem(at: url(kind, name))
    }

    private func url(_ kind: Picture, _ name: String) -> URL { folder.appending(path: kind.rawValue).appending(path: name) }
    private static func name(_ id: String) -> String { id.replacingOccurrences(of: "/", with: "_") }

    // MARK: Saving

    /// Details arrive many times a second, so they're written together.
    private func saveSoon() {
        guard saving == nil else { return }
        saving = Task { [weak self] in
            try? await Task.sleep(for: .seconds(3))
            guard !Task.isCancelled else { return }
            self?.save()
        }
    }

    func save() {
        saving?.cancel()
        saving = nil
        let saved = Saved(photos: photos.map(\.id), info: info, seen: seen)
        let file = folder.appending(path: "catalog.json")
        Self.disk.async {
            do { try JSONEncoder().encode(saved).write(to: file, options: .atomic) } catch { log("catalog: \(error)") }
        }
    }

    /// For tests: waits until everything is on disk.
    static func flush() { disk.sync {} }
}
