import SwiftUI
import UIKit

/// One transfer, from its first photo to Done.
struct TransferView: View {
    @Bindable var model: AppModel

    var body: some View {
        ZStack {
            Theme.bg.ignoresSafeArea()
            if let session = model.session {
                switch session.phase {
                case .ready, .running, .stopped: running(session)
                case .done: done(session)
                case .lost: lost(session)
                case .iPhoneFull: full(session)
                case .cannotSave(let message):
                    MessageScreen(title: "Couldn’t save to Photos", text: message) {
                        Button("Try again") { Task { await model.retrySaving() } }.buttonStyle(PrimaryButton())
                        later
                    }
                }
            }
        }
    }

    private var later: some View {
        Button("Keep the rest for later") { model.keepRestForLater() }.buttonStyle(LinkButton()).accessibilityIdentifier("later")
    }

    private func layout(_ title: String, _ text: String, session: TransferSession, working: Bool = false,
                        @ViewBuilder middle: () -> some View = { EmptyView() }, @ViewBuilder footer: () -> some View) -> some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 6) {
                BigTitle(title)
                HStack(spacing: 10) {
                    if working { ProgressView().controlSize(.small) }
                    SoftText(text)
                }
            }.padding(.horizontal, 20).padding(.bottom, 14).frame(maxWidth: .infinity, alignment: .leading)
            middle()
            MiniGrid(model: model, session: session)
            VStack(spacing: 4) { footer() }.padding(.horizontal, 16).padding(.top, 12).padding(.bottom, 10)
        }
    }

    // MARK: Going

    private func running(_ session: TransferSession) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            RoundButton(symbol: "chevron.down", label: "Hide") {
                model.showsTransfer = false
                model.tab = .photos
            }.accessibilityIdentifier("hide").padding(.leading, 12).padding(.top, 2)
            layout(session.headline, runningText(session), session: session) {
                ProgressLine(value: session.progress).padding(.horizontal, 20).padding(.bottom, 14)
                if let photo = session.current { hero(photo, session.fraction) }
            } footer: {
                Button("Stop") { model.stopTransfer() }.buttonStyle(LinkButton()).accessibilityIdentifier("stop")
            }
        }
    }

    private func runningText(_ session: TransferSession) -> String {
        let size: String
        switch session.size {
        case .xs: size = "XS."
        case .full: size = session.bytesLeft.map { "Full size, \(megabytes($0)) left." } ?? "Full size."
        case nil: size = "XS and Full."
        }
        return size + " Keep the app open."
    }

    /// The photo fills in from the left as it arrives.
    private func hero(_ photo: CameraPhoto, _ fraction: Double) -> some View {
        let _ = model.loader.version
        return Theme.fill.aspectRatio(1.5, contentMode: .fit).overlay {
            if let image = model.loader.large(photo.id) {
                Image(uiImage: image).resizable().scaledToFill().opacity(0.22)
            }
        }.clipped().overlay {
            GeometryReader { geo in
                if let image = model.loader.large(photo.id) {
                    Image(uiImage: image).resizable().scaledToFill().frame(width: geo.size.width, height: geo.size.height)
                        .mask(alignment: .leading) { Rectangle().frame(width: geo.size.width * fraction) }
                        .animation(.linear(duration: 0.2), value: fraction)
                }
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous)).padding(.horizontal, 16)
        .id(photo.id).accessibilityElement().accessibilityLabel("Photo \(photo.name) on its way")
    }

    // MARK: The end

    private func done(_ session: TransferSession) -> some View {
        let n = session.saved.count, failed = session.skipped.count
        var text = "\(n == 1 ? "It’s" : "They’re") in the \(model.albumName) album in Photos."
        if n == 0 { text = "" }
        if failed > 0 { text += " \(photoCount(failed)) couldn’t be copied. Try again on the Transfers page." }
        return layout("\(photoCount(n)) saved", text.trimmingCharacters(in: .whitespaces), session: session) {
            Button("Open Photos") { openPhotosApp() }.buttonStyle(PrimaryButton()).accessibilityIdentifier("openPhotos")
            HStack(spacing: 0) {
                Button { Task { await model.share(session.photos.filter { session.saved.contains($0.id) }) } } label: {
                    if model.isPreparingShare { ProgressView() } else { Text("Share") }
                }.frame(maxWidth: .infinity).disabled(n == 0).accessibilityIdentifier("share")
                Button("Back to photos") { model.backToPhotos() }.frame(maxWidth: .infinity).accessibilityIdentifier("backToPhotos")
            }.buttonStyle(LinkButton())
            if model.isConnected {
                Button("Turn off camera") { Task { await model.turnOffCamera() } }.buttonStyle(LinkButton()).accessibilityIdentifier("turnOff")
            }
        }.padding(.top, 20)
    }

    private func lost(_ session: TransferSession) -> some View {
        let savedText = "\(session.saved.count) of \(session.photos.count) photos saved."
        var text = "\(savedText) Turn the camera back on to transfer the rest."
        var working = false, manual = false, join = false
        switch model.connection {
        case .idle: break
        case .working(let message): text = message; working = true
        case .manual: text = "\(savedText) Turn on the camera’s Wi-Fi, join it in Settings and come back here."; manual = true
        case .failed(_, let message): text = message; join = true
        }
        return layout("Camera disconnected", text, session: session, working: working) {
            Button(manual ? "Open Settings" : "Reconnect and transfer \(session.remaining.count)") {
                if manual { openWiFiSettings() } else { model.reconnect() }
            }.buttonStyle(PrimaryButton()).disabled(working).accessibilityIdentifier("reconnect")
            if join {
                Button("Join the Wi-Fi myself") { model.joinMyself() }.buttonStyle(LinkButton()).accessibilityIdentifier("joinMyself")
            }
            later
        }.padding(.top, 20)
    }

    private func full(_ session: TransferSession) -> some View {
        let left = session.remaining
        let canShrink = left.contains { session.size(of: $0) == .full }
        return MessageScreen(title: "Your iPhone is full",
                             text: "\(session.saved.count) of \(session.photos.count) photos saved. Make some space\(canShrink ? ", or send the rest as XS." : " and try again.")") {
            Button(canShrink ? "Transfer \(left.count) as XS" : "Try again") { Task { await model.retrySaving(asXS: canShrink) } }
                .buttonStyle(PrimaryButton()).accessibilityIdentifier("asXS")
            later
        }
    }
}

/// The transfer's photos, 7 across: faint until Photos has them.
private struct MiniGrid: View {
    let model: AppModel
    let session: TransferSession
    private let columns = Array(repeating: GridItem(.flexible(), spacing: 3), count: 7)

    var body: some View {
        ScrollView {
            LazyVGrid(columns: columns, spacing: 3) {
                ForEach(session.photos) { photo in
                    let done = session.saved.contains(photo.id)
                    Color.clear.aspectRatio(1, contentMode: .fit)
                        .overlay { Thumbnail(model: model, id: photo.id) }
                        .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
                        .opacity(done ? 1 : 0.25).animation(.easeInOut(duration: 0.3), value: done)
                }
            }.padding(.horizontal, 16).padding(.top, 12)
        }.scrollIndicators(.hidden)
    }
}
