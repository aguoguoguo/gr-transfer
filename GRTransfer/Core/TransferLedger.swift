import Foundation

/// Remembers which photos are already in Photos. One JSON line per saved photo, only ever appended,
/// so a crash in the middle of a batch loses at most the line being written.
/// Version 1 wrote only `id` and `taken`. Those lines are still in the file and must keep working.
@MainActor
final class TransferLedger {
    struct Entry: Codable, Equatable {
        var id: String
        /// Capture time from the camera, to notice when a file name is reused for another photo.
        var taken: String?
        var size: TransferSize?
        /// How Photos finds the picture again.
        var asset: String?
        var date: Date?
    }

    struct Record: Equatable {
        var taken: String?
        /// Empty for photos saved by version 1, which didn't write it down.
        var sizes: Set<TransferSize> = []
        /// The biggest copy in Photos, if known.
        var asset: String?
    }

    private let file: URL
    private var records: [String: Record] = [:]
    private var reused: Set<String> = []

    init(file: URL) {
        self.file = file
        let text = (try? String(contentsOf: file, encoding: .utf8)) ?? ""
        for line in text.split(separator: "\n") {
            guard let entry = try? JSONDecoder().decode(Entry.self, from: Data(line.utf8)) else { continue }
            add(entry)
        }
    }

    static func standard() -> TransferLedger {
        let folder = URL.applicationSupportDirectory
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return TransferLedger(file: folder.appending(path: "transferred.jsonl"))
    }

    var count: Int { records.count }
    /// Photos saved by version 1.
    var countWithoutSize: Int { records.values.count { $0.sizes.isEmpty } }

    func contains(_ photo: CameraPhoto) -> Bool { record(of: photo) != nil }

    func record(of photo: CameraPhoto) -> Record? { reused.contains(photo.id) ? nil : records[photo.id] }

    func record(_ photo: CameraPhoto, taken: String?, size: TransferSize? = nil, asset: String? = nil) throws {
        let entry = Entry(id: photo.id, taken: taken, size: size, asset: asset, date: .now)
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
        if reused.remove(photo.id) != nil { records[photo.id] = nil }
        add(entry)
    }

    /// XS now and Full later are two lines about one photo.
    private func add(_ entry: Entry) {
        var record = records[entry.id] ?? Record(taken: entry.taken)
        if let old = record.taken, let new = entry.taken, old != new { record = Record(taken: new) }
        record.taken = record.taken ?? entry.taken
        if entry.asset != nil, entry.size == .full || !record.sizes.contains(.full) { record.asset = entry.asset }
        if let size = entry.size { record.sizes.insert(size) }
        records[entry.id] = record
    }

    /// Compares a listed photo with the one that was saved under the same name.
    /// Returns true if this just turned an "already transferred" photo back into a new one.
    @discardableResult
    func check(_ photo: CameraPhoto, taken: String?) -> Bool {
        guard let saved = records[photo.id]?.taken, let taken, saved != taken else { return false }
        return reused.insert(photo.id).inserted
    }
}
