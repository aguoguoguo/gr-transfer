import SwiftUI
import UIKit

struct TransferView: View {
    @Bindable var model: AppModel

    var body: some View {
        ZStack {
            Theme.bg.ignoresSafeArea()
            if let session = model.session { screen(session) }
        }
    }

    @ViewBuilder private func screen(_ session: TransferSession) -> some View {
        switch session.phase {
        case .ready, .running, .stopped: running(session)
        case .done: done(session)
        case .lost: lost(session)
        case .cannotSave(let message): cannotSave(session, message)
        }
    }

    private func layout<Footer: View>(
        title: String, paragraph: String, progress: Double? = nil, working: Bool = false,
        session: TransferSession, @ViewBuilder footer: () -> Footer
    ) -> some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 0) {
                Text(title).font(.system(size: 26, weight: .bold)).tracking(-0.3)
                    .foregroundStyle(Theme.ink).fixedSize(horizontal: false, vertical: true)
                    .padding(.bottom, 8).accessibilityAddTraits(.isHeader)
                if working {
                    HStack(spacing: 10) { ProgressView().controlSize(.small); paragraphText(paragraph) }
                } else {
                    paragraphText(paragraph)
                }
                if let progress {
                    GeometryReader { geo in
                        ZStack(alignment: .leading) {
                            RoundedRectangle(cornerRadius: 3, style: .continuous).fill(Theme.segbg)
                            RoundedRectangle(cornerRadius: 3, style: .continuous).fill(Theme.accent)
                                .frame(width: CGFloat(max(0, min(1, progress))) * geo.size.width)
                        }
                    }.frame(height: 6).padding(.top, 14).animation(.easeInOut(duration: 0.25), value: progress)
                }
            }
            .padding(.top, 18).padding(.horizontal, 20).padding(.bottom, 16).frame(maxWidth: .infinity, alignment: .leading)
            MiniGrid(model: model, photos: session.photos, saved: session.saved)
            VStack(spacing: 6) { footer() }.padding(.horizontal, 16).padding(.top, 12).padding(.bottom, 10)
        }
    }

    private func paragraphText(_ text: String) -> some View {
        Text(text).font(.system(size: 16)).foregroundStyle(Theme.soft).lineSpacing(2)
            .fixedSize(horizontal: false, vertical: true).frame(maxWidth: .infinity, alignment: .leading)
    }

    private func running(_ session: TransferSession) -> some View {
        let n = session.saved.count, t = session.photos.count, skipped = session.skipped.count
        let text = session.size == .xs ? "XS. Keep the camera on."
            : session.bytesLeft.map { "Full size, \(megabytes($0)) left. Keep the camera on." }
            ?? "Full size. Keep the camera on."
        return layout(title: "Transferring \(min(n + skipped + 1, t)) of \(t)", paragraph: text,
                      progress: Double(n + skipped) / Double(max(t, 1)), session: session) {
            Button("Stop") { model.stopTransfer() }.buttonStyle(LinkButton()).accessibilityIdentifier("stop")
        }
    }

    private func done(_ session: TransferSession) -> some View {
        let n = session.saved.count, skipped = session.skipped.count
        var text = n == 1 ? "It’s in the GR album in Photos." : "They’re in the GR album in Photos."
        if skipped > 0 { text += " \(skipped) couldn’t be copied and \(skipped == 1 ? "is" : "are") still in the list." }
        return layout(title: "\(photoCount(n)) saved", paragraph: text, session: session) {
            Button("Open Photos") { openPhotosApp() }.buttonStyle(PrimaryButton()).accessibilityIdentifier("openPhotos")
            HStack(spacing: 8) {
                Button("Back to photos") { model.backToPhotos() }
                    .buttonStyle(LinkButton()).accessibilityIdentifier("backToPhotos")
                Button("Turn off camera") { Task { await model.turnOffCamera() } }
                    .buttonStyle(LinkButton()).accessibilityIdentifier("turnOff")
            }
        }
    }

    private func lost(_ session: TransferSession) -> some View {
        let n = session.saved.count, t = session.photos.count
        var text = "\(n) of \(t) photos saved. Turn the camera back on to transfer the rest."
        var primary = "Reconnect and transfer \(session.remaining.count)"
        var working = false, manual = false, join = false
        switch model.connection {
        case .idle: break
        case .working(let message): text = message; working = true
        case .manual:
            text = "\(n) of \(t) photos saved. Turn on the camera’s Wi-Fi, join it in Settings and come back here."
            primary = "Open Settings"; manual = true
        case .failed(_, let message): text = message; join = true
        }
        return layout(title: "Camera disconnected", paragraph: text, working: working, session: session) {
            Button(primary) { if manual { openWiFiSettings() } else { model.reconnect() } }
                .buttonStyle(PrimaryButton()).disabled(working).accessibilityIdentifier("reconnect")
            HStack(spacing: 8) {
                if join {
                    Button("Join the Wi-Fi myself") { model.joinMyself() }
                        .buttonStyle(LinkButton()).accessibilityIdentifier("joinMyself")
                }
                Button("Back to photos") { model.backToPhotos() }
                    .buttonStyle(LinkButton()).accessibilityIdentifier("backToPhotos")
            }
        }
    }

    private func cannotSave(_ session: TransferSession, _ message: String) -> some View {
        layout(title: "Couldn’t save to Photos", paragraph: message, session: session) {
            Button("Try again") { Task { await model.retrySaving() } }.buttonStyle(PrimaryButton())
            Button("Back to photos") { model.backToPhotos() }
                .buttonStyle(LinkButton()).accessibilityIdentifier("backToPhotos")
        }
    }
}

/// The transfer's photos, 4 across: 25% opacity until Photos has the photo.
struct MiniGrid: View {
    let model: AppModel
    let photos: [CameraPhoto]
    let saved: Set<String>
    private let columns = Array(repeating: GridItem(.flexible(), spacing: 3), count: 4)

    var body: some View {
        let _ = model.loader.version
        ScrollView {
            LazyVGrid(columns: columns, spacing: 3) {
                ForEach(photos) { photo in
                    let done = saved.contains(photo.id)
                    ZStack {
                        Theme.segbg
                        if let image = model.loader.image(photo.id) {
                            Image(uiImage: image).resizable().scaledToFill()
                                .opacity(done ? 1 : 0.25).animation(.easeInOut(duration: 0.3), value: done)
                        }
                    }.aspectRatio(1, contentMode: .fit).clipped()
                }
            }.padding(.horizontal, 20)
        }.scrollIndicators(.hidden)
    }
}
