import Foundation

/// What Austin decided about photos, and what the app did: favourites, skipped, waiting for the
/// camera, history and failures. Small, and written to disk at every change.
@MainActor
final class Library {
    struct Waiting: Codable, Equatable {
        var id: String
        var size: TransferSize
    }
    struct Batch: Codable, Equatable, Identifiable {
        var id = UUID()
        var date: Date
        var photos: [Waiting]
    }
    private struct Saved: Codable, Equatable {
        var favourites: Set<String> = []
        var skipped: Set<String> = []
        var waiting: [Waiting] = []
        var failed: [Waiting] = []
        var history: [Batch] = []
    }

    private let file: URL
    private var saved: Saved { didSet { write() } }

    init(file: URL) {
        self.file = file
        saved = (try? Data(contentsOf: file)).flatMap { try? JSONDecoder().decode(Saved.self, from: $0) } ?? Saved()
    }

    static func standard() -> Library { Library(file: URL.applicationSupportDirectory.appending(path: "library.json")) }

    var favourites: Set<String> { saved.favourites }
    var skipped: Set<String> { saved.skipped }
    var waiting: [Waiting] { saved.waiting }
    var failed: [Waiting] { saved.failed }
    /// Newest first.
    var history: [Batch] { saved.history }

    func toggleFavourite(_ id: String) { saved.favourites.formSymmetricDifference([id]) }
    func toggleSkipped(_ id: String) { saved.skipped.formSymmetricDifference([id]) }

    /// Adds photos to the waiting list. One that's already there gets the new size.
    func wait(for photos: [Waiting]) {
        let ids = Set(photos.map(\.id))
        var next = saved
        next.waiting = next.waiting.filter { !ids.contains($0.id) } + photos
        next.failed.removeAll { ids.contains($0.id) }
        saved = next
    }
    func stopWaiting(for ids: Set<String>) { saved.waiting.removeAll { ids.contains($0.id) } }
    func forgetFailed(_ ids: Set<String>) { saved.failed.removeAll { ids.contains($0.id) } }

    func photoSaved(_ id: String) {
        var next = saved
        next.waiting.removeAll { $0.id == id }
        next.failed.removeAll { $0.id == id }
        next.skipped.remove(id)
        if next != saved { saved = next }
    }

    /// Writes down what one transfer did. Called again with the same `batch` after a dropout.
    func finished(batch: UUID, saved done: [Waiting], failed: [Waiting], date: Date = .now) {
        var next = saved
        let ids = Set(failed.map(\.id))
        next.failed = next.failed.filter { !ids.contains($0.id) } + failed
        next.waiting.removeAll { ids.contains($0.id) }
        if !done.isEmpty {
            next.history.removeAll { $0.id == batch }
            next.history.insert(Batch(id: batch, date: date, photos: done), at: 0)
        }
        next.history = Array(next.history.prefix(200))
        if next != saved { saved = next }
    }

    /// Another card, or a formatted one, uses the same names for different photos.
    func forget(folder: String) {
        let gone = { (id: String) in id.hasPrefix(folder + "/") }
        var next = saved
        next.favourites = next.favourites.filter { !gone($0) }
        next.skipped = next.skipped.filter { !gone($0) }
        next.waiting.removeAll { gone($0.id) }
        next.failed.removeAll { gone($0.id) }
        saved = next
    }

    private func write() {
        do {
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONEncoder().encode(saved).write(to: file, options: .atomic)
        } catch { log("library: \(error)") }
    }
}