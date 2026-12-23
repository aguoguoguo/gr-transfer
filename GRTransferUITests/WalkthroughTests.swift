import XCTest

/// Uses the app like Austin would, against `Tools/fake_camera.py`, and takes a picture of every screen.
final class WalkthroughTests: XCTestCase {
    private let app = XCUIApplication()

    override func setUp() async throws { continueAfterFailure = false }

    @discardableResult
    private func control(_ command: String) throws -> [String: Any] {
        let data = try Data(contentsOf: URL(string: "http://127.0.0.1:8099/\(command)")!)
        return try JSONSerialization.jsonObject(with: data) as? [String: Any] ?? [:]
    }

    private func picture(_ name: String) {
        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }

    private func wait(for text: String, _ seconds: TimeInterval = 20, line: UInt = #line) {
        let found = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", text)).firstMatch
        XCTAssertTrue(found.waitForExistence(timeout: seconds), "no “\(text)”", line: line)
    }

    private func cell(_ number: Int) -> XCUIElement {
        app.descendants(matching: .any).matching(NSPredicate(format: "identifier ENDSWITH %@", "/R000\(number).JPG")).firstMatch
    }

    private func transferLabel(_ expected: String, line: UInt = #line) {
        let button = app.buttons["transfer"]
        let match = expectation(for: NSPredicate(format: "label == %@", expected), evaluatedWith: button)
        XCTAssertEqual(XCTWaiter.wait(for: [match], timeout: 15), .completed, "button says “\(button.label)”", line: line)
    }

    func testEveryScreen() throws {
        try control("reset")
        try control("set?new=9&online=0")
        app.launch()

        // Connect, without a camera.
        XCTAssertTrue(app.buttons["connect"].waitForExistence(timeout: 20))
        picture("01 Connect")
        app.buttons["connect"].tap()
        wait(for: "Couldn’t connect", 40)
        picture("02 Connect failed")
        app.buttons["joinMyself"].tap()
        wait(for: "Join the camera’s Wi-Fi")
        picture("03 Join by hand")
        app.buttons["connectionLog"].tap()
        wait(for: "Wi-Fi password and serial number")
        picture("04 Connection log")
        app.buttons["Done"].tap()

        // The camera turns up by itself. Nine photos go over, to be the "already transferred" ones.
        try control("set?online=1")
        wait(for: "9 on your GR III")
        app.buttons["sizeXS"].tap()
        app.buttons["selectAll"].tap()
        transferLabel("Transfer 9 photos")
        app.buttons["transfer"].tap()
        let allow = XCUIApplication(bundleIdentifier: "com.apple.springboard").buttons["Allow Full Access"]
        if allow.waitForExistence(timeout: 10) {
            picture("04b Photos question")
            allow.tap()
        }
        wait(for: "9 photos saved", 60)
        app.terminate()

        // A new launch on the camera's Wi-Fi goes straight to the photos.
        try control("set?new=23")
        app.launch()
        wait(for: "14 on your GR III")
        sleep(6) // let the sharper pictures arrive
        cell(1023).tap()
        transferLabel("Transfer 1 photo")
        // Drag sideways along the second row: 1020, 1019, 1018.
        let from = cell(1020).coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        let to = cell(1018).coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        from.press(forDuration: 0.02, thenDragTo: to, withVelocity: .slow, thenHoldForDuration: 0.1)
        transferLabel("Transfer 4 photos")
        picture("05 Pick")

        // Full size shows the real total, XS shows none.
        app.buttons["sizeFull"].tap()
        transferLabel("Transfer 4 photos, 48 MB")
        picture("06 Pick, full size")

        // Hold to view.
        cell(1022).press(forDuration: 0.8)
        XCTAssertTrue(app.descendants(matching: .any)["preview"].waitForExistence(timeout: 5))
        sleep(2)
        picture("07 Hold to view")
        app.buttons["Close"].tap()
        transferLabel("Transfer 4 photos, 48 MB")

        // Scrolling still works, and the transferred ones are marked below.
        app.swipeUp()
        let heading = app.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH %@", "Already transferred, 9 photos")).firstMatch
        XCTAssertTrue(heading.waitForExistence(timeout: 5))
        picture("08 Already transferred")
        transferLabel("Transfer 4 photos, 48 MB")

        // The size is remembered.
        app.terminate()
        app.launch()
        wait(for: "14 on your GR III")
        XCTAssertTrue(app.buttons["sizeFull"].isSelected)
        app.buttons["sizeXS"].tap()
        for number in [1023, 1021, 1020, 1019] { cell(number).tap() }
        transferLabel("Transfer 4 photos")
        try control("set?delay=2")
        app.buttons["transfer"].tap()
        wait(for: "Transferring 3 of 4", 30)
        picture("09 Transfer")
        wait(for: "4 photos saved", 60)
        picture("10 Done")
        app.buttons["backToPhotos"].tap()
        wait(for: "10 on your GR III")

        // The camera disappears after four of the last ten.
        try control("set?delay=0&dropAfter=4")
        app.buttons["selectAll"].tap()
        transferLabel("Transfer 10 photos")
        app.buttons["transfer"].tap()
        wait(for: "Camera disconnected", 60)
        wait(for: "4 of 10 photos saved")
        picture("11 Dropout")
        app.buttons["reconnect"].tap()
        sleep(1)
        picture("12 Dropout, waiting for the camera")
        try control("set?online=1")
        wait(for: "10 photos saved", 60)
        picture("13 Done after dropout")

        // Every photo went over exactly once.
        let downloads = try control("state")["downloads"] as? [String: Int] ?? [:]
        XCTAssertEqual(downloads.count, 23)
        XCTAssertTrue(downloads.values.allSatisfy { $0 == 1 }, "\(downloads)")

        app.buttons["backToPhotos"].tap()
        wait(for: "Nothing new on your GR III")
        picture("14 Nothing new")
        XCTAssertFalse(app.buttons["selectAll"].exists)
        cell(1023).tap()
        app.buttons["transfer"].tap()
        wait(for: "1 photo saved", 30)
        app.buttons["turnOff"].tap()
        XCTAssertTrue(app.buttons["connect"].waitForExistence(timeout: 10))
        XCTAssertEqual(try control("state")["finished"] as? Bool, true)
    }
}
