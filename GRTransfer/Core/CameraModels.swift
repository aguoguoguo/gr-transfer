import Foundation

/// One JPEG on the camera. `id` ("100RICOH/R0001234.JPG") is how the camera addresses it.
struct CameraPhoto: Identifiable, Hashable, Sendable {
    let folder: String
    let file: String

    var id: String { "\(folder)/\(file)" }
    /// File name without its extension, for labels.
    var name: String { (file as NSString).deletingPathExtension }
}

/// What `/photos/{folder}/{file}/info` says about a photo. Anything the camera leaves out is nil.
struct PhotoInfo: Equatable, Sendable {
    /// Bytes of the full-size file.
    var size: Int?
    /// Capture time as the camera writes it, "2026-12-24T09:41:00". Compared, never parsed.
    var taken: String?
    /// EXIF orientation, 1...8. The camera's small images are stored unrotated.
    var orientation: Int?
}

struct CameraStatus: Equatable, Sendable {
    var model: String
    /// Percent.
    var battery: Int?
    var firmware: String?
}

/// The sizes the camera can send. `full` is the original file (no `size` query).
enum ImageSize: String, Sendable {
    case thumb, view, xs, full
}

/// What Austin picks next to the Transfer button.
enum TransferSize: String, CaseIterable, Sendable {
    case xs = "XS"
    case full = "Full"

    var pixels: String { self == .xs ? "1920 × 1280" : "6000 × 4000" }
    var imageSize: ImageSize { self == .xs ? .xs : .full }
}

enum CameraError: Error, Equatable {
    /// Something answered, but it isn't a Ricoh camera (a home router can have the same address).
    case notACamera
    case http(Int)
    /// The camera answered with its own error, sometimes under HTTP 200.
    case refused(code: Int, message: String)
    /// The body isn't a complete JPEG.
    case notAnImage
}

/// Everything the app asks of the camera. `CameraClient` is the real one, tests use fakes.
protocol CameraAPI: AnyObject, Sendable {
    /// Reads `/props`. Throws `.notACamera` if the answer isn't from a Ricoh GR.
    func status(timeout: TimeInterval) async throws -> CameraStatus
    /// Every JPEG on the camera, newest first.
    func photos() async throws -> [CameraPhoto]
    func info(_ photo: CameraPhoto) async throws -> PhotoInfo
    /// A small image (`thumb` or `view`) in memory.
    func image(_ photo: CameraPhoto, size: ImageSize) async throws -> Data
    /// Streams a photo to `destination`, replacing any file there. Returns its size in bytes.
    func download(_ photo: CameraPhoto, size: ImageSize, to destination: URL) async throws -> Int
    func powerOff() async throws
}
