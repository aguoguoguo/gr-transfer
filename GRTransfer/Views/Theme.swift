import SwiftUI
import UIKit

/// The colours of `mocks/v2.html`, light and dark.
enum Theme {
    static let bg = Color(uiColor: .themeBg)
    static let ink = Color(uiColor: .themeInk)
    static let soft = Color(uiColor: .themeSoft)
    static let accent = Color(uiColor: .themeAccent)
    /// Text buttons.
    static let link = Color(uiColor: .themeLink)
    /// Quiet buttons, progress bars and empty photo squares.
    static let fill = Color(uiColor: .themeFill)
    /// The chosen part of a segmented control.
    static let on = Color(uiColor: dynamic(0xFFFFFF, 0x5B5B61))
    static let line = Color(uiColor: dynamic(0xD8D8DC, 0x333338))
    static let card = Color(uiColor: dynamic(0xF3F3F6, 0x1A1A1D))
    static let good = Color(uiColor: dynamic(0x1F8A3B, 0x4CCB6B))
    static let off = Color(uiColor: dynamic(0x8E8E93, 0x8E8E93))
}

private func dynamic(_ light: UInt32, _ dark: UInt32) -> UIColor {
    UIColor { UIColor(hex: $0.userInterfaceStyle == .dark ? dark : light) }
}

extension UIColor {
    static let themeBg = dynamic(0xFFFFFF, 0x000000)
    static let themeInk = dynamic(0x000000, 0xFFFFFF)
    static let themeSoft = dynamic(0x6A6A70, 0xA0A0A8)
    static let themeAccent = dynamic(0x007AFF, 0x0A84FF)
    static let themeLink = dynamic(0x0068D9, 0x4AA8FF)
    static let themeFill = dynamic(0xE9E9EE, 0x2A2A2E)
    static let themeSelected = dynamic(0xD9EAFF, 0x12365C)

    convenience init(hex: UInt32) {
        self.init(red: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255, blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
    }
}

// MARK: Buttons

/// The one main action of a screen. `quiet` is the grey version.
struct PrimaryButton: ButtonStyle {
    var quiet = false
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 17, weight: .semibold)).foregroundStyle(quiet ? Theme.ink : .white)
            .multilineTextAlignment(.center).minimumScaleFactor(0.8)
            .padding(.horizontal, 10).frame(maxWidth: .infinity, minHeight: 52)
            .background(quiet ? Theme.fill : Theme.accent, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .opacity(enabled ? (configuration.isPressed ? 0.8 : 1) : 0.35)
    }
}

struct LinkButton: ButtonStyle {
    var size: CGFloat = 16
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: size)).foregroundStyle(Theme.link)
            .minimumScaleFactor(0.8).padding(.horizontal, 12)
            .frame(minHeight: 44).contentShape(Rectangle())
            .opacity(configuration.isPressed ? 0.55 : 1)
    }
}

/// The grey rounded button at the top of a screen ("Select"). Blue when `on`.
struct CapsuleButton: ButtonStyle {
    var on = false
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 15, weight: .semibold)).foregroundStyle(on ? .white : Theme.ink).lineLimit(1)
            .padding(.horizontal, 16).frame(minHeight: 44)
            .background(on ? Theme.accent : Theme.fill, in: Capsule())
            .opacity(configuration.isPressed ? 0.6 : 1)
    }
}

/// A round 44 pt button with a symbol.
struct RoundButton: View {
    let symbol: String
    let label: String
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 17, weight: .medium)).foregroundStyle(Theme.ink)
                .frame(width: 44, height: 44).background(Theme.fill, in: Circle())
        }.buttonStyle(.plain).accessibilityLabel(label)
    }
}

// MARK: Pieces

/// "Turn on your GR III" and the like.
struct BigTitle: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View {
        Text(text.keepingWiFi).font(.system(size: 26, weight: .bold)).tracking(-0.3).foregroundStyle(Theme.ink)
            .fixedSize(horizontal: false, vertical: true).accessibilityAddTraits(.isHeader)
    }
}

struct SoftText: View {
    let text: String
    var size: CGFloat = 16
    init(_ text: String, size: CGFloat = 16) { self.text = text; self.size = size }
    var body: some View {
        Text(text.keepingWiFi).font(.system(size: size)).foregroundStyle(Theme.soft).lineSpacing(2)
            .fixedSize(horizontal: false, vertical: true)
    }
}

struct ProgressLine: View {
    let value: Double
    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(Theme.fill)
                Capsule().fill(Theme.accent).frame(width: max(0, min(1, value)) * geo.size.width)
            }
        }.frame(height: 6).animation(.linear(duration: 0.2), value: value)
    }
}

/// A photo from the grid, filling whatever space it gets.
struct Thumbnail: View {
    let model: AppModel
    let id: String
    var body: some View {
        let _ = model.loader.version // redraw when the picture arrives
        Theme.fill.overlay {
            if let image = model.loader.image(id) { Image(uiImage: image).resizable().scaledToFill() }
        }.clipped()
    }
}

/// XS or Full, with their pixels.
struct SizePicker: View {
    @Binding var selection: TransferSize

    var body: some View {
        HStack(spacing: 0) { segment(.xs); segment(.full) }
            .padding(3).background(Theme.fill, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
    }

    private func segment(_ size: TransferSize) -> some View {
        let on = selection == size
        return Button { selection = size } label: {
            VStack(spacing: 1) {
                Text(size.rawValue).font(.system(size: 14, weight: on ? .semibold : .regular)).foregroundStyle(Theme.ink)
                Text(size.pixels).font(.system(size: 12)).foregroundStyle(on ? Theme.ink : Theme.soft)
            }
            .lineLimit(1).minimumScaleFactor(0.8).frame(maxWidth: .infinity, minHeight: 44)
            .background(on ? Theme.on : .clear, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain).accessibilityIdentifier(size == .xs ? "sizeXS" : "sizeFull")
        .accessibilityAddTraits(on ? .isSelected : [])
    }
}

// MARK: Words

extension String {
    /// Keeps "Wi-Fi" on one line.
    var keepingWiFi: String { replacingOccurrences(of: "Wi-Fi", with: "Wi\u{2011}Fi") }
}

/// "48 MB": one decimal under 10 (drop ".0"), rounded above.
func megabytes(_ bytes: Int) -> String {
    let mb = Double(bytes) / 1_000_000
    if mb < 10 {
        let one = (mb * 10).rounded() / 10
        return one == one.rounded() ? "\(Int(one)) MB" : "\(one) MB"
    }
    return "\(Int(mb.rounded())) MB"
}
func photoCount(_ n: Int) -> String { "\(n) \(n == 1 ? "photo" : "photos")" }

/// "XS", "Full" or "XS and Full".
func sizeNames(_ photos: [Library.Waiting]) -> String {
    TransferSize.allCases.filter { size in photos.contains { $0.size == size } }.map(\.rawValue).joined(separator: " and ")
}

// MARK: Other apps

@MainActor func openAppSettings() {
    if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
}
/// App-Prefs deep link, falling back to the app's Settings page when iOS refuses it.
@MainActor func openWiFiSettings() {
    guard let url = URL(string: "App-Prefs:root=WIFI") else { openAppSettings(); return }
    UIApplication.shared.open(url) { ok in if !ok { Task { @MainActor in openAppSettings() } } }
}
@MainActor func openPhotosApp() {
    if let url = URL(string: "photos-redirect://") { UIApplication.shared.open(url) }
}
