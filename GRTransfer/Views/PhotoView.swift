import SwiftUI
import UIKit

/// One photo full screen: swipe between photos, zoom, act on it, read its details.
struct PhotoView: View {
    @Bindable var model: AppModel
    @State private var bare = false
    @State private var showInfo = false

    var body: some View {
        let _ = model.loader.version
        ZStack {
            (bare ? Color.black : Theme.bg).ignoresSafeArea()
            if let photo = model.viewing { content(photo) }
        }
        .statusBarHidden(bare)
        .sheet(isPresented: $showInfo) {
            if let photo = model.viewing { PhotoInfoSheet(model: model, photo: photo) }
        }
        .onDisappear { bare = false }
    }

    @ViewBuilder private func content(_ photo: CameraPhoto) -> some View {
        let photos = swipeList(for: photo)
        let index = photos.firstIndex(of: photo) ?? 0
        VStack(spacing: 0) {
            if !bare { topBar(photo, index: index, count: photos.count) }
            ZoomPager(photos: photos, current: photo, image: { model.loader.large($0) },
                      version: model.loader.version, placeholder: { placeholderText($0) },
                      onTap: { bare.toggle() }, onChange: { model.viewing = $0 }, bare: bare)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            if !bare { bottom(photo, photos: photos, index: index) }
        }
    }

    private func swipeList(for photo: CameraPhoto) -> [CameraPhoto] {
        model.order.contains(photo) ? model.order : [photo]
    }

    private func placeholderText(_ id: String) -> String? {
        if !model.isConnected { return "Connect the camera to see this photo." }
        if model.isTransferring { return "This photo loads after the transfer." }
        if model.loader.gaveUp(id) { return "Couldn’t load this photo." }
        return nil
    }

    // MARK: Top

    private func topBar(_ photo: CameraPhoto, index: Int, count: Int) -> some View {
        let selected = model.selection.contains(photo.id)
        return HStack(spacing: 8) {
            RoundButton(symbol: "chevron.left", label: "Back") { model.closePhoto() }
            VStack(spacing: 1) {
                Text(headerTitle(photo)).font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(Theme.ink).lineLimit(1).minimumScaleFactor(0.8)
                Text("\(photo.name), \(index + 1) of \(count)").font(.system(size: 12))
                    .foregroundStyle(Theme.soft).lineLimit(1).minimumScaleFactor(0.8)
            }.frame(maxWidth: .infinity)
            Button(selected ? "Selected" : "Select") {
                if selected { model.selection.remove(photo.id) } else { model.selection.insert(photo.id) }
            }
            .buttonStyle(CapsuleButton(on: selected))
            .accessibilityIdentifier("selectThis")
        }
        .padding(.horizontal, 12).padding(.top, 2).padding(.bottom, 8)
    }

    private func headerTitle(_ photo: CameraPhoto) -> String {
        let taken = model.info(photo)?.taken
        if let dayID = CameraDate.dayID(taken), let day = CameraDate.day(dayID, short: true),
           let time = CameraDate.time(taken) {
            return "\(day) \(time)"
        }
        return photo.name
    }

    // MARK: Bottom

    @ViewBuilder private func bottom(_ photo: CameraPhoto, photos: [CameraPhoto], index: Int) -> some View {
        let mark = model.mark(photo)
        VStack(spacing: 0) {
            stateLine(photo, mark: mark)
            filmstrip(photos: photos, index: index)
            actions(photo, mark: mark)
            bottomButtons(photo, mark: mark)
        }
    }

    private func stateLine(_ photo: CameraPhoto, mark: AppModel.Mark) -> some View {
        let exposure = exposureText(model.info(photo))
        return HStack(spacing: 8) {
            HStack(spacing: 6) {
                switch mark {
                case .new:
                    Circle().fill(Theme.accent).frame(width: 8, height: 8)
                    Text("Not transferred")
                case .skipped:
                    Circle().fill(Theme.off).frame(width: 8, height: 8)
                    Text("Skipped")
                case .transferred(let size):
                    Image(systemName: "checkmark").font(.system(size: 13, weight: .bold))
                        .foregroundStyle(Theme.good)
                    Text(size.map { "Transferred, \($0.rawValue)" } ?? "Transferred")
                }
            }
            .font(.system(size: 14, weight: .semibold)).foregroundStyle(Theme.ink)
            .lineLimit(1).fixedSize(horizontal: true, vertical: false)
            Spacer(minLength: 8)
            if !exposure.isEmpty {
                Text(exposure).font(.system(size: 13)).monospacedDigit().foregroundStyle(Theme.soft)
                    .lineLimit(1).minimumScaleFactor(0.75)
            }
        }
        .padding(.horizontal, 16).padding(.top, 9).padding(.bottom, 4)
    }

    private func exposureText(_ info: PhotoInfo?) -> String {
        var parts: [String] = []
        if let shutter = info?.shutterText { parts.append(shutter) }
        if let aperture = info?.apertureText { parts.append(aperture) }
        if let iso = info?.isoText { parts.append("ISO \(iso)") }
        return parts.joined(separator: "  ")
    }

    private func filmstrip(photos: [CameraPhoto], index: Int) -> some View {
        HStack(spacing: 2) {
            ForEach(-4...4, id: \.self) { offset in
                let at = index + offset
                if photos.indices.contains(at) {
                    let neighbour = photos[at]
                    let isCurrent = offset == 0
                    Button { model.viewing = neighbour } label: {
                        Thumbnail(model: model, id: neighbour.id)
                            .frame(width: isCurrent ? 52 : 30, height: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .padding(.horizontal, isCurrent ? 5 : 0)
                    .opacity(isCurrent ? 1 : 0.6)
                    .accessibilityLabel("Show \(neighbour.name)")
                    .accessibilityAddTraits(isCurrent ? .isSelected : [])
                } else {
                    Color.clear.frame(width: 30, height: 44).accessibilityHidden(true)
                }
            }
        }
        .frame(height: 44).frame(maxWidth: .infinity)
        .padding(.top, 5).padding(.bottom, 2)
        .clipped()
    }

    private func actions(_ photo: CameraPhoto, mark: AppModel.Mark) -> some View {
        let favourite = model.isFavourite(photo)
        let skipped = model.isSkipped(photo)
        return HStack(spacing: 0) {
            actionButton(title: "Favourite", active: favourite, selected: favourite, identifier: "favourite",
                         icon: { Image(systemName: favourite ? "heart.fill" : "heart") }) {
                model.toggleFavourite(photo)
            }
            if case .transferred = mark {
                actionButton(title: "In Photos", active: false, selected: false, identifier: nil,
                             icon: { Image(systemName: "photo.on.rectangle") }) { openPhotosApp() }
            } else {
                actionButton(title: skipped ? "Skipped" : "Skip", active: skipped, selected: skipped,
                             identifier: "skip", icon: { Image(systemName: "eye.slash") }) {
                    model.toggleSkipped(photo)
                }
            }
            if model.isPreparingShare {
                actionButton(title: "Share", active: false, selected: false, identifier: "share",
                             icon: { ProgressView().controlSize(.small) }) {
                    Task { await model.share([photo]) }
                }
            } else {
                actionButton(title: "Share", active: false, selected: false, identifier: "share",
                             icon: { Image(systemName: "square.and.arrow.up") }) {
                    Task { await model.share([photo]) }
                }
            }
            actionButton(title: "Info", active: false, selected: false, identifier: "info",
                         icon: { Image(systemName: "info.circle") }) { showInfo = true }
        }
        .padding(.horizontal, 8).padding(.vertical, 2)
    }

    @ViewBuilder private func actionButton<Icon: View>(
        title: String, active: Bool, selected: Bool, identifier: String?,
        @ViewBuilder icon: () -> Icon, action: @escaping () -> Void
    ) -> some View {
        let button = Button(action: action) {
            VStack(spacing: 2) {
                icon().font(.system(size: 19)).frame(height: 22)
                Text(title).font(.system(size: 12)).lineLimit(1)
            }
            .foregroundStyle(active ? Theme.link : Theme.ink)
            .frame(maxWidth: .infinity, minHeight: 52)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .tint(active ? Theme.link : Theme.ink)
        if let identifier {
            button.accessibilityIdentifier(identifier)
                .accessibilityAddTraits(selected ? .isSelected : [])
        } else {
            button.accessibilityAddTraits(selected ? .isSelected : [])
        }
    }

    private func bottomButtons(_ photo: CameraPhoto, mark: AppModel.Mark) -> some View {
        VStack(spacing: 0) {
            switch mark {
            case .transferred(let size):
                if size == .full {
                    Button("Open Photos") { openPhotosApp() }
                        .buttonStyle(PrimaryButton(quiet: true))
                } else {
                    Button(getFullTitle(model.info(photo))) {
                        Task { await model.transfer([.init(id: photo.id, size: .full)]) }
                    }
                    .buttonStyle(PrimaryButton())
                    .accessibilityIdentifier("getFull")
                }
            case .new, .skipped:
                HStack(spacing: 8) {
                    Button(mainTransferTitle) { transferMain(photo) }
                        .buttonStyle(PrimaryButton())
                        .accessibilityIdentifier("transferThis")
                    Button {
                        model.size = model.size == .xs ? .full : .xs
                    } label: {
                        Text(model.size.rawValue).font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(Theme.ink).padding(.horizontal, 16)
                            .frame(minHeight: 52)
                            .background(Theme.fill, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("flipSize")
                    .accessibilityLabel("Size: \(model.size.rawValue). Tap to change")
                }
            }
        }
        .padding(.horizontal, 16).padding(.top, 6).padding(.bottom, 20)
    }

    private func getFullTitle(_ info: PhotoInfo?) -> String {
        if let bytes = info?.size { return "Get the Full size too, \(megabytes(bytes))" }
        return "Get the Full size too"
    }

    private var mainTransferTitle: String {
        if !model.selection.isEmpty { return "Transfer \(model.selection.count) selected" }
        if model.isTransferring { return "Transfer after this one" }
        if !model.isConnected { return "Transfer when connected" }
        return "Transfer this photo"
    }

    private func transferMain(_ photo: CameraPhoto) {
        if !model.selection.isEmpty {
            Task { await model.transferSelection() }
        } else {
            let size = model.size
            Task { await model.transfer([.init(id: photo.id, size: size)]) }
        }
    }
}

/// The details sheet of one photo.
private struct PhotoInfoSheet: View {
    @Bindable var model: AppModel
    let photo: CameraPhoto
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let info = model.info(photo)
        let mark = model.mark(photo)
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Text("\(photo.name).JPG").font(.system(size: 20, weight: .bold))
                    .foregroundStyle(Theme.ink).lineLimit(1).minimumScaleFactor(0.7)
                Spacer(minLength: 8)
                RoundButton(symbol: "xmark", label: "Close") { dismiss() }
            }
            .padding(.horizontal, 16).padding(.top, 14).padding(.bottom, 6)
            ScrollView {
                VStack(spacing: 0) {
                    card(info)
                    row("Taken", takenText(info))
                    row("Size", sizeText(info))
                    row("Camera", info?.camera ?? "–")
                    row("Folder", photo.folder)
                    row("On this iPhone", whereText(mark))
                }
                .padding(.horizontal, 16).padding(.bottom, 22)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(Theme.bg.ignoresSafeArea())
        .presentationDetents([.medium, .large])
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("infoSheet")
    }

    private func card(_ info: PhotoInfo?) -> some View {
        HStack(spacing: 0) {
            stat(info?.shutterText ?? "–", "Shutter")
            stat(info?.apertureText ?? "–", "Aperture")
            stat(info?.isoText ?? "–", "ISO")
            stat(info?.exposureText ?? "–", "Exposure")
        }
        .padding(.vertical, 12)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .padding(.top, 12).padding(.bottom, 12)
    }

    private func stat(_ value: String, _ caption: String) -> some View {
        VStack(spacing: 2) {
            Text(value).font(.system(size: 17, weight: .semibold)).monospacedDigit()
                .foregroundStyle(Theme.ink)
            Text(caption).font(.system(size: 12)).foregroundStyle(Theme.soft)
        }
        .lineLimit(1).minimumScaleFactor(0.65).frame(maxWidth: .infinity)
    }

    private func row(_ label: String, _ value: String) -> some View {
        VStack(spacing: 0) {
            Rectangle().fill(Theme.line).frame(height: 1)
            HStack(alignment: .center, spacing: 12) {
                Text(label).font(.system(size: 15)).foregroundStyle(Theme.soft)
                Spacer(minLength: 8)
                Text(value).font(.system(size: 15)).foregroundStyle(Theme.ink)
                    .multilineTextAlignment(.trailing)
            }
            .padding(.vertical, 8).frame(minHeight: 40)
        }
    }

    private func takenText(_ info: PhotoInfo?) -> String {
        let taken = info?.taken
        let day = CameraDate.dayID(taken).flatMap { CameraDate.day($0, short: true) }
        let time = CameraDate.time(taken)
        switch (day, time) {
        case let (day?, time?): return "\(day), \(time)"
        case let (day?, nil): return day
        case let (nil, time?): return time
        default: return "–"
        }
    }

    private func sizeText(_ info: PhotoInfo?) -> String {
        let orientation = info?.orientation ?? 1
        let dimensions = (5...8).contains(orientation) ? "4000 × 6000" : "6000 × 4000"
        if let bytes = info?.size { return "\(dimensions), \(megabytes(bytes))" }
        return dimensions
    }

    private func whereText(_ mark: AppModel.Mark) -> String {
        let album = model.albumName
        switch mark {
        case .transferred(let size):
            switch size {
            case .xs: return "XS, in the \(album) album"
            case .full: return "Full, in the \(album) album"
            case nil: return "In the \(album) album"
            }
        case .new, .skipped:
            return "Not transferred"
        }
    }
}
