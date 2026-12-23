import SwiftUI
import UIKit

/// Design 1 (Camera roll) colours.
enum Theme {
    static let bg = Color.white, ink = Color.black
    static let soft = Color(red: 0.416, green: 0.416, blue: 0.439) // #6A6A70
    static let accent = Color(red: 0, green: 0.478, blue: 1) // #007AFF
    static let link = Color(red: 0, green: 0.408, blue: 0.851) // #0068D9
    static let segbg = Color(red: 0.914, green: 0.914, blue: 0.933) // #E9E9EE
    static let line = Color(red: 0.847, green: 0.847, blue: 0.863) // #D8D8DC
}

struct PrimaryButton: ButtonStyle {
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 17, weight: .semibold)).foregroundStyle(.white)
            .multilineTextAlignment(.center).minimumScaleFactor(0.8)
            .padding(.horizontal, 12).frame(maxWidth: .infinity, minHeight: 52)
            .background(Theme.accent, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .opacity(enabled ? (configuration.isPressed ? 0.8 : 1) : 0.35)
    }
}

struct LinkButton: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 16)).foregroundStyle(Theme.link)
            .minimumScaleFactor(0.8).padding(.horizontal, 12)
            .frame(minHeight: 44).contentShape(Rectangle())
            .opacity(configuration.isPressed ? 0.55 : 1)
    }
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

struct RootView: View {
    @Bindable var model: AppModel

    var body: some View {
        Group {
            switch model.screen {
            case .connect: ConnectView(model: model)
            case .pick: PickView(model: model)
            case .transfer:
                if model.session != nil { TransferView(model: model) }
            }
        }
        .background(Theme.bg.ignoresSafeArea())
        .alert("Photos access", isPresented: Binding(
            get: { model.alert != nil }, set: { if !$0 { model.alert = nil } }
        )) {
            Button("OK", role: .cancel) {}
            Button("Open Settings") { openAppSettings() }
        } message: { Text(model.alert ?? "") }
    }
}
