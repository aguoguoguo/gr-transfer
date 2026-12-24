import SwiftUI
import UIKit

private struct HeightKey: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}

/// The Photos tab: everything on the camera, by day.
struct PhotosView: View {
    @Bindable var model: AppModel
    @State private var trayHeight: CGFloat = 0

    var body: some View {
        VStack(spacing: 0) {
            if model.isSelecting { selectingHeader } else { header }
            if !model.photos.isEmpty { showPicker }
            if !model.isSelecting { banner }
            if let only = model.only {
                HStack {
                    Text(only == .favourites ? "Only favourites" : "Only skipped photos").font(.system(size: 15)).foregroundStyle(Theme.ink)
                    Spacer()
                    Button("Show all") { model.only = nil }.buttonStyle(LinkButton(size: 15))
                }.padding(.leading, 16).padding(.trailing, 4)
            }
            if model.sections.isEmpty { empty } else { grid }
        }
        .overlay(alignment: .bottom) { bottom }
        .onPreferenceChange(HeightKey.self) { trayHeight = $0 }
    }

    // MARK: Top

    private var header: some View {
        HStack(alignment: .bottom, spacing: 8) {
            VStack(alignment: .leading, spacing: 0) {
                title("Photos")
                Button { model.tab = .camera } label: {
                    HStack(spacing: 6) {
                        Circle().fill(model.isConnected ? Theme.good : Theme.off).frame(width: 8, height: 8)
                        Text(cameraLine).font(.system(size: 14)).foregroundStyle(Theme.soft)
                    }.frame(minHeight: 24).contentShape(Rectangle())
                }.buttonStyle(.plain).accessibilityIdentifier("cameraLine")
            }
            Spacer(minLength: 0)
            if !model.photos.isEmpty {
                filterMenu
                Button("Select") { model.startSelecting() }.buttonStyle(CapsuleButton()).accessibilityIdentifier("select")
            }
        }.padding(.horizontal, 16).padding(.top, 4).padding(.bottom, 10)
    }

    private var cameraLine: String {
        guard model.isConnected else { return "Camera off" }
        return model.status?.battery.map { "\(model.cameraName), \($0)%" } ?? model.cameraName
    }

    private var selectingHeader: some View {
        HStack(alignment: .bottom, spacing: 8) {
            VStack(alignment: .leading, spacing: 0) {
                title(model.selection.isEmpty ? "Select photos" : "\(model.selection.count) selected")
                Button(model.allNewSelected ? "Clear all" : "Select all \(model.newPhotos.count) not transferred") { model.toggleAllNew() }
                    .font(.system(size: 15)).foregroundStyle(Theme.link).frame(minHeight: 30).contentShape(Rectangle())
                    .opacity(model.newPhotos.isEmpty ? 0 : 1).disabled(model.newPhotos.isEmpty)
                    .accessibilityIdentifier("selectAll")
            }
            Spacer(minLength: 0)
            Button("Cancel") { model.stopSelecting() }.buttonStyle(CapsuleButton()).accessibilityIdentifier("cancelSelect")
        }.padding(.horizontal, 16).padding(.top, 4).padding(.bottom, 4)
    }

    private func title(_ text: String) -> some View {
        Text(text).font(.system(size: 32, weight: .bold)).tracking(-0.6).foregroundStyle(Theme.ink)
            .lineLimit(1).minimumScaleFactor(0.7).accessibilityAddTraits(.isHeader)
    }

    private var filterMenu: some View {
        Menu {
            Picker("Sort", selection: $model.oldestFirst) {
                Text("Newest first").tag(false)
                Text("Oldest first").tag(true)
            }
            Picker("Show", selection: $model.only) {
                Text("All photos").tag(AppModel.Only?.none)
                Text("Only favourites, \(model.favouriteCount)").tag(AppModel.Only?.some(.favourites))
                Text("Only skipped, \(model.skippedCount)").tag(AppModel.Only?.some(.skipped))
            }
        } label: {
            Image(systemName: "line.3.horizontal.decrease").font(.system(size: 17, weight: .medium)).foregroundStyle(Theme.ink)
                .frame(width: 44, height: 44).background(Theme.fill, in: Circle())
        }
        .pickerStyle(.inline).accessibilityLabel("Sort and filter").accessibilityIdentifier("filter")
    }

    private var showPicker: some View {
        HStack(spacing: 0) {
            ForEach(AppModel.Show.allCases, id: \.self) { value in
                let on = model.show == value
                Button { model.show = value } label: {
                    HStack(spacing: 4) {
                        Text(value == .all ? "All" : value == .new ? "Not transferred" : "Transferred")
                            .font(.system(size: 13, weight: on ? .semibold : .regular)).foregroundStyle(Theme.ink)
                        Text("\(model.count(value))").font(.system(size: 12)).foregroundStyle(on ? Theme.ink : Theme.soft)
                    }
                    .lineLimit(1).minimumScaleFactor(0.75).padding(.horizontal, 8)
                    .frame(maxWidth: value == .all ? nil : .infinity, minHeight: 38)
                    .background(on ? Theme.on : .clear, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain).accessibilityAddTraits(on ? .isSelected : [])
                .accessibilityLabel("\(value == .all ? "All" : value == .new ? "Not transferred" : "Transferred"), \(model.count(value))")
                .accessibilityIdentifier(value == .all ? "showAll" : value == .new ? "showNew" : "showTransferred")
            }
        }
        .padding(3).background(Theme.fill, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
        .padding(.horizontal, 16).padding(.bottom, 8)
    }

    // MARK: Camera off, or photos waiting

    @ViewBuilder private var banner: some View {
        if model.session == nil {
            if !model.isConnected {
                switch model.connection {
                case .working(let text): bannerRow(text, "You can browse meanwhile.") {
                    Button("Cancel") { model.cancelConnecting() }.buttonStyle(CapsuleButton())
                }
                default: bannerRow(model.wasCutOff ? "Camera disconnected" : copiesTitle, "Pick now, transfer when it’s connected.") {
                    Button("Connect") { model.connect() }.buttonStyle(CapsuleButton(on: true)).accessibilityIdentifier("bannerConnect")
                }
                }
            } else if !model.waiting.isEmpty {
                bannerRow("\(photoCount(model.waiting.count)) waiting", "You picked \(model.waiting.count == 1 ? "it" : "them") earlier, \(sizeNames(model.waiting)).") {
                    Button("Transfer") { Task { await model.transferWaiting() } }.buttonStyle(CapsuleButton(on: true))
                        .accessibilityIdentifier("bannerTransfer")
                }
            }
        }
    }

    private var copiesTitle: String {
        guard let seen = model.lastSeen else { return "Small copies" }
        let when = Calendar.current.isDateInToday(seen) ? seen.formatted(date: .omitted, time: .shortened)
            : seen.formatted(.dateTime.day().month(.abbreviated))
        return "Small copies from \(when)"
    }

    private func bannerRow(_ title: String, _ text: String, @ViewBuilder button: () -> some View) -> some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 1) {
                Text(title.keepingWiFi).font(.system(size: 16)).foregroundStyle(Theme.ink)
                Text(text).font(.system(size: 13)).foregroundStyle(Theme.soft)
            }.fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            button()
        }
        .padding(.leading, 14).padding(.trailing, 8).padding(.vertical, 8)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .padding(.horizontal, 16).padding(.bottom, 6)
    }

    // MARK: Grid

    private var grid: some View {
        PhotoGrid(sections: model.sections, isSelecting: model.isSelecting, selection: $model.selection,
                  imageVersion: model.loader.version, topInset: 0, // The grid goes on under the home indicator, which the tray's height leaves out.
                  bottomInset: model.isSelecting ? trayHeight + 34 : 165,
                  reveal: model.viewing?.id,
                  image: { model.loader.image($0) },
                  mark: { photo in
                      let mark = model.mark(photo)
                      return GridMark(transferred: model.isTransferred(photo), skipped: mark == .skipped,
                                      favourite: model.isFavourite(photo), showsTick: model.show != .transferred)
                  },
                  onVisible: { model.loader.show($0) },
                  onOpen: { model.viewing = $0 },
                  onStartSelecting: { model.startSelecting([$0.id]) },
                  onRefresh: model.isConnected && !model.isTransferring ? { await model.refresh() } : nil)
            .ignoresSafeArea(edges: .bottom)
    }

    private var empty: some View {
        VStack(spacing: 6) {
            if model.photos.isEmpty {
                Text("No JPEGs on the camera").font(.system(size: 22, weight: .bold)).foregroundStyle(Theme.ink)
                SoftText("RAW files don’t show here. Set the camera to save JPEG or RAW+JPEG.")
            } else if model.show == .new, model.only == nil {
                Text("You’re up to date").font(.system(size: 22, weight: .bold)).foregroundStyle(Theme.ink)
                SoftText("Everything on the camera is transferred or skipped.")
            } else {
                SoftText("No photos here.")
            }
        }
        .multilineTextAlignment(.center).padding(.horizontal, 32).padding(.bottom, 80)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: Bottom

    @ViewBuilder private var bottom: some View {
        if model.isSelecting {
            tray.background(GeometryReader { Color.clear.preference(key: HeightKey.self, value: $0.size.height) })
        } else if let session = model.session, session.phase != .done {
            NowBar(model: model, session: session).padding(.horizontal, 12).padding(.bottom, 76)
        } else if model.show != .transferred, model.only == nil, !model.newPhotos.isEmpty {
            Button("Select \(model.newPhotos.count) new") { model.startSelecting(Set(model.newPhotos.map(\.id))) }
                .font(.system(size: 16, weight: .semibold)).foregroundStyle(.white)
                .padding(.horizontal, 22).frame(minHeight: 46).background(Theme.accent, in: Capsule())
                .shadow(color: .black.opacity(0.22), radius: 8, y: 4).padding(.bottom, 76)
                .accessibilityIdentifier("selectNew")
        }
    }

    private var transferTitle: String {
        let n = model.selection.count
        if n == 0 { return "Select photos to transfer" }
        if !model.isConnected { return "Transfer \(n) when connected" }
        if model.isTransferring { return "Transfer \(n) after this" }
        return "Transfer \(photoCount(n))" + (model.selectedBytes.map { ", \(megabytes($0))" } ?? "")
    }

    private var tray: some View {
        VStack(spacing: 10) {
            SizePicker(selection: $model.size)
            Button { Task { await model.transferSelection() } } label: { Text(transferTitle) }
                .buttonStyle(PrimaryButton()).disabled(model.selection.isEmpty).accessibilityIdentifier("transfer")
        }
        .padding(.top, 12).padding(.horizontal, 16).padding(.bottom, 10).frame(maxWidth: .infinity)
        .background {
            Rectangle().fill(.regularMaterial)
                .overlay(alignment: .top) { Rectangle().fill(Theme.line).frame(height: 1) }.ignoresSafeArea(edges: .bottom)
        }
    }
}

/// How the transfer is going, while looking at something else.
struct NowBar: View {
    let model: AppModel
    let session: TransferSession

    var body: some View {
        Button { model.showsTransfer = true } label: {
            HStack(spacing: 10) {
                if let photo = session.current ?? session.remaining.first ?? session.photos.last {
                    Thumbnail(model: model, id: photo.id).frame(width: 40, height: 40)
                        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                }
                VStack(alignment: .leading, spacing: 7) {
                    Text(session.headline).font(.system(size: 14, weight: .semibold)).foregroundStyle(Theme.ink)
                    ProgressLine(value: session.progress)
                }
            }
            .padding(8).padding(.trailing, 6).floatingGlass(in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        }.buttonStyle(.plain).accessibilityIdentifier("nowBar")
    }
}

extension TransferSession {
    /// What's going on, in a few words.
    var headline: String {
        switch phase {
        case .ready, .running, .stopped: "Transferring \(min(finished + 1, photos.count)) of \(photos.count)"
        case .done: "\(photoCount(saved.count)) saved"
        case .lost: "Camera disconnected, \(remaining.count) left"
        case .cannotSave: "Couldn’t save to Photos"
        case .iPhoneFull: "Your iPhone is full, \(remaining.count) left"
        }
    }
}
