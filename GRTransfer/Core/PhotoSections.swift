import Foundation

/// The photos of one day in the grid. `id` is "2026-12-24", or "" while the camera hasn't given a date yet.
struct PhotoSection: Identifiable, Equatable, Sendable {
    let id: String
    var photos: [CameraPhoto]

    /// Groups photos by the day they were taken. `photos` come in the order to show them in.
    static func make(_ photos: [CameraPhoto], oldestFirst: Bool, day: (CameraPhoto) -> String?) -> [PhotoSection] {
        var days = photos.map(day)
        // Dates arrive one photo at a time. Between two photos of the same day, there's no need to wait.
        var last = -1
        for index in days.indices where days[index] != nil {
            if last >= 0, last + 1 < index, days[last] == days[index] {
                for gap in (last + 1)..<index { days[gap] = days[index] }
            }
            last = index
        }
        var groups: [String: [CameraPhoto]] = [:]
        for (photo, day) in zip(photos, days) { groups[day ?? "", default: []].append(photo) }
        let known = groups.keys.filter { !$0.isEmpty }.sorted { oldestFirst ? $0 < $1 : $0 > $1 }
        return (known + (groups[""] == nil ? [] : [""])).map { PhotoSection(id: $0, photos: groups[$0]!) }
    }

    /// "Today", "Yesterday", "Saturday 19 December". Other years get the year too.
    func title(now: Date = .now) -> String { CameraDate.day(id, now: now) ?? "Reading dates…" }
}

/// The camera's clock has no time zone, so its times are shown exactly as it writes them.
enum CameraDate {
    private static let days: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }()

    /// "2026-12-24" from "2026-12-24T09:41:00".
    static func dayID(_ taken: String?) -> String? {
        guard let taken, taken.count >= 10, date(String(taken.prefix(10))) != nil else { return nil }
        return String(taken.prefix(10))
    }

    /// "09:41" or "9:41 AM" from "2026-12-24T09:41:00", as the iPhone is set.
    static func time(_ taken: String?, locale: Locale = .current) -> String? {
        guard let taken, taken.count >= 16 else { return nil }
        let parts = taken.dropFirst(11).prefix(5).split(separator: ":").compactMap { Int($0) }
        guard parts.count == 2, let date = days.date(from: DateComponents(year: 2026, hour: parts[0], minute: parts[1])) else { return nil }
        var style = Date.FormatStyle(date: .omitted, time: .shortened, locale: locale)
        style.timeZone = days.timeZone
        return date.formatted(style)
    }

    static func day(_ id: String, short: Bool = false, now: Date = .now) -> String? {
        guard let date = date(id) else { return nil }
        let local = Calendar.current.dateComponents([.year, .month, .day], from: now)
        guard let today = days.date(from: local) else { return nil }
        switch days.dateComponents([.day], from: date, to: today).day {
        case 0: return "Today"
        case 1: return "Yesterday"
        default: break
        }
        let formatter = DateFormatter()
        formatter.calendar = days
        formatter.timeZone = days.timeZone
        formatter.locale = Locale(identifier: "en_GB")
        let sameYear = days.component(.year, from: date) == local.year
        formatter.dateFormat = (short ? "d MMM" : "EEEE d MMMM") + (sameYear ? "" : " yyyy")
        return formatter.string(from: date)
    }

    private static func date(_ id: String) -> Date? {
        let parts = id.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3, (1980...2200).contains(parts[0]), (1...12).contains(parts[1]), (1...31).contains(parts[2]) else { return nil }
        return days.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2]))
    }
}

/// The camera's exposure numbers in the way photographers write them.
extension PhotoInfo {
    /// The camera writes 1/250 s as "1.250" and 2 s as "2.1".
    var shutterText: String? {
        guard let shutter, !shutter.isEmpty else { return nil }
        let parts = shutter.split(whereSeparator: { $0 == "." || $0 == "/" }).compactMap { Double($0) }
        guard parts.count == 2, parts[0] > 0, parts[1] > 0 else { return shutter }
        if parts[0] == 1, parts[1] > 1 { return "1/\(Int(parts[1]))" }
        return "\(Self.short(parts[0] / parts[1])) s"
    }
    var apertureText: String? {
        guard let aperture, !aperture.isEmpty else { return nil }
        return "f/" + (Double(aperture).map(Self.short) ?? aperture)
    }
    var isoText: String? { iso.flatMap { $0.isEmpty ? nil : $0 } }
    var exposureText: String? {
        guard let exposure, let value = Double(exposure) else { return nil }
        if value == 0 { return "0.0" }
        return (value < 0 ? "\u{2212}" : "+") + String(format: "%.1f", abs(value))
    }

    private static func short(_ value: Double) -> String {
        let one = (value * 10).rounded() / 10
        return one == one.rounded() ? "\(Int(one))" : "\(one)"
    }
}
