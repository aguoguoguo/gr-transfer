import SwiftUI
import UIKit

private func rgb(_ hex: UInt32) -> Color {
    Color(red: Double((hex >> 16) & 0xFF) / 255, green: Double((hex >> 8) & 0xFF) / 255, blue: Double(hex & 0xFF) / 255)
}

struct ConnectView: View {
    @Bindable var model: AppModel
    @State private var showLog = false

    var body: some View {
        ZStack {
            Theme.bg.ignoresSafeArea()
            VStack(spacing: 0) {
                HStack {
                    Spacer()
                    Button { showLog = true } label: {
                        Image(systemName: "doc.text").font(.system(size: 19)).foregroundStyle(Theme.soft)
                            .frame(width: 44, height: 44).contentShape(Rectangle())
                    }.accessibilityLabel("Connection log").accessibilityIdentifier("connectionLog")
                }.padding(.horizontal, 8)
                Spacer(minLength: 0)
                content.frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 24).padding(.bottom, 20)
                Spacer(minLength: 0)
                footer
            }
        }.sheet(isPresented: $showLog) { LogView() }
    }

    @ViewBuilder private var content: some View {
        switch model.connection {
        case .idle:
            VStack(alignment: .leading, spacing: 0) {
                CameraDrawing().frame(width: 210, height: 118).padding(.bottom, 30)
                title("Turn on your GR III")
                paragraph("Keep it near your iPhone. The app wakes its Wi-Fi and joins it.")
                if !model.isPaired {
                    paragraph("First time: on the camera, open MENU, E6, Bluetooth Setting, Pairing, and choose Execute Pairing. Then tap Connect.")
                        .padding(.top, 12)
                }
            }
        case .working(let text):
            VStack(alignment: .leading, spacing: 0) {
                ProgressView().padding(.bottom, 14)
                title(text)
                paragraph(text == "Enter the code shown on the camera"
                          ? "iOS asks for a 6-digit code. It’s on the camera’s screen."
                          : "Keep the camera near your iPhone.")
            }
        case .manual:
            VStack(alignment: .leading, spacing: 0) {
                title("Join the camera’s Wi-Fi")
                VStack(alignment: .leading, spacing: 10) {
                    paragraph("1. On the camera, press and hold the Movie/Wireless button on its left side until the Wi-Fi icon shows.")
                    paragraph("2. On this iPhone, open Settings, Wi-Fi and pick the network that starts with GR_. The password is on the camera under MENU, E6, Wireless LAN Setting, Communication Info.")
                    paragraph("3. Come back here. The app finds the camera by itself.")
                }
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("Waiting for the camera…").font(.system(size: 14)).foregroundStyle(Theme.soft)
                }.padding(.top, 14)
            }
        case .failed(let titleText, let message):
            VStack(alignment: .leading, spacing: 0) { title(titleText); paragraph(message) }
        }
    }

    @ViewBuilder private var footer: some View {
        VStack(spacing: 6) {
            switch model.connection {
            case .idle:
                Button("Connect") { model.connect() }.buttonStyle(PrimaryButton()).accessibilityIdentifier("connect")
                Button("Join the Wi-Fi myself") { model.joinMyself() }.buttonStyle(LinkButton()).accessibilityIdentifier("joinMyself")
            case .working:
                Button("Cancel") { model.cancelConnecting() }.buttonStyle(LinkButton())
            case .manual:
                Button("Open Settings") { openWiFiSettings() }.buttonStyle(PrimaryButton())
                Button("Cancel") { model.cancelConnecting() }.buttonStyle(LinkButton())
            case .failed:
                Button("Try again") { model.connect() }.buttonStyle(PrimaryButton()).accessibilityIdentifier("connect")
                Button("Join the Wi-Fi myself") { model.joinMyself() }.buttonStyle(LinkButton()).accessibilityIdentifier("joinMyself")
            }
        }.padding(.horizontal, 16).padding(.top, 12).padding(.bottom, 10).frame(maxWidth: .infinity)
    }

    private func title(_ text: String) -> some View {
        Text(text).font(.system(size: 26, weight: .bold)).tracking(-0.3).foregroundStyle(Theme.ink)
            .fixedSize(horizontal: false, vertical: true).frame(maxWidth: .infinity, alignment: .leading)
            .padding(.bottom, 8).accessibilityAddTraits(.isHeader)
    }
    private func paragraph(_ text: String) -> some View {
        // A hyphen that keeps "Wi-Fi" on one line.
        Text(text.replacingOccurrences(of: "Wi-Fi", with: "Wi\u{2011}Fi")).font(.system(size: 16)).foregroundStyle(Theme.soft).lineSpacing(2)
            .fixedSize(horizontal: false, vertical: true).frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// SwiftUI tracing of the mock's 210×118 `cam` SVG.
struct CameraDrawing: View {
    var body: some View {
        Canvas { context, size in
            let scale = min(size.width / 210, size.height / 118)
            context.scaleBy(x: scale, y: scale)
            func paint(_ path: Path, _ hex: UInt32) { context.fill(path, with: .color(rgb(hex))) }
            paint(Path(CGRect(x: 148, y: 6, width: 24, height: 8)), 0x444444)
            paint(Path(roundedRect: CGRect(x: 2, y: 12, width: 206, height: 104), cornerRadius: 13), 0x1F2020)
            var grip = Path()
            grip.move(to: CGPoint(x: 2, y: 26))
            grip.addQuadCurve(to: CGPoint(x: 15, y: 12), control: CGPoint(x: 2, y: 12))
            // Not addLines: that starts a new shape.
            for (x, y) in [(39, 12), (39, 116), (15, 116)] { grip.addLine(to: CGPoint(x: x, y: y)) }
            grip.addQuadCurve(to: CGPoint(x: 2, y: 103), control: CGPoint(x: 2, y: 116))
            grip.closeSubpath(); paint(grip, 0x303131)
            let rings: [(CGFloat, UInt32)] = [(43, 0x111111), (36, 0x292A2A), (21, 0x0A0B10), (12, 0x1C2742)]
            for (r, hex) in rings {
                paint(Path(ellipseIn: CGRect(x: 116 - r, y: 66 - r, width: r * 2, height: r * 2)), hex)
            }
            paint(Path(ellipseIn: CGRect(x: 107, y: 57, width: 8, height: 8)), 0x8794B5)
            paint(Path(ellipseIn: CGRect(x: 187, y: 24, width: 6, height: 6)), 0x4AA3FF)
            context.draw(Text("GR").font(.system(size: 15, weight: .bold)).foregroundColor(rgb(0xDDDDDD)),
                         at: CGPoint(x: 180, y: 98), anchor: .center)
        }.accessibilityElement(children: .ignore).accessibilityLabel("Ricoh GR III").accessibilityAddTraits(.isImage)
    }
}

struct LogView: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let log = AppLog.shared.text
        NavigationStack {
            VStack(alignment: .leading, spacing: 10) {
                ScrollView {
                    Text(log.isEmpty ? "Nothing logged yet." : log)
                        .font(.system(size: 12, design: .monospaced)).textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 16).padding(.vertical, 8)
                }.defaultScrollAnchor(.bottom) // newest lines are at the end
                Text("The Wi-Fi password and serial number are left out.").font(.system(size: 13))
                    .foregroundStyle(Theme.soft).padding(.horizontal, 16).padding(.bottom, 8)
            }
            .navigationTitle("Connection log").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) { Button("Done") { dismiss() } }
                ToolbarItem(placement: .topBarTrailing) { ShareLink(item: AppLog.shared.shareURL) }
            }
        }
    }
}
