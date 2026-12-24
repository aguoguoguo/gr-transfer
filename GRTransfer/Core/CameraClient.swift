import Foundation

/// Talks to a Ricoh GR III's web interface, one request at a time.
final class CameraClient: CameraAPI, @unchecked Sendable {
    private let base: URL
    private let session: URLSession
    private let gate = RequestGate()

    private static let pathPartAllowed = CharacterSet(
        charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~"
    )
    private static let pageSize = 3000
    private static let maxPages = 500

    init(base: URL = URL(string: "http://192.168.0.1/v1")!, protocolClasses: [AnyClass]? = nil) {
        self.base = base
        let configuration = URLSessionConfiguration.ephemeral
        configuration.allowsCellularAccess = false
        configuration.allowsExpensiveNetworkAccess = true
        configuration.waitsForConnectivity = false
        configuration.connectionProxyDictionary = [:]
        configuration.httpMaximumConnectionsPerHost = 1
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        configuration.timeoutIntervalForRequest = 20
        configuration.timeoutIntervalForResource = 600
        if let protocolClasses = protocolClasses {
            configuration.protocolClasses = protocolClasses
        }
        self.session = URLSession(configuration: configuration)
    }

    // MARK: - CameraAPI

    func status(timeout: TimeInterval) async throws -> CameraStatus {
        try await gated("status") {
            let (data, http) = try await self.getData(self.makeURL(path: ["props"]), timeout: timeout)
            guard http.statusCode == 200 else { throw CameraError.notACamera }
            guard let object = Self.jsonObject(data) else { throw CameraError.notACamera }
            if let key = object["key"] as? String { AppLog.shared.hide(key) }
            if let serial = object["serialNo"] as? String { AppLog.shared.hide(serial) }
            guard let model = object["model"] as? String,
                  model.range(of: "GR", options: .caseInsensitive) != nil
                    || model.range(of: "RICOH", options: .caseInsensitive) != nil else {
                throw CameraError.notACamera
            }
            return CameraStatus(
                model: model,
                battery: Self.intValue(object["battery"]),
                firmware: (object["firmwareVersion"] ?? object["firmware"]) as? String,
                shotsLeft: Self.shotsLeft(object["storages"])
            )
        }
    }

    func photos() async throws -> [CameraPhoto] {
        try await gated("photos") {
            var photos: [CameraPhoto] = []
            var seenPhotos = Set<String>()
            var seenEntries = Set<String>()
            var after: String?
            var pages = 0

            while pages < Self.maxPages {
                pages += 1
                let query = after.map { [URLQueryItem(name: "after", value: $0)] } ?? []
                let url = self.makeURL(path: ["photos"], query: query)
                let (data, http) = try await self.getData(url)
                guard http.statusCode == 200 else { throw CameraError.http(http.statusCode) }
                guard let object = Self.jsonObject(data) else { throw CameraError.notACamera }
                try Self.checkRefused(object)

                let entries = Self.parseEntries(object)
                var addedEntry = false
                for entry in entries {
                    let entryKey = "\(entry.folder)/\(entry.file)"
                    if seenEntries.insert(entryKey).inserted { addedEntry = true }
                    guard Self.isJPEG(entry.file) else { continue }
                    let photo = CameraPhoto(folder: entry.folder, file: entry.file)
                    if seenPhotos.insert(photo.id).inserted { photos.append(photo) }
                }

                if entries.count < Self.pageSize { break }
                guard let last = entries.last else { break }
                let nextAfter = "\(last.folder)/\(last.file)"
                if !addedEntry || nextAfter == after { break }
                after = nextAfter
            }

            photos.sort(by: Self.newestFirst)
            log("photos \(photos.count) in \(pages) page(s)")
            return photos
        }
    }

    func info(_ photo: CameraPhoto) async throws -> PhotoInfo {
        try await gated("info") {
            let url = self.makeURL(path: ["photos", photo.folder, photo.file, "info"])
            let (data, http) = try await self.getData(url)
            guard http.statusCode == 200 else { throw CameraError.http(http.statusCode) }
            guard let object = Self.jsonObject(data) else { throw CameraError.notACamera }
            try Self.checkRefused(object)
            let datetime = object["datetime"] as? String
            let taken = (datetime?.isEmpty ?? true) ? nil : datetime
            return PhotoInfo(
                size: Self.intValue(object["size"]),
                taken: taken,
                orientation: Self.intValue(object["orientation"]),
                shutter: object["tv"] as? String,
                aperture: object["av"] as? String,
                iso: object["sv"] as? String,
                exposure: object["xv"] as? String,
                camera: object["cameraModel"] as? String
            )
        }
    }

    func image(_ photo: CameraPhoto, size: ImageSize) async throws -> Data {
        try await gated("image") {
            let url = self.makeURL(
                path: ["photos", photo.folder, photo.file],
                query: [URLQueryItem(name: "size", value: size.rawValue)]
            )
            let (data, http) = try await self.getData(url)
            guard http.statusCode == 200 else { throw CameraError.http(http.statusCode) }
            if Self.hasJPEGMagic(data) { return data }
            if let refused = Self.refusedError(data) { throw refused }
            throw CameraError.notAnImage
        }
    }

    func download(_ photo: CameraPhoto, size: ImageSize, to destination: URL,
                  progress: (@Sendable (Double) -> Void)? = nil) async throws -> Int {
        try await gated("download") {
            let query: [URLQueryItem] = size == .xs ? [URLQueryItem(name: "size", value: "xs")] : []
            let url = self.makeURL(path: ["photos", photo.folder, photo.file], query: query)
            let started = Date()
            let request = self.makeRequest(url)
            let (tempURL, response) = try await self.session.download(
                for: request, delegate: progress.map(DownloadWatcher.init))

            do {
                guard let http = response as? HTTPURLResponse else { throw CameraError.notACamera }
                guard http.statusCode == 200 else { throw CameraError.http(http.statusCode) }
                let fileSize = try Self.fileSize(tempURL)
                if let header = http.value(forHTTPHeaderField: "Content-Length"),
                   let expected = Int64(header), expected > 0, expected != fileSize {
                    throw CameraError.notAnImage
                }
                try Self.validateJPEGFile(tempURL)
                try Self.moveReplacing(tempURL, to: destination)
                let elapsed = Date().timeIntervalSince(started)
                log("download \(photo.id) \(size.rawValue) \(fileSize) bytes \(String(format: "%.2f", elapsed))s")
                return Int(fileSize)
            } catch {
                try? FileManager.default.removeItem(at: tempURL)
                throw error
            }
        }
    }

    func powerOff() async throws {
        try await gated("powerOff") {
            let url = self.makeURL(path: ["device", "finish"])
            var request = self.makeRequest(url, method: "POST", timeout: 5)
            request.httpBody = Data()

            let result: (Data, URLResponse)
            do {
                result = try await self.session.data(for: request)
            } catch {
                if let urlError = error as? URLError, Self.isDroppedConnection(urlError.code) {
                    return
                }
                throw error
            }
            guard let http = result.1 as? HTTPURLResponse else { return }
            guard http.statusCode == 200 else { throw CameraError.http(http.statusCode) }
        }
    }

    // MARK: - Requests

    private func getData(_ url: URL, timeout: TimeInterval? = nil) async throws -> (Data, HTTPURLResponse) {
        let request = makeRequest(url, timeout: timeout)
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw CameraError.notACamera }
        return (data, http)
    }

    private func makeRequest(_ url: URL, method: String = "GET", timeout: TimeInterval? = nil) -> URLRequest {
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.setValue("close", forHTTPHeaderField: "Connection")
        if let timeout = timeout {
            request.timeoutInterval = timeout
        }
        return request
    }

    private func makeURL(path parts: [String], query: [URLQueryItem] = []) -> URL {
        var text = base.absoluteString
        while text.hasSuffix("/") { text.removeLast() }
        for part in parts {
            let encoded = part.addingPercentEncoding(withAllowedCharacters: Self.pathPartAllowed) ?? part
            text += "/" + encoded
        }
        if !query.isEmpty {
            var components = URLComponents(string: text)
            components?.queryItems = query
            if let url = components?.url { return url }
        }
        return URL(string: text)!
    }

    // MARK: - Gate

    private func gated<T>(_ action: String, _ operation: @Sendable () async throws -> T) async throws -> T {
        try await gate.enter()
        do {
            try Task.checkCancellation()
            let value = try await operation()
            await gate.leave()
            return value
        } catch {
            await gate.leave()
            if !Task.isCancelled { log("\(action) error: \(Self.describe(error))") }
            throw error
        }
    }

    // MARK: - Parsing

    private static func jsonObject(_ data: Data) -> [String: Any]? {
        guard let value = try? JSONSerialization.jsonObject(with: data) else { return nil }
        return value as? [String: Any]
    }

    private static func intValue(_ value: Any?) -> Int? {
        guard let value = value else { return nil }
        if let number = value as? NSNumber { return number.intValue }
        if let int = value as? Int { return int }
        if let double = value as? Double { return Int(double) }
        return nil
    }

    /// New photos go to the card when there is one, otherwise to the camera's own memory.
    private static func shotsLeft(_ value: Any?) -> Int? {
        guard let storages = value as? [[String: Any]] else { return nil }
        let ready = storages.filter { ($0["equipped"] as? Bool) != false && ($0["available"] as? Bool) != false }
        let card = ready.first { ($0["name"] as? String)?.hasPrefix("sd") == true }
        return intValue((card ?? ready.first)?["remain"])
    }

    private static func checkRefused(_ object: [String: Any]) throws {
        guard let raw = object["errCode"], let code = intValue(raw), code != 200 else { return }
        let message = (object["errMsg"] as? String) ?? ""
        throw CameraError.refused(code: code, message: message)
    }

    private static func refusedError(_ data: Data) -> CameraError? {
        guard let object = jsonObject(data),
              let raw = object["errCode"],
              let code = intValue(raw),
              code != 200 else { return nil }
        let message = (object["errMsg"] as? String) ?? ""
        return .refused(code: code, message: message)
    }

    private static func parseEntries(_ object: [String: Any]) -> [(folder: String, file: String)] {
        guard let dirs = object["dirs"] as? [[String: Any]] else { return [] }
        var entries: [(folder: String, file: String)] = []
        for dir in dirs {
            guard let folder = dir["name"] as? String,
                  let files = dir["files"] as? [String] else { continue }
            for file in files {
                entries.append((folder: folder, file: file))
            }
        }
        return entries
    }

    private static func isJPEG(_ file: String) -> Bool {
        let lower = file.lowercased()
        return lower.hasSuffix(".jpg") || lower.hasSuffix(".jpeg")
    }

    private static func folderNumber(_ folder: String) -> Int {
        var digits = ""
        for character in folder {
            guard character.isASCII, character.isNumber else { break }
            digits.append(character)
        }
        return Int(digits) ?? 0
    }

    private static func newestFirst(_ a: CameraPhoto, _ b: CameraPhoto) -> Bool {
        let an = folderNumber(a.folder)
        let bn = folderNumber(b.folder)
        if an != bn { return an > bn }
        if a.folder != b.folder { return a.folder > b.folder }
        return a.file > b.file
    }

    // MARK: - Files and images

    private static func hasJPEGMagic(_ data: Data) -> Bool {
        data.count >= 2 && data[data.startIndex] == 0xFF && data[data.startIndex + 1] == 0xD8
    }

    private static func fileSize(_ url: URL) throws -> Int64 {
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        return (attributes[.size] as? NSNumber)?.int64Value ?? 0
    }

    private static func validateJPEGFile(_ url: URL) throws {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        let magic = try handle.read(upToCount: 2) ?? Data()
        if hasJPEGMagic(magic) { return }
        try handle.seek(toOffset: 0)
        let prefix = try handle.read(upToCount: 4096) ?? Data()
        if let refused = refusedError(prefix) { throw refused }
        throw CameraError.notAnImage
    }

    private static func moveReplacing(_ source: URL, to destination: URL) throws {
        let manager = FileManager.default
        try manager.createDirectory(
            at: destination.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        if manager.fileExists(atPath: destination.path) {
            try manager.removeItem(at: destination)
        }
        try manager.moveItem(at: source, to: destination)
    }

    private static func isDroppedConnection(_ code: URLError.Code) -> Bool {
        switch code {
        case .networkConnectionLost, .timedOut, .cannotConnectToHost, .badServerResponse:
            return true
        default:
            return false
        }
    }

    // MARK: - Errors

    private static func describe(_ error: Error) -> String {
        if let cameraError = error as? CameraError {
            switch cameraError {
            case .notACamera:
                return "not a camera"
            case .http(let code):
                return "http \(code)"
            case .refused(let code, let message):
                return "refused \(code) \(message)"
            case .notAnImage:
                return "not an image"
            }
        }
        if let urlError = error as? URLError {
            return "url \(urlError.code.rawValue) \(urlError.localizedDescription)"
        }
        if error is CancellationError { return "cancelled" }
        return String(describing: error)
    }
}

/// Reports how much of a download has arrived. The async download call doesn't pass on the usual
/// progress messages, so this watches the task itself.
private final class DownloadWatcher: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    private let report: @Sendable (Double) -> Void
    private var watching: NSKeyValueObservation?

    init(report: @escaping @Sendable (Double) -> Void) { self.report = report }

    func urlSession(_ session: URLSession, didCreateTask task: URLSessionTask) {
        let report = report
        watching = task.progress.observe(\.fractionCompleted) { progress, _ in report(progress.fractionCompleted) }
    }
}

/// One-request-at-a-time FIFO gate. Cancelling a waiter removes it without losing the gate.
private actor RequestGate {
    private struct Waiter {
        let id: UUID
        let continuation: CheckedContinuation<Void, Error>
    }

    private var busy = false
    private var waiters: [Waiter] = []

    func enter() async throws {
        try Task.checkCancellation()
        if !busy {
            busy = true
            return
        }
        let id = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                if Task.isCancelled {
                    continuation.resume(throwing: CancellationError())
                } else {
                    waiters.append(Waiter(id: id, continuation: continuation))
                }
            }
        } onCancel: {
            Task { await self.cancel(id) }
        }
    }

    private func cancel(_ id: UUID) {
        guard let index = waiters.firstIndex(where: { $0.id == id }) else { return }
        let waiter = waiters.remove(at: index)
        waiter.continuation.resume(throwing: CancellationError())
    }

    func leave() {
        guard !waiters.isEmpty else {
            busy = false
            return
        }
        let next = waiters.removeFirst()
        next.continuation.resume()
    }
}
