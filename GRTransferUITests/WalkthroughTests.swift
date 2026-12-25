import XCTest

/// Uses the app like Austin would, against `Tools/fake_camera.py`, and takes a picture of every
/// screen in light and dark. Each test needs what `Tools/seed_walkthrough.sh` sets up for it, so
/// GitHub can run them side by side on separate Macs.
final class WalkthroughTests: XCTestCase {
    private let app = XCUIApplication()

    override func setUp() async throws {
        continueAfterFailure = false
        try look("light")
    }

    @discardableResult
    private func control(_ command: String) throws -> [String: Any] {
        let data = try Data(contentsOf: URL(string: "http://127.0.0.1:8099/\(command)")!)
        return try JSONSerialization.jsonObject(with: data) as? [String: Any] ?? [:]
    }

    /// The test can't switch the simulator itself, so `Tools/appearance_server.py` does.
    private func look(_ name: String) throws {
        _ = try Data(contentsOf: URL(string: "http://127.0.0.1:8098/\(name)")!)
        usleep(1_200_000)
    }

    /// How bright the screen is just under the status bar, 0...1.
    private func brightness() -> Double {
        guard let image = XCUIScreen.main.screenshot().image.cgImage,
              let strip = image.cropping(to: CGRect(x: 0, y: 0, width: image.width, height: 40)),
              let context = CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4, space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return 1 }
        context.draw(strip, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        return Double(context.data!.load(as: UInt8.self)) / 255
    }

    private func picture(_ name: String, dark: Bool = true) {
        func shoot(_ name: String) {
            let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
            shot.name = name
            shot.lifetime = .keepAlways
            add(shot)
        }
        shoot(name)
        guard dark else { return }
        // A picture that didn't work is reported, but the walk goes on.
        continueAfterFailure = true
        defer { continueAfterFailure = false }
        let before = brightness()
        do {
            try look("dark")
            XCTAssertTrue(settles { $0 < 0.2 }, "\(name) isn't dark")
            shoot(name + " dark")
            try look("light")
            XCTAssertTrue(settles { abs($0 - before) < 0.1 }, "\(name) didn't go back to light")
        } catch { XCTFail("\(error)") }
    }

    /// GitHub's Macs are sometimes slow to switch, so this waits for it, then for the fade to end.
    private func settles(_ isRight: (Double) -> Bool) -> Bool {
        for _ in 0..<30 {
            if isRight(brightness()) { usleep(600_000); return true }
            usleep(500_000)
        }
        return false
    }

    private func wait(for text: String, _ seconds: TimeInterval = 40, line: UInt = #line) {
        let found = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", text)).firstMatch
        XCTAssertTrue(found.waitForExistence(timeout: seconds), "no “\(text)”", line: line)
    }

    private func cell(_ number: Int) -> XCUIElement {
        app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'photo-' AND identifier ENDSWITH %@", "/R000\(number).JPG")).firstMatch
    }

    private func button(_ id: String, says expected: String, _ seconds: TimeInterval = 40, line: UInt = #line) {
        let button = app.buttons[id]
        let match = expectation(for: NSPredicate(format: "label == %@", expected), evaluatedWith: button)
        XCTAssertEqual(XCTWaiter.wait(for: [match], timeout: seconds), .completed,
                       "\(id) says “\(button.exists ? button.label : "nothing")”, not “\(expected)”", line: line)
    }

    private func tap(_ id: String, line: UInt = #line) {
        let button = app.buttons[id].firstMatch
        XCTAssertTrue(button.waitForExistence(timeout: 40), "no button \(id)", line: line)
        button.tap()
    }

    /// iOS asks once per installed app, at its first transfer.
    private func allowPhotos(picture name: String? = nil) {
        let allow = XCUIApplication(bundleIdentifier: "com.apple.springboard").buttons["Allow Full Access"]
        guard allow.waitForExistence(timeout: 60) else { return }
        if let name { picture(name, dark: false) }
        allow.tap()
    }

    /// Connecting, the first transfer, and what's remembered at the next launch.
    func test1Connect() throws {
        try control("reset")
        try control("set?new=9&online=0")
        app.launch()

        // Connect, without a camera.
        XCTAssertTrue(app.buttons["connect"].waitForExistence(timeout: 40))
        XCTAssertFalse(app.buttons["browse"].exists, "nothing to browse yet")
        picture("01 Connect")
        tap("connect")
        wait(for: "Couldn’t connect", 120)
        picture("02 Connect failed")
        tap("joinMyself")
        wait(for: "Waiting for the camera")
        picture("03 Join by hand")

        // The camera turns up by itself. Nine photos go over, to be the transferred ones.
        try control("set?online=1")
        button("selectNew", says: "Select 9 new")
        tap("selectNew")
        tap("sizeXS")
        button("transfer", says: "Transfer 9 photos")
        tap("transfer")
        allowPhotos(picture: "04 Photos question")
        wait(for: "9 photos saved", 120)
        app.terminate()

        // A new launch on the camera's Wi-Fi goes straight to the photos.
        try control("set?new=23")
        app.launch()
        button("selectNew", says: "Select 14 new")
        wait(for: "GR III, 72%")
        sleep(6) // let dates and sharper pictures arrive

        // One that was just transferred, from Photos.
        app.swipeUp()
        cell(1008).tap()
        wait(for: "Transferred, XS")
        sleep(2)
        picture("15 Transferred photo")
        tap("Back")
    }

    /// Looking around, one photo, picking many.
    func test2Photos() throws {
        try control("reset")
        try control("set?new=23")
        app.launch()
        button("selectNew", says: "Select 14 new")
        wait(for: "GR III, 72%")
        sleep(6) // let dates and sharper pictures arrive
        wait(for: "Today, 8 photos")
        picture("05 Photos")
        app.swipeUp()
        wait(for: ", 9 photos") // the oldest day, at the bottom
        sleep(2)
        picture("06 Photos, further down")
        tap("showNew")
        sleep(1)
        picture("07 Not transferred")
        tap("showTransferred")
        XCTAssertFalse(app.buttons["selectNew"].exists)
        sleep(2)
        picture("08 Transferred")
        tap("showAll")

        // One photo.
        app.swipeDown()
        cell(1021).tap()
        let photo = app.descendants(matching: .any)["openPhoto"].firstMatch
        XCTAssertTrue(photo.waitForExistence(timeout: 40))
        wait(for: "R0001021, 3 of 23")
        sleep(3)
        picture("09 One photo")
        photo.swipeLeft()
        wait(for: "R0001020, 4 of 23")
        photo.swipeRight()
        wait(for: "R0001021, 3 of 23")
        photo.doubleTap()
        sleep(1)
        picture("10 Zoomed in", dark: false)
        photo.doubleTap()
        sleep(1)
        photo.tap()
        sleep(1)
        XCTAssertFalse(app.buttons["info"].isHittable)
        picture("11 Photo only", dark: false)
        photo.tap()
        XCTAssertTrue(app.buttons["info"].waitForExistence(timeout: 40))
        sleep(1)
        tap("info")
        wait(for: "Aperture")
        sleep(1)
        picture("12 Photo info")
        tap("Close")
        sleep(1)
        tap("favourite")
        XCTAssertTrue(app.buttons["favourite"].isSelected)
        tap("skip") // goes on to the next
        wait(for: "R0001020, 4 of 23")
        tap("skip")
        wait(for: "R0001019, 5 of 23")
        tap("selectThis")
        button("transferThis", says: "Transfer 1 selected")
        tap("Back")

        // What was picked there is still picked.
        button("transfer", says: "Transfer 1 photo")
        tap("cancelSelect")
        button("selectNew", says: "Select 12 new")
        picture("13 Favourite and skipped")
        tap("filter")
        wait(for: "Only skipped, 2")
        sleep(1)
        picture("14 Sort and filter")
        app.buttons["Only skipped, 2"].tap()
        wait(for: "Only skipped photos")
        XCTAssertTrue(cell(1021).waitForExistence(timeout: 40))
        XCTAssertFalse(cell(1023).exists)
        tap("Show all")
        app.swipeUp()
        sleep(1)

        // Hold one, and keep the finger down to pick a run: 1023, 1022, then a drag along the next row.
        app.swipeDown()
        let first = cell(1023).coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        first.press(forDuration: 0.8, thenDragTo: cell(1022).coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)),
                    withVelocity: .slow, thenHoldForDuration: 0.2)
        button("transfer", says: "Transfer 2 photos")
        cell(1020).coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
            .press(forDuration: 0.02, thenDragTo: cell(1018).coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)),
                   withVelocity: .slow, thenHoldForDuration: 0.1)
        button("transfer", says: "Transfer 5 photos")
        cell(1022).tap()
        button("transfer", says: "Transfer 4 photos")
        tap("sizeFull")
        button("transfer", says: "Transfer 4 photos, 48 MB")
        picture("16 Select many")
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'day-'")).firstMatch.exists)
        app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'day-'")).firstMatch.tap()
        button("transfer", says: "Transfer 8 photos, 96 MB")
        tap("selectAll") // the 12 that aren't skipped, plus the skipped one that was picked with the day
        XCTAssertFalse(app.buttons["transfer"].label.contains(" 8 "))
        tap("cancelSelect")
    }

    /// Transferring while browsing, a dropout, the camera off.
    func test3Transfers() throws {
        try control("reset")
        try control("set?new=23&rate=600000")
        app.launch()
        button("selectNew", says: "Select 12 new")
        sleep(6)
        for number in [1023, 1022, 1019, 1018] {
            if number == 1023 { cell(number).press(forDuration: 0.8) } else { cell(number).tap() }
        }
        tap("sizeFull")
        button("transfer", says: "Transfer 4 photos, 48 MB")
        tap("transfer")
        allowPhotos()
        wait(for: "Transferring 2 of 4", 120)
        usleep(1_200_000)
        picture("20 Transferring")
        tap("hide")
        XCTAssertTrue(app.buttons["nowBar"].waitForExistence(timeout: 40))
        picture("21 Browsing meanwhile")
        app.swipeUp()
        cell(1012).tap()
        XCTAssertTrue(app.descendants(matching: .any)["openPhoto"].firstMatch.waitForExistence(timeout: 40))
        button("transferThis", says: "Transfer after this one")
        tap("Back")
        tap("tabTransfers")
        picture("22 Transfers, now")
        tap("now")
        wait(for: "4 photos saved", 180)
        sleep(1)
        picture("23 Done")
        tap("share")
        let sheet = app.otherElements["ActivityListView"]
        XCTAssertTrue(sheet.waitForExistence(timeout: 40), "the share sheet")
        picture("24 Share", dark: false)
        app.terminate()

        // The camera disappears after two of the next eight. The rest waits.
        try control("set?rate=0&dropAfter=2")
        app.launch()
        button("selectNew", says: "Select 8 new")
        tap("selectNew")
        tap("sizeXS")
        button("transfer", says: "Transfer 8 photos")
        tap("transfer")
        wait(for: "Camera disconnected", 120)
        wait(for: "2 of 8 photos saved")
        picture("25 Dropout")
        tap("reconnect")
        sleep(1)
        picture("26 Dropout, waiting for the camera")
        tap("later")
        wait(for: "Waiting for the camera")
        wait(for: "6 photos, XS")
        picture("27 Transfers, waiting")

        // Camera off: look around, and pick one more.
        tap("tabPhotos")
        wait(for: "Camera disconnected")
        app.terminate()
        app.launch()
        wait(for: "Small copies from")
        wait(for: "Camera off")
        sleep(3)
        picture("28 Camera off")
        tap("tabCamera")
        picture("29 Camera, off")
        tap("tabPhotos")
        cell(1023).tap()
        wait(for: "Transferred, Full")
        sleep(1)
        picture("30 Transferred as Full, camera off")
        tap("Back")
        tap("select")
        cell(1021).tap()
        button("transfer", says: "Transfer 1 when connected")
        tap("transfer")
        wait(for: "7 photos, XS")

        // It connects by itself, but only starts after a tap.
        tap("connectAndTransfer")
        sleep(2)
        try control("set?online=1")
        wait(for: "7 photos saved", 90)
        tap("backToPhotos")
        tap("showNew")
        button("showNew", says: "Not transferred, 0")
        XCTAssertFalse(app.buttons["selectNew"].exists)
        wait(for: "You’re up to date")
        picture("31 Nothing left")

        // Every photo went over exactly once.
        let downloads = try control("state")["downloads"] as? [String: Int] ?? [:]
        XCTAssertEqual(downloads.values.reduce(0, +), 13, "\(downloads)")
        XCTAssertTrue(downloads.values.allSatisfy { $0 == 1 }, "\(downloads)")
    }

    /// A photo that doesn't work, and the Camera page.
    func test4Trouble() throws {
        try control("reset")
        try control("set?new=23")
        app.launch()
        button("showNew", says: "Not transferred, 0")
        sleep(6) // let dates and sharper pictures arrive

        // A photo that arrives broken twice.
        try control("set?errorNext=2")
        cell(1023).press(forDuration: 0.8)
        cell(1022).tap()
        tap("transfer")
        allowPhotos()
        wait(for: "1 photo saved", 120)
        wait(for: "1 photo couldn’t be copied")
        tap("backToPhotos")
        tap("tabTransfers")
        wait(for: "Didn’t work")
        picture("32 Transfers, one failed")
        tap("retryFailed")
        wait(for: "1 photo saved", 120)
        tap("backToPhotos")

        // The Camera page.
        tap("tabCamera")
        wait(for: "Firmware")
        picture("33 Camera")
        app.swipeUp()
        picture("34 Settings")
        tap("connectionLog")
        wait(for: "password and serial number")
        picture("35 Connection log")
        tap("Done")
        app.swipeDown()
        tap("turnOff")
        wait(for: "Camera off")
        XCTAssertEqual(try control("state")["finished"] as? Bool, true)
    }

    /// Screens for trouble, an empty card and a very big one.
    func test5Edges() throws {
        try control("reset")
        try control("set?new=30")
        app.launchEnvironment["PRETEND"] = "full"
        app.launch()
        button("selectNew", says: "Select 7 new")
        tap("selectNew")
        tap("sizeFull")
        tap("transfer")
        wait(for: "Your iPhone is full", 120)
        wait(for: "2 of 7 photos saved")
        picture("40 iPhone full")
        tap("later")
        wait(for: "Ready to transfer")
        tap("removeWaiting")
        app.terminate()

        app.launchEnvironment["PRETEND"] = "denied"
        app.launch()
        wait(for: "can’t save to Photos")
        picture("41 No access to Photos")
        app.terminate()
        app.launchEnvironment["PRETEND"] = nil

        try control("set?new=0")
        app.launch()
        wait(for: "No JPEGs on the camera")
        picture("42 No photos")
        app.terminate()

        try control("set?new=3000&perDay=150")
        app.launch()
        button("showAll", says: "All, 3,000", 90)
        sleep(5)
        for _ in 0..<6 { app.swipeUp(velocity: .fast) }
        sleep(4)
        picture("43 A big card")
        tap("selectNew")
        XCTAssertTrue(app.buttons["transfer"].waitForExistence(timeout: 40))
        tap("cancelSelect")
        tap("filter")
        app.buttons["Oldest first"].tap()
        sleep(2)
        picture("44 Oldest first", dark: false)
    }
}
