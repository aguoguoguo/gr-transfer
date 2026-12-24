import SwiftUI
import UIKit

/// Three tabs, and the screens that cover them: one photo, a transfer, connecting.
struct RootView: View {
    @Bindable var model: AppModel

    private enum Cover { case none, photo, transfer, denied, connect }
    private var cover: Cover {
        if model.photosDenied { return .denied }
        if model.showsTransfer, model.session != nil { return .transfer }
        if model.showsConnect { return .connect }
        return model.viewing != nil ? .photo : .none
    }

    var body: some View {
        let cover = cover
        ZStack {
            Theme.bg.ignoresSafeArea()
            // Stays alive underneath, so the grid keeps its place.
            PhotosView(model: model).behind(cover != .none || model.tab != .photos)
            if model.tab == .transfers { TransfersView(model: model).behind(cover != .none) }
            if model.tab == .camera { CameraView(model: model).behind(cover != .none) }
            if !(model.tab == .photos && model.isSelecting) {
                TabBar(tab: $model.tab).frame(maxHeight: .infinity, alignment: .bottom).behind(cover != .none)
                    .ignoresSafeArea(.keyboard)
            }
            Group {
                switch cover {
                case .none: EmptyView()
                case .photo: PhotoView(model: model)
                case .transfer: TransferView(model: model)
                case .denied: DeniedView(model: model)
                case .connect: ConnectView(model: model)
                }
            }.transition(.opacity)
        }
        .animation(.easeInOut(duration: 0.18), value: cover)
        .alert(model.notice ?? "", isPresented: Binding(get: { model.notice != nil }, set: { if !$0 { model.notice = nil } })) {
            Button("OK", role: .cancel) {}
        }
        .sheet(item: $model.shareFiles) { ShareSheet(files: $0.files).presentationDetents([.medium, .large]).ignoresSafeArea() }
    }
}

private extension View {
    /// Covered by another screen: not there for touches or VoiceOver.
    func behind(_ covered: Bool) -> some View {
        opacity(covered ? 0 : 1).allowsHitTesting(!covered).accessibilityHidden(covered)
    }
}

struct TabBar: View {
    @Binding var tab: AppModel.Tab

    var body: some View {
        HStack(spacing: 0) {
            item(.photos, "Photos", "square.grid.2x2")
            item(.transfers, "Transfers", "arrow.down.circle")
            item(.camera, "Camera", "camera")
        }
        .padding(4).floatingGlass(in: Capsule()).padding(.bottom, 4)
        .accessibilityElement(children: .contain).accessibilityAddTraits(.isTabBar)
    }

    private func item(_ value: AppModel.Tab, _ title: String, _ symbol: String) -> some View {
        let on = tab == value
        return Button { tab = value } label: {
            VStack(spacing: 2) {
                Image(systemName: symbol).font(.system(size: 19, weight: .medium)).frame(height: 24)
                Text(title).font(.system(size: 11, weight: .medium))
            }
            .foregroundStyle(on ? Theme.link : Theme.ink).frame(width: 88, height: 52)
            .background(on ? Theme.off.opacity(0.18) : .clear, in: Capsule()).contentShape(Capsule())
        }
        .buttonStyle(.plain).accessibilityIdentifier("tab\(title)").accessibilityAddTraits(on ? .isSelected : [])
    }
}

extension View {
    func floatingGlass(in shape: some InsettableShape) -> some View {
        background(.regularMaterial, in: shape)
            .overlay { shape.strokeBorder(Theme.off.opacity(0.22)) }
            .shadow(color: .black.opacity(0.16), radius: 11, y: 6)
    }
}

struct DeniedView: View {
    let model: AppModel
    var body: some View {
        MessageScreen(title: "GR Transfer can’t save to Photos",
                      text: "Allow full access in Settings, so it can make the \(model.albumName) album and put your photos in it.") {
            Button("Open Settings") { openAppSettings() }.buttonStyle(PrimaryButton())
            Button("Not now") { model.photosDenied = false }.buttonStyle(LinkButton()).accessibilityIdentifier("notNow")
        }
    }
}

/// A title and what to do about it, with the buttons at the bottom.
struct MessageScreen<Footer: View>: View {
    let title: String
    let text: String
    @ViewBuilder let footer: () -> Footer
    var body: some View {
        ZStack {
            Theme.bg.ignoresSafeArea()
            VStack(spacing: 0) {
                VStack(alignment: .leading, spacing: 8) { BigTitle(title); SoftText(text) }
                    .padding(.horizontal, 24).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                VStack(spacing: 6) { footer() }.padding(.horizontal, 16).padding(.bottom, 10)
            }
        }
    }
}

private struct ShareSheet: UIViewControllerRepresentable {
    let files: [URL]
    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: files, applicationActivities: nil)
    }
    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}
