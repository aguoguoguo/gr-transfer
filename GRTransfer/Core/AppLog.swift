import Foundation

/// The connection log Austin can share after a test with the real camera.
/// Never pass it a Wi-Fi password or serial number. Values handed to `hide` are also blanked out,
/// as is the camera-specific part of names like GR_12AB34.
final class AppLog: @unchecked Sendable {
    static let shared = AppLog(file: URL.cachesDirectory.appending(path: "connection-log.txt"))

    private let file: URL
    private let queue = DispatchQueue(label: "AppLog")
    private var lines: [String] = []
    private var secrets: Set<String> = []
    private var last = ""
    private var repeats = 0
    private let limit = 1500

    init(file: URL) {
        self.file = file
        let old = (try? String(contentsOf: file, encoding: .utf8)) ?? ""
        lines = old.split(separator: "\n").suffix(limit).map(String.init)
    }

    func hide(_ secret: String) {
        guard secret.count >= 4 else { return }
        queue.sync { _ = secrets.insert(secret) }
    }

    func add(_ message: String) {
        let stamp = Self.stamp.string(from: Date())
        queue.async { [self] in
            let message = clean(message)
            // The app asks for the camera every second or two while it waits. One line is enough.
            if message == last, !lines.isEmpty {
                repeats += 1
                if repeats > 1 { lines.removeLast() }
                lines.append("\(stamp)  (same again, \(repeats) times)")
            } else {
                last = message
                repeats = 0
                lines.append("\(stamp)  \(message)")
            }
            if lines.count > limit + 200 { lines.removeFirst(lines.count - limit) }
            try? Data((lines.joined(separator: "\n") + "\n").utf8).write(to: file, options: .atomic)
        }
    }

    var text: String { queue.sync { lines.joined(separator: "\n") } }

    /// The log file on disk, up to date, for the share sheet.
    var shareURL: URL { queue.sync { file } }

    private func clean(_ message: String) -> String {
        var out = message.replacingOccurrences(of: "\n", with: " ")
        for secret in secrets { out = out.replacingOccurrences(of: secret, with: "[hidden]") }
        return out.replacingOccurrences(of: #"GR_[0-9A-Za-z]{4,}"#, with: "GR_[hidden]", options: .regularExpression)
    }

    private static let stamp: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "MM-dd HH:mm:ss.SSS"
        return f
    }()
}

func log(_ message: String) { AppLog.shared.add(message) }
