import Foundation

/// Remembers which photos are already in Photos. One JSON line per saved photo, only ever appended,
/// so a crash in the middle of a batch loses at most the line being written.
@MainActor
final class TransferLedger {
    struct Entry: Codable, Equatable {
        var id: String
        /// Capture time from the camera, to notice when a file name is reused for another photo.
        var taken: String?
    }

    private let file: URL
    private var entries: [String: Entry] = [:]
    private var reused: Set<String> = []

    init(file: URL) {
        self.file = file
        let text = (try? String(contentsOf: file, encoding: .utf8)) ?? ""
        for line in text.split(separator: "\n") {
            guard let entry = try? JSONDecoder().decode(Entry.self, from: Data(line.utf8)) else { continue }
            entries[entry.id] = entry
        }
    }

    static func standard() -> TransferLedger {
        let folder = URL.applicationSupportDirectory
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return TransferLedger(file: folder.appending(path: "transferred.jsonl"))
    }

    var count: Int { entries.count }

    func contains(_ photo: CameraPhoto) -> Bool {
        entries[photo.id] != nil && !reused.contains(photo.id)
    }

    func record(_ photo: CameraPhoto, taken: String?) throws {
        let entry = Entry(id: photo.id, taken: taken)
        // The leading newline ends any half-written line left by a crash. Blank lines are skipped.
        var line = Data("\n".utf8)
        line.append(try JSONEncoder().encode(entry))
        line.append(Data("\n".utf8))
        if let handle = try? FileHandle(forWritingTo: file) {
            defer { try? handle.close() }
            try handle.seekToEnd()
            try handle.write(contentsOf: line)
        } else {
            try line.write(to: file)
        }
        entries[photo.id] = entry
        reused.remove(photo.id)
    }

    /// Compares a listed photo with the one that was saved under the same name.
    /// Returns true if this just turned an "already transferred" photo back into a new one.
    @discardableResult
    func check(_ photo: CameraPhoto, taken: String?) -> Bool {
        guard let saved = entries[photo.id]?.taken, let taken, saved != taken else { return false }
        return reused.insert(photo.id).inserted
    }
}
