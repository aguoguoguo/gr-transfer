import SwiftUI
import UIKit

private struct TrayHeightKey: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}

struct PickView: View {
    @Bindable var model: AppModel
    @State private var preview: CameraPhoto?
    @State private var trayHeight: CGFloat = 0

    var body: some View {
        ZStack(alignment: .bottom) {
            Theme.bg.ignoresSafeArea()
            VStack(spacing: 0) {
                header
                if model.newPhotos.isEmpty && model.oldPhotos.isEmpty {
                    Spacer()
                    Text("There are no JPEGs on the camera.").font(.system(size: 16))
                        .foregroundStyle(Theme.soft).multilineTextAlignment(.center).padding(.horizontal, 32)
                    Spacer()
                } else {
                    PhotoGrid(newPhotos: model.newPhotos, oldPhotos: model.oldPhotos,
                              selection: $model.selection, imageVersion: model.loader.version,
                              bottomInset: trayHeight, image: { model.loader.image($0) },
                              onVisible: { model.loader.show($0) }, onHold: { preview = $0 },
                              onRefresh: { await model.refresh() })
                }
            }
            tray.background(GeometryReader { geo in
                Color.clear.preference(key: TrayHeightKey.self, value: geo.size.height)
            })
        }
        .onPreferenceChange(TrayHeightKey.self) { trayHeight = $0 }
        .overlay {
            if let preview {
                HoldPreview(model: model, photo: preview, close: { self.preview = nil }).transition(.opacity)
            }
        }.animation(.easeInOut(duration: 0.2), value: preview)
    }

    private var subtitle: String {
        let base = model.newPhotos.isEmpty ? "Nothing new on your GR III" : "\(model.newPhotos.count) on your GR III"
        if let battery = model.battery { return "\(base), battery \(battery)%" }
        return base
    }

    private var header: some View {
        HStack(alignment: .bottom, spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text(model.newPhotos.isEmpty ? "No new photos" : "New photos")
                    .font(.system(size: 32, weight: .bold)).tracking(-0.6).foregroundStyle(Theme.ink)
                    .minimumScaleFactor(0.8).accessibilityAddTraits(.isHeader)
                Text(subtitle).font(.system(size: 14)).foregroundStyle(Theme.soft)
            }
            Spacer(minLength: 0)
            if !model.newPhotos.isEmpty {
                Button(model.allNewSelected ? "Clear" : "Select all") { model.toggleAll() }
                    .buttonStyle(LinkButton()).accessibilityIdentifier("selectAll")
            }
        }.padding(.horizontal, 16).padding(.top, 6).padding(.bottom, 10)
    }

    private var transferTitle: String {
        guard !model.selection.isEmpty else { return "Select photos to transfer" }
        var text = "Transfer \(photoCount(model.selection.count))"
        if let bytes = model.selectedBytes { text += ", \(megabytes(bytes))" }
        return text
    }

    private var tray: some View {
        VStack(spacing: 10) {
            SizePicker(selection: $model.size)
            Button { Task { await model.transfer() } } label: {
                Text(transferTitle)
            }
            .buttonStyle(PrimaryButton()).disabled(model.selection.isEmpty).accessibilityIdentifier("transfer")
        }
        .padding(.top, 12).padding(.horizontal, 16).padding(.bottom, 10).frame(maxWidth: .infinity)
        .background {
            Rectangle().fill(.ultraThinMaterial).overlay { Color.white.opacity(0.9) }
                .overlay(alignment: .top) { Rectangle().fill(Theme.line).frame(height: 1) }
                .ignoresSafeArea(edges: .bottom)
        }
    }
}

struct SizePicker: View {
    @Binding var selection: TransferSize

    var body: some View {
        HStack(spacing: 0) { segment(.xs); segment(.full) }
            .padding(3).background(Theme.segbg, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
    }

    private func segment(_ size: TransferSize) -> some View {
        let on = selection == size
        return Button { selection = size } label: {
            VStack(spacing: 1) {
                Text(size.rawValue).font(.system(size: 14)).foregroundStyle(Theme.ink)
                Text(size.pixels).font(.system(size: 12)).foregroundStyle(on ? Theme.ink.opacity(0.75) : Theme.soft)
            }
            .lineLimit(1).minimumScaleFactor(0.8).frame(maxWidth: .infinity, minHeight: 44)
            .background(on ? Color.white : Color.clear, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
            .contentShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
        }
        .buttonStyle(.plain).accessibilityIdentifier(size == .xs ? "sizeXS" : "sizeFull")
        .accessibilityAddTraits(on ? .isSelected : [])
    }
}

/// Full-screen hold-to-view: grid image at once, then the sharper view from the camera.
struct HoldPreview: View {
    let model: AppModel
    let photo: CameraPhoto
    let close: () -> Void
    @State private var large: UIImage?
    @State private var failed = false

    var body: some View {
        let _ = model.loader.version // redraw if the grid image arrives late
        ZStack {
            Color.black.ignoresSafeArea()
            if let image = large ?? model.loader.image(photo.id) {
                Image(uiImage: image).resizable().scaledToFit()
            } else if failed {
                Text("Couldn’t load this photo.").font(.system(size: 16)).foregroundStyle(.white)
            }
            VStack {
                HStack {
                    Spacer()
                    Button(action: close) {
                        Image(systemName: "xmark").font(.system(size: 17, weight: .semibold))
                            .foregroundStyle(.white).frame(width: 44, height: 44)
                            .background(.black.opacity(0.45), in: Circle())
                    }.accessibilityLabel("Close")
                }
                Spacer()
                Text(photo.name).font(.system(size: 13)).foregroundStyle(.white)
            }.padding(.horizontal, 12).padding(.bottom, 10)
        }
        .contentShape(Rectangle()).onTapGesture(perform: close)
        .accessibilityElement(children: .contain).accessibilityIdentifier("preview")
        .task(id: photo.id) {
            large = await model.loader.large(photo)
            if large == nil { failed = true } // keep showing the grid image if there is one
        }
    }
}
