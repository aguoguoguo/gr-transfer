import UIKit
import XCTest
@testable import GRTransfer

/// The app's rules, with a camera in memory and without Photos.
@MainActor
final class AppModelTests: XCTestCase {
    private var folder: URL!
    private var camera: StubCamera!
    private var savedFiles: [String] = []
    private var saveError: Error?

    override func setUp() async throws {
        folder = URL.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        camera = StubCamera()
        camera.list = (0..<12).map { photo($0) }.reversed()
        for key in ["transferSize", "connectsOnOpen", "turnsOffWhenFinished", "albumName"] { UserDefaults.standard.removeObject(forKey: key) }
        UserDefaults.standard.set(true, forKey: "connectedBefore")
        savedFiles = []
        saveError = nil
    }

    override func tearDown() async throws { try? FileManager.default.removeItem(at: folder) }

    /// R0001000.JPG is from day 00... `StubCamera` makes the day from the last two digits.
    private func photo(_ n: Int) -> CameraPhoto { CameraPhoto(folder: "100RICOH", file: String(format: "R00010%02d.JPG", n + 1)) }

    private func model() -> AppModel {
        AppModel(camera: camera, ledger: TransferLedger(file: folder.appending(path: "transferred.jsonl")),
                 library: Library(file: folder.appending(path: "library.json")),
                 catalog: Catalog(folder: folder.appending(path: "catalog"))) { [weak self] file, photo in
            if let error = self?.saveError { throw error }
            try FileManager.default.removeItem(at: file)
            self?.savedFiles.append(photo.id)
            return nil
        }
    }

    private func until(_ what: String, _ seconds: Double = 10, line: UInt = #line, _ done: () -> Bool) async {
        let end = Date.now.addingTimeInterval(seconds)
        while !done() {
            if Date.now > end { return XCTFail("waited too long for: \(what)", line: line) }
            try? await Task.sleep(for: .milliseconds(5))
        }
    }

    // MARK: Coming from version 1.0.8

    func testVersion1RecordsStayTransferred() async throws {
        // Exactly what 1.0.8 wrote: a blank line, then the entry.
        let old = (0..<5).map { "\n{\"id\":\"100RICOH\\/\(photo($0).file)\",\"taken\":\"2026-12-0\($0 + 1)T10:00:00\"}\n" }.joined()
        let file = folder.appending(path: "transferred.jsonl")
        try Data(old.utf8).write(to: file)
        let model = model()
        XCTAssertTrue(model.showsConnect, "nothing to look at yet")
        await model.launch()
        XCTAssertTrue(model.isConnected)
        XCTAssertEqual(model.transferredCount, 5)
        XCTAssertEqual(model.newPhotos.count, 7)
        XCTAssertEqual(model.mark(photo(0)), .transferred(nil), "the size wasn't written down")
        XCTAssertEqual(model.savedBefore, 5)

        // The Full size can still come later, and the old lines stay in the file.
        await model.transfer([.init(id: photo(0).id, size: .full)])
        await until("the transfer") { model.session?.phase == .done }
        XCTAssertEqual(model.mark(photo(0)), .transferred(.full))
        XCTAssertTrue(try String(contentsOf: file, encoding: .utf8).hasPrefix(old))
        XCTAssertEqual(self.model().transferredCount, 5)
    }

    func testXSThenFull() throws {
        let file = folder.appending(path: "ledger")
        let ledger = TransferLedger(file: file)
        try ledger.record(photo(0), taken: "a", size: .xs, asset: "small")
        try ledger.record(photo(0), taken: "a", size: .full, asset: "big")
        try ledger.record(photo(0), taken: "a", size: .xs, asset: "small again")
        for ledger in [ledger, TransferLedger(file: file)] {
            XCTAssertEqual(ledger.record(of: photo(0)), .init(taken: "a", sizes: [.xs, .full], asset: "big"))
            XCTAssertEqual(ledger.count, 1)
        }
        // Another photo with the same name starts from nothing.
        XCTAssertTrue(ledger.check(photo(0), taken: "b"))
        XCTAssertNil(ledger.record(of: photo(0)))
        try ledger.record(photo(0), taken: "b", size: .xs, asset: "other")
        XCTAssertEqual(ledger.record(of: photo(0)), .init(taken: "b", sizes: [.xs], asset: "other"))
        XCTAssertEqual(TransferLedger(file: file).record(of: photo(0)), .init(taken: "b", sizes: [.xs], asset: "other"))
    }

    // MARK: Browsing during a transfer

    func testBrowsingAsksTheCameraForNothingDuringATransfer() async {
        let model = model()
        await model.launch()
        var during: [String] = []
        // Everything a finger can do while photos are going over.
        model.startSelecting(Set(model.newPhotos.map(\.id)))
        await model.loader.pause()
        camera.requests = []
        await model.transferSelection()
        model.showsTransfer = false
        while model.isTransferring {
            model.loader.show(model.order)
            model.loader.wantDetails(model.order)
            model.viewing = model.order.randomElement()
            model.show = model.show == .all ? .new : .all
            model.oldestFirst.toggle()
            if let any = model.order.first { model.toggleFavourite(any) }
            await model.refresh()
            during = camera.requests
            await Task.yield()
        }
        XCTAssertFalse(during.isEmpty)
        XCTAssertTrue(during.allSatisfy { $0.hasPrefix("info ") || $0.hasPrefix("download ") }, "\(during)")
        // Each photo costs exactly its own two requests, in the old order: newest first.
        XCTAssertEqual(camera.downloads, camera.list.map(\.id))
        XCTAssertEqual(savedFiles.count, 12)
        // Afterwards the pictures arrive after all.
        await until("pictures") { self.camera.requests.contains { $0.hasPrefix("thumb ") } }
    }

    func testPickingMoreDuringATransferComesNext() async {
        let model = model()
        await model.launch()
        var added = false
        camera.beforeDownload = { photo in
            guard !added else { return }
            added = true
            Task { @MainActor in await model.transfer([.init(id: self.photo(3).id, size: .full)]) }
        }
        await model.transfer([.init(id: photo(0).id, size: .xs), .init(id: photo(1).id, size: .xs), .init(id: photo(2).id, size: .xs)])
        await until("both transfers") { self.savedFiles.count == 4 && !model.isTransferring }
        XCTAssertEqual(model.mark(photo(3)), .transferred(.full))
        XCTAssertEqual(model.waiting, [])
    }

    // MARK: Camera off

    func testPickingWithTheCameraOffWaitsForATap() async {
        var first: AppModel? = model()
        await first?.launch()
        await until("small pictures") { self.camera.requests.filter { $0.hasPrefix("thumb ") }.count == 12 }
        first?.becameActive(false)
        Catalog.flush()
        first = nil

        // Next time there's no camera.
        camera.online = false
        let model = model()
        XCTAssertFalse(model.showsConnect)
        XCTAssertEqual(model.photos.count, 12)
        XCTAssertEqual(model.sections.count, 12, "the days are known too")
        _ = model.loader.image(photo(4).id)
        await until("a small copy") { model.loader.image(self.photo(4).id) != nil }
        model.startSelecting([photo(4).id, photo(5).id])
        await model.transferSelection()
        XCTAssertEqual(model.waiting.count, 2)
        XCTAssertEqual(model.tab, .transfers)

        // It connects, but nobody said to transfer.
        camera.online = true
        await model.launch()
        XCTAssertTrue(model.isConnected)
        try? await Task.sleep(for: .milliseconds(100))
        XCTAssertNil(model.session)
        XCTAssertEqual(camera.downloads, [])

        model.connectAndTransfer()
        await until("the transfer") { model.session?.phase == .done }
        XCTAssertEqual(Set(camera.downloads), [photo(4).id, photo(5).id])
        XCTAssertEqual(model.waiting, [])
        XCTAssertEqual(model.history.first?.photos.count, 2)
    }

    func testConnectAndTransfer() async {
        Library(file: folder.appending(path: "library.json")).wait(for: [.init(id: photo(4).id, size: .xs), .init(id: "100RICOH/GONE.JPG", size: .xs)])
        let model = model()
        model.connectAndTransfer()
        await until("the transfer") { model.session?.phase == .done }
        XCTAssertEqual(savedFiles, [photo(4).id])
        XCTAssertEqual(model.waiting, [], "a photo that's gone from the camera isn't waited for")
    }

    // MARK: Dropout

    func testDropoutThenLater() async {
        let model = model()
        await model.launch()
        camera.beforeDownload = { [camera] photo in if camera?.downloads.count == 5 { camera?.online = false } }
        model.startSelecting(Set(model.newPhotos.map(\.id)))
        await model.transferSelection()
        await until("the dropout", 20) { model.session?.phase == .lost }
        XCTAssertFalse(model.isConnected)
        XCTAssertEqual(model.transferredCount, 5)

        // Coming back to the app doesn't restart it.
        model.becameActive(false)
        model.becameActive(true)
        XCTAssertEqual(model.session?.phase, .lost)
        model.keepRestForLater()
        XCTAssertNil(model.session)
        XCTAssertEqual(model.waiting.count, 7)
        XCTAssertEqual(model.history.map(\.photos.count), [5])

        camera.beforeDownload = nil
        camera.online = true
        model.connectAndTransfer()
        await until("the rest") { model.session?.phase == .done }
        XCTAssertEqual(savedFiles, camera.list.map(\.id), "each photo once, in order")
    }

    func testDropoutThenReconnect() async {
        let model = model()
        await model.launch()
        camera.beforeDownload = { [camera] photo in if camera?.downloads.count == 5 { camera?.online = false } }
        model.startSelecting(Set(model.newPhotos.map(\.id)))
        await model.transferSelection()
        await until("the dropout", 20) { model.session?.phase == .lost }
        camera.beforeDownload = nil
        camera.online = true
        model.joinMyself()
        await until("the rest") { model.session?.phase == .done }
        XCTAssertEqual(savedFiles, camera.list.map(\.id))
        XCTAssertEqual(model.history.map(\.photos.count), [12], "one transfer, not two")
    }

    // MARK: Trouble saving

    func testFullIPhoneSendsTheRestAsXS() async {
        let model = model()
        await model.launch()
        model.size = .full
        saveError = NSError(domain: "PHPhotosErrorDomain", code: 3305)
        model.startSelecting([photo(0).id, photo(1).id])
        await model.transferSelection()
        await until("the full iPhone") { model.session?.phase == .iPhoneFull }
        saveError = nil
        await model.retrySaving(asXS: true)
        await until("the rest") { model.session?.phase == .done }
        XCTAssertEqual(model.mark(photo(0)), .transferred(.xs))
    }

    func testFailedPhotoCanBeTriedAgain() async {
        let model = model()
        await model.launch()
        camera.beforeDownload = { photo in if photo == self.photo(2) { throw CameraError.notAnImage } }
        await model.transfer([.init(id: photo(2).id, size: .xs), .init(id: photo(3).id, size: .xs)])
        await until("the transfer") { model.session?.phase == .done }
        XCTAssertEqual(model.failed.map(\.id), [photo(2).id])
        camera.beforeDownload = nil
        model.backToPhotos()
        model.retryFailed()
        await until("the retry") { model.session?.phase == .done }
        XCTAssertEqual(model.failed, [])
        XCTAssertEqual(model.transferredCount, 2)
    }

    // MARK: Picking, skipping, favourites

    func testSkipAndFavourite() async {
        let model = model()
        await model.launch()
        model.show = .new
        model.viewing = photo(5)
        model.toggleSkipped(photo(5))
        XCTAssertEqual(model.viewing, photo(4), "on to the next one")
        XCTAssertEqual(model.count(.new), 11)
        XCTAssertFalse(model.order.contains(photo(5)))
        model.only = .skipped
        XCTAssertEqual(model.order, [photo(5)])
        model.toggleSkipped(photo(5))
        XCTAssertEqual(model.count(.new), 12)
        model.toggleFavourite(photo(1))
        model.only = .favourites
        XCTAssertEqual(model.order, [photo(1)])
        // It's all still there next time.
        XCTAssertTrue(self.model().isFavourite(photo(1)))
        XCTAssertFalse(camera.requests.contains("off"))
    }

    func testStopKeepsTheRestSelected() async {
        let model = model()
        await model.launch()
        camera.beforeDownload = { [camera] _ in if camera?.downloads.count == 2 { Task { @MainActor in model.stopTransfer() } } }
        model.startSelecting(Set(model.newPhotos.map(\.id)))
        await model.transferSelection()
        await until("stopping") { model.session == nil }
        XCTAssertTrue(model.isSelecting)
        XCTAssertEqual(model.selection.count + savedFiles.count, 12)
    }

    func testTurnsOffWhenFinished() async {
        let model = model()
        await model.launch()
        model.turnsOffWhenFinished = true
        await model.transfer([.init(id: photo(0).id, size: .xs)])
        await until("turning off") { self.camera.requests.contains("off") }
        await until("the end") { !model.isConnected }
        XCTAssertEqual(model.session?.phase, .done)
    }

    // MARK: Cards

    func testAnotherCardWithTheSameNamesStartsFresh() async {
        let first = model()
        await first.launch()
        await first.transfer([.init(id: photo(0).id, size: .xs)])
        await until("the transfer") { first.session?.phase == .done }
        first.toggleSkipped(photo(1))
        await until("details") { first.info(self.photo(1)) != nil && first.info(self.photo(11)) != nil }
        first.becameActive(false)
        Catalog.flush()
        for photo in camera.list { camera.taken[photo.id] = "2027-01-01T10:00:00" }
        let second = model()
        await second.launch()
        XCTAssertEqual(second.newPhotos.count, 12)
        XCTAssertEqual(second.skippedCount, 0)
        XCTAssertEqual(second.info(photo(11))?.taken, "2027-01-01T10:00:00")
    }

    func testLargeCard() async {
        camera.list = (0..<5000).map { CameraPhoto(folder: "\(100 + $0 / 1000)RICOH", file: String(format: "R%07d.JPG", $0)) }.reversed()
        let model = model()
        let start = Date.now
        await model.launch()
        XCTAssertLessThan(Date.now.timeIntervalSince(start), 5)
        XCTAssertEqual(model.photos.count, 5000)
        let clock = ContinuousClock()
        let time = clock.measure { for _ in 0..<10 { model.oldestFirst.toggle() } }
        XCTAssertLessThan(time, .seconds(3), "sorting and grouping")
        // What's on screen comes before the other 4,990.
        camera.requests = []
        let shown = Array(model.order[2000..<2010])
        model.loader.show(shown)
        await until("what's on screen") { shown.allSatisfy { model.loader.image($0.id) != nil } }
        XCTAssertLessThan(camera.requests.count, 60)
        await model.loader.pause()
    }

    // MARK: Small things

    func testDays() {
        let photos = (0..<6).map { photo($0) }
        let days = ["2026-12-24", "2026-12-24", nil, "2026-12-24", "2026-12-23", nil]
        let sections = PhotoSection.make(photos, oldestFirst: false) { photo in days[photos.firstIndex(of: photo)!] }
        XCTAssertEqual(sections.map(\.id), ["2026-12-24", "2026-12-23", ""])
        XCTAssertEqual(sections.map(\.photos.count), [4, 1, 1])
        let now = Calendar.current.date(from: DateComponents(year: 2026, month: 12, day: 24, hour: 1))!
        XCTAssertEqual(CameraDate.day("2026-12-24", now: now), "Today")
        XCTAssertEqual(CameraDate.day("2026-12-23", now: now), "Yesterday")
        XCTAssertEqual(CameraDate.day("2026-12-19", now: now), "Saturday 19 December")
        XCTAssertEqual(CameraDate.day("2026-12-19", short: true, now: now), "19 Dec")
        XCTAssertEqual(CameraDate.day("2025-12-19", short: true, now: now), "19 Dec 2025")
        XCTAssertNil(CameraDate.dayID("0000-00-00T00:00:00"))
        XCTAssertTrue(["9:41", "09:41"].contains(CameraDate.time("2026-12-24T09:41:00", locale: Locale(identifier: "en_GB")))) // depends on the iOS version
        XCTAssertTrue(CameraDate.time("2026-12-24T15:41:00", locale: Locale(identifier: "en_US"))?.hasPrefix("3:41") == true)
    }

    func testExposureTexts() {
        func shutter(_ text: String) -> String? { PhotoInfo(shutter: text).shutterText }
        XCTAssertEqual(shutter("1.250"), "1/250")
        XCTAssertEqual(shutter("1/250"), "1/250")
        XCTAssertEqual(shutter("2.1"), "2 s")
        XCTAssertEqual(shutter("10.25"), "0.4 s")
        XCTAssertNil(shutter(""))
        XCTAssertEqual(PhotoInfo(aperture: "2.8").apertureText, "f/2.8")
        XCTAssertEqual(PhotoInfo(aperture: "8.0").apertureText, "f/8")
        XCTAssertEqual(PhotoInfo(exposure: "-0.3").exposureText, "\u{2212}0.3")
        XCTAssertEqual(PhotoInfo(exposure: "0.7").exposureText, "+0.7")
        XCTAssertEqual(PhotoInfo(exposure: "0.0").exposureText, "0.0")
    }
}
