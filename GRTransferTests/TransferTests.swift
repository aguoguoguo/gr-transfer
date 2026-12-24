import UIKit
import XCTest
@testable import GRTransfer

/// A camera in memory whose failures the tests control.
@MainActor
final class StubCamera: CameraAPI {
    var online = true
    var downloads: [String] = []
    /// What the camera lists, and everything it was asked for: "info 100RICOH/A.JPG".
    var list: [CameraPhoto] = []
    var requests: [String] = []
    /// Capture times that differ from the usual, to look like another card.
    var taken: [String: String] = [:]
    /// Called before each download. Throw to make it fail.
    var beforeDownload: ((CameraPhoto) throws -> Void)?

    func status(timeout: TimeInterval) async throws -> CameraStatus {
        guard online else { throw URLError(.timedOut) }
        requests.append("status")
        return CameraStatus(model: "RICOH GR III", battery: 72, firmware: nil, shotsLeft: nil)
    }
    func photos() async throws -> [CameraPhoto] {
        guard online else { throw URLError(.timedOut) }
        requests.append("list")
        return list
    }
    func info(_ photo: CameraPhoto) async throws -> PhotoInfo {
        guard online else { throw URLError(.timedOut) }
        requests.append("info \(photo.id)")
        return PhotoInfo(size: 10_000_000, taken: taken[photo.id] ?? "2026-12-\(photo.file.suffix(6).prefix(2))T10:00:00", orientation: 1)
    }
    func image(_ photo: CameraPhoto, size: ImageSize) async throws -> Data {
        guard online else { throw URLError(.timedOut) }
        requests.append("\(size) \(photo.id)")
        return Self.picture
    }
    func download(_ photo: CameraPhoto, size: ImageSize, to destination: URL,
                  progress: (@Sendable (Double) -> Void)?) async throws -> Int {
        requests.append("download \(photo.id)")
        await Task.yield()
        try beforeDownload?(photo)
        guard online else { throw URLError(.networkConnectionLost) }
        try FileManager.default.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(photo.id.utf8).write(to: destination)
        downloads.append(photo.id)
        return photo.id.utf8.count
    }
    func powerOff() async throws {
        requests.append("off")
        online = false
    }

    static let picture: Data = {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        return UIGraphicsImageRenderer(size: CGSize(width: 30, height: 20), format: format).jpegData(withCompressionQuality: 0.5) {
            UIColor.gray.setFill()
            $0.fill(CGRect(x: 0, y: 0, width: 30, height: 20))
        }
    }()
}

@MainActor
final class TransferTests: XCTestCase {
    private var folder: URL!
    private var camera: StubCamera!
    private var ledger: TransferLedger!
    private var savedFiles: [String] = []

    override func setUp() async throws {
        folder = URL.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        camera = StubCamera()
        ledger = TransferLedger(file: folder.appending(path: "ledger"))
        savedFiles = []
    }

    override func tearDown() async throws { try? FileManager.default.removeItem(at: folder) }

    private func photos(_ count: Int) -> [CameraPhoto] {
        (0..<count).map { CameraPhoto(folder: "100RICOH", file: String(format: "R%07d.JPG", $0)) }
    }

    private func session(_ photos: [CameraPhoto], size: TransferSize = .full,
                         save: ((URL) throws -> Void)? = nil) -> TransferSession {
        TransferSession(photos: photos, size: size, camera: camera, ledger: ledger,
                        folder: folder.appending(path: "batch"), checkPause: .milliseconds(1)) { [weak self] file, photo in
            try save?(file)
            XCTAssertTrue(FileManager.default.fileExists(atPath: file.path))
            try FileManager.default.removeItem(at: file)
            self?.savedFiles.append(photo.id)
            return "asset-\(photo.file)"
        }
    }

    func testCopiesEverythingOnceAndRemembersIt() async {
        let list = photos(5)
        let session = session(list)
        await session.run()
        XCTAssertEqual(session.phase, .done)
        XCTAssertEqual(savedFiles, list.map(\.id))
        let reopened = TransferLedger(file: folder.appending(path: "ledger"))
        XCTAssertTrue(list.allSatisfy(reopened.contains))
        XCTAssertEqual(reopened.count, 5)
    }

    func testDropoutKeepsSavedPhotosAndCarriesOnWithTheRest() async {
        let list = photos(8)
        camera.beforeDownload = { [camera] photo in if photo == list[3] { camera?.online = false } }
        let session = session(list)
        await session.run()
        XCTAssertEqual(session.phase, .lost)
        XCTAssertEqual(session.saved.count, 3)
        XCTAssertEqual(session.remaining.count, 5)

        camera.beforeDownload = nil
        camera.online = true
        await session.run()
        XCTAssertEqual(session.phase, .done)
        XCTAssertEqual(savedFiles, list.map(\.id), "each photo is saved exactly once")
    }

    func testOneBadPhotoIsSkippedAfterTwoTries() async {
        let list = photos(3)
        var tries = 0
        camera.beforeDownload = { photo in
            if photo == list[1] { tries += 1; throw CameraError.notAnImage }
        }
        let session = session(list)
        await session.run()
        XCTAssertEqual(session.phase, .done)
        XCTAssertEqual(tries, 2)
        XCTAssertEqual(session.skipped, [list[1].id])
        XCTAssertFalse(ledger.contains(list[1]))
    }

    func testPhotosRefusingStopsAndCanBeRetried() async {
        struct Full: Error {}
        var refuse = true
        let session = session(photos(2)) { _ in if refuse { throw Full() } }
        await session.run()
        guard case .cannotSave = session.phase else { return XCTFail("\(session.phase)") }
        XCTAssertEqual(ledger.count, 0)
        refuse = false
        await session.run()
        XCTAssertEqual(session.phase, .done)
        XCTAssertEqual(ledger.count, 2)
    }

    func testStop() async {
        let session = session(photos(50))
        var task: Task<Void, Never>?
        camera.beforeDownload = { photo in if photo.file == "R0000002.JPG" { task?.cancel() } }
        task = Task { await session.run() }
        await task?.value
        XCTAssertEqual(session.phase, .stopped)
        XCTAssertLessThan(session.saved.count, 5)
    }

    func testBytesLeftOnlyFromRealSizes() async {
        let list = photos(2)
        XCTAssertNil(session(list).bytesLeft)
        let known = TransferSession(photos: list, size: .full, sizes: [list[0].id: 5, list[1].id: 7],
                                    camera: camera, ledger: ledger) { _, _ in nil }
        XCTAssertEqual(known.bytesLeft, 12)
        let xs = TransferSession(photos: list, size: .xs, sizes: [list[0].id: 5, list[1].id: 7],
                                 camera: camera, ledger: ledger) { _, _ in nil }
        XCTAssertNil(xs.bytesLeft)
    }

    func testReusedFileNameCountsAsNew() throws {
        let photo = photos(1)[0]
        try ledger.record(photo, taken: "2026-01-01T10:00:00")
        XCTAssertFalse(ledger.check(photo, taken: "2026-01-01T10:00:00"))
        XCTAssertFalse(ledger.check(photo, taken: nil))
        XCTAssertTrue(ledger.contains(photo))
        XCTAssertTrue(ledger.check(photo, taken: "2026-12-01T10:00:00"))
        XCTAssertFalse(ledger.contains(photo))
        try ledger.record(photo, taken: "2026-12-01T10:00:00")
        XCTAssertTrue(ledger.contains(photo))
    }

    func testLedgerSurvivesAHalfWrittenLine() throws {
        let file = folder.appending(path: "ledger")
        try Data((#"{"id":"100RICOH/A.JPG"}"# + "\n" + #"{"id":"100RIC"#).utf8).write(to: file)
        let ledger = TransferLedger(file: file)
        XCTAssertEqual(ledger.count, 1)
        try ledger.record(CameraPhoto(folder: "100RICOH", file: "B.JPG"), taken: nil)
        XCTAssertEqual(TransferLedger(file: file).count, 2)
    }

    func testDragSelectsAndDragsBack() {
        let order = ["a", "b", "c", "d", "e"]
        let add = RangeSelection(start: 1, order: order, selected: ["e"])
        XCTAssertEqual(add.selection(to: 3, order: order), ["b", "c", "d", "e"])
        XCTAssertEqual(add.selection(to: 0, order: order), ["a", "b", "e"])
        let remove = RangeSelection(start: 1, order: order, selected: ["b", "c", "e"])
        XCTAssertEqual(remove.selection(to: 2, order: order), ["e"])
    }

    func testLogHidesPasswordAndCameraName() {
        let log = AppLog(file: folder.appending(path: "log"))
        log.hide("10148143")
        log.add("joining GR_20D70B with 10148143")
        XCTAssertFalse(log.text.contains("10148143"))
        XCTAssertFalse(log.text.contains("20D70B"))
        XCTAssertTrue(log.text.contains("joining"))
    }

    func testThumbnailLosesItsBarsAndTurnsUpright() throws {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let data = UIGraphicsImageRenderer(size: CGSize(width: 160, height: 120), format: format).jpegData(withCompressionQuality: 0.9) {
            UIColor.red.setFill()
            $0.fill(CGRect(x: 0, y: 0, width: 160, height: 120))
        }
        XCTAssertEqual(PhotoLoader.decode(data, orientation: 1)?.size, CGSize(width: 160, height: 104))
        XCTAssertEqual(PhotoLoader.decode(data, orientation: 6)?.size, CGSize(width: 104, height: 160))
        XCTAssertNil(PhotoLoader.decode(Data("nope".utf8), orientation: 1))
    }
}
