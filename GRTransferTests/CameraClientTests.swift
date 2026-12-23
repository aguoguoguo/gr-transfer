import Foundation
import XCTest
@testable import GRTransfer

private let stubJPEG = Data([0xFF, 0xD8, 0xFF, 0xE0, 0x00, 0x10, 0x4A, 0x46, 0x49, 0x46, 0x00, 0xFF, 0xD9])

private func stubResponse(_ url: URL, status: Int = 200, headers: [String: String] = [:]) -> HTTPURLResponse {
    HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers)!
}

private func stubJSON(_ object: Any) -> Data {
    try! JSONSerialization.data(withJSONObject: object)
}

private func queryValue(_ url: URL, name: String) -> String? {
    URLComponents(url: url, resolvingAgainstBaseURL: false)?
        .queryItems?
        .first(where: { $0.name == name })?.value
}

private func makeTempDirectory() -> URL {
    let url = FileManager.default.temporaryDirectory
        .appendingPathComponent("CameraClientTests-\(UUID().uuidString)", isDirectory: true)
    try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

private final class StubURLProtocol: URLProtocol {
    typealias Handler = (URLRequest) throws -> (HTTPURLResponse, Data)

    struct Snapshot {
        let maxActive: Int
        let started: Int
        let urls: [URL]
    }

    private static let lock = NSLock()
    private static var _handler: Handler?
    private static var _delay: TimeInterval = 0
    private static var _active = 0
    private static var _maxActive = 0
    private static var _started = 0
    private static var _urls: [URL] = []

    static func reset() {
        lock.lock()
        _handler = nil
        _delay = 0
        _active = 0
        _maxActive = 0
        _started = 0
        _urls = []
        lock.unlock()
    }

    static func setHandler(delay: TimeInterval = 0, _ handler: @escaping Handler) {
        lock.lock()
        _handler = handler
        _delay = delay
        _active = 0
        _maxActive = 0
        _started = 0
        _urls = []
        lock.unlock()
    }

    static var snapshot: Snapshot {
        lock.lock()
        defer { lock.unlock() }
        return Snapshot(maxActive: _maxActive, started: _started, urls: _urls)
    }

    private static func begin(_ request: URLRequest) -> (Handler?, TimeInterval) {
        lock.lock()
        _active += 1
        if _active > _maxActive { _maxActive = _active }
        _started += 1
        if let url = request.url { _urls.append(url) }
        let handler = _handler
        let delay = _delay
        lock.unlock()
        return (handler, delay)
    }

    private static func finish() {
        lock.lock()
        _active -= 1
        lock.unlock()
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let (handler, delay) = Self.begin(request)
        guard let handler = handler else {
            Self.finish()
            client?.urlProtocol(self, didFailWithError: URLError(.cannotConnectToHost))
            return
        }
        DispatchQueue.global().asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self = self else { return }
            do {
                let (response, data) = try handler(self.request)
                Self.finish()
                self.client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
                self.client?.urlProtocol(self, didLoad: data)
                self.client?.urlProtocolDidFinishLoading(self)
            } catch {
                Self.finish()
                self.client?.urlProtocol(self, didFailWithError: error)
            }
        }
    }

    override func stopLoading() {}
}

final class CameraClientTests: XCTestCase {
    private let base = URL(string: "http://192.168.0.1/v1")!
    private let photo = CameraPhoto(folder: "100RICOH", file: "R0001234.JPG")

    override func setUp() {
        super.setUp()
        StubURLProtocol.reset()
    }

    override func tearDown() {
        StubURLProtocol.reset()
        super.tearDown()
    }

    private func makeClient() -> CameraClient {
        CameraClient(base: base, protocolClasses: [StubURLProtocol.self])
    }

    func testPhotosParsesAndSortsNewestFirst() async throws {
        StubURLProtocol.setHandler { request in
            let body = stubJSON([
                "errCode": 200,
                "dirs": [
                    ["name": "100RICOH", "files": ["R0000001.JPG", "R0000002.JPG"]],
                    ["name": "101RICOH", "files": ["R0000010.JPEG", "R0000009.jpg"]]
                ]
            ])
            return (stubResponse(request.url!), body)
        }
        let photos = try await makeClient().photos()
        XCTAssertEqual(photos.map(\.id), [
            "101RICOH/R0000010.JPEG",
            "101RICOH/R0000009.jpg",
            "100RICOH/R0000002.JPG",
            "100RICOH/R0000001.JPG"
        ])
    }

    func testPhotosDropsNonJPEGFiles() async throws {
        StubURLProtocol.setHandler { request in
            let body = stubJSON([
                "dirs": [
                    ["name": "100RICOH", "files": [
                        "R0000001.JPG",
                        "R0000001.DNG",
                        "R0000002.MOV",
                        "R0000003.jpeg",
                        "R0000004.txt"
                    ]]
                ]
            ])
            return (stubResponse(request.url!), body)
        }
        let photos = try await makeClient().photos()
        XCTAssertEqual(photos.map(\.file), ["R0000003.jpeg", "R0000001.JPG"])
    }

    func testPhotosPaginatesAtThreeThousandFiles() async throws {
        let firstPageFiles = (0..<3000).map { String(format: "R%07d.JPG", $0) }
        let secondPageFiles = ["R0003000.JPG", "R0003001.JPG", "R0003001.DNG"]
        StubURLProtocol.setHandler { request in
            let after = queryValue(request.url!, name: "after")
            let files = after == nil ? firstPageFiles : secondPageFiles
            let body = stubJSON([
                "errCode": 200,
                "dirs": [["name": "100RICOH", "files": files]]
            ])
            return (stubResponse(request.url!), body)
        }
        let photos = try await makeClient().photos()
        XCTAssertEqual(photos.count, 3002)
        XCTAssertEqual(photos.first?.file, "R0003001.JPG")
        XCTAssertEqual(photos[1].file, "R0003000.JPG")
        XCTAssertEqual(photos.last?.file, "R0000000.JPG")

        let snapshot = StubURLProtocol.snapshot
        XCTAssertEqual(snapshot.urls.count, 2)
        XCTAssertNil(queryValue(snapshot.urls[0], name: "after"))
        XCTAssertEqual(queryValue(snapshot.urls[1], name: "after"), "100RICOH/R0002999.JPG")
    }

    func testPhotosStopsWhenPagesRepeat() async throws {
        let files = (0..<3000).map { String(format: "R%07d.JPG", $0) }
        StubURLProtocol.setHandler { request in
            let body = stubJSON([
                "errCode": 200,
                "dirs": [["name": "100RICOH", "files": files]]
            ])
            return (stubResponse(request.url!), body)
        }
        let photos = try await makeClient().photos()
        XCTAssertEqual(photos.count, 3000)
        XCTAssertLessThanOrEqual(StubURLProtocol.snapshot.urls.count, 3)
    }

    func testStatusWithRouterHTMLIsNotACamera() async throws {
        StubURLProtocol.setHandler { request in
            let body = Data("<html><body>Router login</body></html>".utf8)
            return (stubResponse(request.url!, headers: ["Content-Type": "text/html"]), body)
        }
        do {
            _ = try await makeClient().status(timeout: 2)
            XCTFail("expected notACamera")
        } catch {
            XCTAssertEqual(error as? CameraError, .notACamera)
        }
    }

    func testStatusParsesDoubleBattery() async throws {
        StubURLProtocol.setHandler { request in
            let body = Data(#"{"model":"RICOH GR III","battery":87.0,"firmwareVersion":"1.81"}"#.utf8)
            return (stubResponse(request.url!), body)
        }
        let status = try await makeClient().status(timeout: 2)
        XCTAssertEqual(status, CameraStatus(model: "RICOH GR III", battery: 87, firmware: "1.81"))
        XCTAssertEqual(StubURLProtocol.snapshot.urls.first?.path, "/v1/props")
    }

    func testImageJSONErrorUnderHTTP200() async throws {
        StubURLProtocol.setHandler { request in
            let body = stubJSON(["errCode": 400, "errMsg": "busy"])
            return (stubResponse(request.url!, headers: ["Content-Type": "application/json"]), body)
        }
        do {
            _ = try await makeClient().image(photo, size: .thumb)
            XCTFail("expected refused")
        } catch {
            XCTAssertEqual(error as? CameraError, .refused(code: 400, message: "busy"))
        }
    }

    func testDownloadJSONErrorUnderHTTP200() async throws {
        let directory = makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let destination = directory.appendingPathComponent("photo.jpg")
        StubURLProtocol.setHandler { request in
            let body = stubJSON(["errCode": 503, "errMsg": "camera busy"])
            return (stubResponse(request.url!, headers: ["Content-Type": "application/json"]), body)
        }
        do {
            _ = try await makeClient().download(photo, size: .full, to: destination)
            XCTFail("expected refused")
        } catch {
            XCTAssertEqual(error as? CameraError, .refused(code: 503, message: "camera busy"))
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: destination.path))
    }

    func testDownloadWritesFileAndReplacesExisting() async throws {
        let directory = makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let destination = directory.appendingPathComponent("nested/photo.jpg")
        let first = Data([0xFF, 0xD8, 0x01, 0x02, 0xFF, 0xD9])
        let second = Data([0xFF, 0xD8, 0x03, 0x04, 0x05, 0xFF, 0xD9])

        StubURLProtocol.setHandler { request in
            (stubResponse(request.url!), first)
        }
        let firstBytes = try await makeClient().download(photo, size: .full, to: destination)
        XCTAssertEqual(firstBytes, first.count)
        XCTAssertEqual(try Data(contentsOf: destination), first)

        StubURLProtocol.setHandler { request in
            (stubResponse(request.url!), second)
        }
        let secondBytes = try await makeClient().download(photo, size: .full, to: destination)
        XCTAssertEqual(secondBytes, second.count)
        XCTAssertEqual(try Data(contentsOf: destination), second)
    }

    func testDownloadQueryForFullAndXS() async throws {
        let directory = makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        StubURLProtocol.setHandler { request in
            (stubResponse(request.url!), stubJPEG)
        }
        let client = makeClient()
        _ = try await client.download(photo, size: .full, to: directory.appendingPathComponent("full.jpg"))
        _ = try await client.download(photo, size: .xs, to: directory.appendingPathComponent("xs.jpg"))

        let urls = StubURLProtocol.snapshot.urls
        XCTAssertEqual(urls.count, 2)
        XCTAssertEqual(urls[0].path, "/v1/photos/100RICOH/R0001234.JPG")
        XCTAssertNil(urls[0].query)
        XCTAssertNil(queryValue(urls[0], name: "size"))
        XCTAssertEqual(urls[1].path, "/v1/photos/100RICOH/R0001234.JPG")
        XCTAssertEqual(queryValue(urls[1], name: "size"), "xs")
    }

    func testDownloadShortBodyThrows() async throws {
        let directory = makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let destination = directory.appendingPathComponent("short.jpg")
        StubURLProtocol.setHandler { request in
            let body = Data([0xFF, 0xD8, 0xFF])
            return (
                stubResponse(request.url!, headers: ["Content-Length": "1000"]),
                body
            )
        }
        do {
            _ = try await makeClient().download(photo, size: .full, to: destination)
            XCTFail("expected error")
        } catch {
            XCTAssertEqual(error as? CameraError, .notAnImage)
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: destination.path))
    }

    func testFiveParallelCallsNeverOverlap() async throws {
        StubURLProtocol.setHandler(delay: 0.03) { request in
            (stubResponse(request.url!), stubJPEG)
        }
        let client = makeClient()
        let photo = self.photo
        let results = try await withThrowingTaskGroup(of: Data.self) { group in
            for _ in 0..<5 {
                group.addTask {
                    try await client.image(photo, size: .thumb)
                }
            }
            var all: [Data] = []
            for try await value in group { all.append(value) }
            return all
        }
        XCTAssertEqual(results.count, 5)
        XCTAssertTrue(results.allSatisfy { $0 == stubJPEG })
        let snapshot = StubURLProtocol.snapshot
        XCTAssertEqual(snapshot.started, 5)
        XCTAssertEqual(snapshot.maxActive, 1)
    }

    func testCancelledWaiterDoesNotBlockNextCall() async throws {
        StubURLProtocol.setHandler(delay: 0.25) { request in
            (stubResponse(request.url!), stubJPEG)
        }
        let client = makeClient()
        let photo = self.photo
        let first = Task { try await client.image(photo, size: .thumb) }

        var waits = 0
        while StubURLProtocol.snapshot.started < 1 && waits < 3000 {
            try await Task.sleep(nanoseconds: 5_000_000)
            waits += 1
        }
        XCTAssertEqual(StubURLProtocol.snapshot.started, 1)

        let waiter = Task { try await client.image(photo, size: .view) }
        try await Task.sleep(nanoseconds: 30_000_000)
        waiter.cancel()
        do {
            _ = try await waiter.value
            XCTFail("cancelled waiter should throw")
        } catch {
            XCTAssertTrue(error is CancellationError, "unexpected error: \(error)")
        }

        _ = try await first.value
        let next = try await client.image(photo, size: .thumb)
        XCTAssertEqual(next, stubJPEG)
        XCTAssertEqual(StubURLProtocol.snapshot.maxActive, 1)
    }
}
