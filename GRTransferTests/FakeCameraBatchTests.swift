import Photos
import XCTest
@testable import GRTransfer

/// Runs the real client, transfer loop and Photos saving against `Tools/fake_camera.py` at the real
/// camera's address. Skipped when the fake camera isn't running (GitHub Actions starts it).
@MainActor
final class FakeCameraBatchTests: XCTestCase {
    private var folder: URL!
    private let client = CameraClient()

    override func setUp() async throws {
        do { try await control("reset") } catch { throw XCTSkip("no fake camera") }
        folder = URL.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        if let folder { try? FileManager.default.removeItem(at: folder) }
        try? await control("reset")
    }

    @discardableResult
    private func control(_ command: String) async throws -> [String: Any] {
        let url = URL(string: "http://127.0.0.1:8099/\(command)")!
        let (data, _) = try await URLSession.shared.data(from: url)
        return try JSONSerialization.jsonObject(with: data) as? [String: Any] ?? [:]
    }

    private func run(_ photos: [CameraPhoto], size: TransferSize, ledger: TransferLedger, saver: PhotoSaver) -> TransferSession {
        TransferSession(photos: photos, size: size, camera: client, ledger: ledger,
                        folder: folder.appending(path: "batch"), checkPause: .milliseconds(200)) { file, photo in
            try await saver.save(file, name: photo.file)
        }
    }

    private func albumCount() -> Int {
        PhotoSaver.existingAlbum().map { PHAsset.fetchAssets(in: $0, options: nil).count } ?? 0
    }

    func testLargeBatchWithADropoutKeepsMemoryLow() async throws {
        try await control("set?new=240&dropAfter=120")
        // The question can't be answered from here. The walkthrough answers it.
        guard PHPhotoLibrary.authorizationStatus(for: .readWrite) == .authorized else {
            return XCTFail("Photos access hasn't been allowed on this simulator")
        }
        let saver = PhotoSaver()
        try await saver.requestAccess()
        let photos = try await client.photos()
        XCTAssertEqual(photos.count, 240, "JPEGs only")
        let ledger = TransferLedger(file: folder.appending(path: "ledger"))
        let before = albumCount()

        let start = Self.memory()
        let meter = Task.detached { () -> Int in
            var peak = 0
            while !Task.isCancelled {
                peak = max(peak, Self.memory())
                try? await Task.sleep(for: .milliseconds(50))
            }
            return peak
        }

        let xs = run(photos, size: .xs, ledger: ledger, saver: saver)
        await xs.run()
        XCTAssertEqual(xs.phase, .lost)
        XCTAssertEqual(xs.saved.count, 120)
        try await control("set?online=1")
        await xs.run()
        XCTAssertEqual(xs.phase, .done)
        XCTAssertEqual(xs.skipped, [])
        XCTAssertEqual(ledger.count, 240)
        let assets = photos.compactMap { ledger.record(of: $0)?.asset }
        XCTAssertEqual(PHAsset.fetchAssets(withLocalIdentifiers: assets, options: nil).count, 240, "Photos finds each one again")
        XCTAssertEqual(albumCount() - before, 240, "every photo is in the GR album once")

        let full = run(Array(photos.prefix(30)), size: .full, ledger: ledger, saver: saver)
        await full.run()
        XCTAssertEqual(full.phase, .done)
        XCTAssertEqual(albumCount() - before, 270)

        meter.cancel()
        let peak = await meter.value
        print("MEMORY start \(start / 1_048_576) MB, peak \(peak / 1_048_576) MB")
        XCTAssertLessThan(peak - start, 100 * 1_048_576)
    }

    func testCutOffAndFakeAnswersAreTriedAgain() async throws {
        try await control("set?new=3")
        let photos = try await client.photos()
        let ledger = TransferLedger(file: folder.appending(path: "ledger"))
        for problem in ["truncateNext=1", "errorNext=1"] {
            try await control("set?\(problem)")
            var sizes: [Int] = []
            let session = TransferSession(photos: photos, size: .xs, camera: client, ledger: ledger,
                                          folder: folder.appending(path: "batch"), checkPause: .milliseconds(200)) { file, _ in
                sizes.append(try Data(contentsOf: file).count)
                return nil
            }
            await session.run()
            XCTAssertEqual(session.phase, .done, problem)
            XCTAssertEqual(session.skipped, [], problem)
            XCTAssertEqual(sizes.count, 3, problem)
            XCTAssertEqual(Set(sizes).count, 1, "only whole files reach Photos after \(problem)")
        }
    }

    func testAccessToTheRealAddress() async throws {
        let status = try await client.status(timeout: 5)
        XCTAssertEqual(status, CameraStatus(model: "RICOH GR III", battery: 72, firmware: "2.20", shotsLeft: 1204))
        XCTAssertFalse(AppLog.shared.text.contains("fakepass"))
    }

    /// Bytes iOS counts against the app.
    nonisolated private static func memory() -> Int {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        return result == KERN_SUCCESS ? Int(info.phys_footprint) : 0
    }
}
