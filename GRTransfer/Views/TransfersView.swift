import SwiftUI

/// The Transfers tab: what's happening, waiting, saved and what didn't work.
struct TransfersView: View {
    let model: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            PageTitle("Transfers")
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    if let session = model.session, session.phase != .done { now(session) }
                    if !model.waiting.isEmpty { waiting }
                    if !model.failed.isEmpty { failed }
                    saved
                }.padding(.bottom, 110)
            }.scrollIndicators(.hidden)
        }
    }

    private func now(_ session: TransferSession) -> some View {
        CardGroup("Now") {
            Button { model.showsTransfer = true } label: {
                row(session.remaining.isEmpty ? session.photos : session.remaining, limit: 1) {
                    VStack(alignment: .leading, spacing: 7) {
                        Text(session.headline)
                        ProgressLine(value: session.progress)
                    }
                }
            }.buttonStyle(.plain).accessibilityIdentifier("now")
        }
    }

    private var waiting: some View {
        // During a transfer, these follow by themselves only if they were picked meanwhile.
        CardGroup(model.isTransferring ? "Waiting" : model.isConnected ? "Ready to transfer" : "Waiting for the camera") {
            row(model.waiting.compactMap { CameraPhoto(id: $0.id) }) {
                Text("\(photoCount(model.waiting.count)), \(sizeNames(model.waiting))")
            } trailing: {
                Button("Remove") { model.stopWaiting() }.buttonStyle(LinkButton(size: 15)).padding(.trailing, -12)
                    .accessibilityIdentifier("removeWaiting")
            }
            if !model.isTransferring {
                Divider().overlay(Theme.line)
                Button(model.isConnected ? "Transfer now" : "Connect and transfer") { model.connectAndTransfer() }
                    .buttonStyle(LinkButton()).frame(maxWidth: .infinity, minHeight: 50).accessibilityIdentifier("connectAndTransfer")
            }
        }
    }

    private var failed: some View {
        CardGroup("Didn’t work") {
            row(model.failed.compactMap { CameraPhoto(id: $0.id) }) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(photoCount(model.failed.count))
                    Text("The camera sent \(model.failed.count == 1 ? "it" : "them") broken, twice").font(.system(size: 13)).foregroundStyle(Theme.soft)
                }
            } trailing: {
                Button("Try again") { model.retryFailed() }.buttonStyle(LinkButton()).padding(.trailing, -12)
                    .accessibilityIdentifier("retryFailed")
            }
        }
    }

    @ViewBuilder private var saved: some View {
        if model.history.isEmpty, model.savedBefore == 0 {
            if model.waiting.isEmpty, model.failed.isEmpty, model.session == nil {
                SoftText("Photos you transfer show up here.").padding(.horizontal, 16)
            }
        } else {
            CardGroup("Saved") {
                LazyVStack(spacing: 0) {
                    ForEach(model.history) { batch in
                        if batch.id != model.history.first?.id { Divider().overlay(Theme.line) }
                        savedRow(batch.photos.compactMap { CameraPhoto(id: $0.id) },
                                 "\(photoCount(batch.photos.count)), \(sizeNames(batch.photos))", Self.when(batch.date))
                    }
                    if model.savedBefore > 0 {
                        if !model.history.isEmpty { Divider().overlay(Theme.line) }
                        savedRow([], photoCount(model.savedBefore), "Before version 2")
                    }
                }
            }
        }
    }

    private func savedRow(_ photos: [CameraPhoto], _ title: String, _ text: String) -> some View {
        Button {
            model.show = .transferred
            model.only = nil
            model.tab = .photos
        } label: {
            row(photos) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(title)
                    Text(text).font(.system(size: 13)).foregroundStyle(Theme.soft)
                }
            }
        }.buttonStyle(.plain).accessibilityIdentifier("saved")
    }

    private func row(_ photos: [CameraPhoto], limit: Int = 3, @ViewBuilder text: () -> some View,
                     @ViewBuilder trailing: () -> some View = { EmptyView() }) -> some View {
        HStack(spacing: 12) {
            if !photos.isEmpty {
                HStack(spacing: -22) {
                    ForEach(photos.prefix(limit)) { photo in
                        Thumbnail(model: model, id: photo.id).frame(width: 40, height: 40)
                            .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
                            .overlay { RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(Theme.card, lineWidth: 2).padding(-1) }
                    }
                }.accessibilityHidden(true)
            }
            text().frame(maxWidth: .infinity, alignment: .leading)
            trailing()
        }
        .font(.system(size: 16)).foregroundStyle(Theme.ink)
        .padding(.horizontal, 14).padding(.vertical, 8).frame(minHeight: 56).contentShape(Rectangle())
    }

    /// "Just now", "Yesterday, 20:14", "Saturday 19 December, 12:30"
    static func when(_ date: Date, now: Date = .now) -> String {
        if now.timeIntervalSince(date) < 120 { return "Just now" }
        let parts = Calendar.current.dateComponents([.year, .month, .day], from: date)
        let id = String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
        return "\(CameraDate.day(id, now: now) ?? id), \(date.formatted(date: .omitted, time: .shortened))"
    }
}

/// The big title of a tab.
struct PageTitle: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View {
        Text(text).font(.system(size: 32, weight: .bold)).tracking(-0.6).foregroundStyle(Theme.ink)
            .padding(.horizontal, 16).padding(.top, 4).padding(.bottom, 14).accessibilityAddTraits(.isHeader)
    }
}

/// A grey card with a small heading above it.
struct CardGroup<Content: View>: View {
    let title: String?
    @ViewBuilder let content: () -> Content
    init(_ title: String? = nil, @ViewBuilder content: @escaping () -> Content) { self.title = title; self.content = content }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let title {
                Text(title).font(.system(size: 14)).foregroundStyle(Theme.soft).padding(.horizontal, 14).accessibilityAddTraits(.isHeader)
            }
            VStack(spacing: 0) { content() }
                .background(Theme.card, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        }.padding(.horizontal, 16).padding(.bottom, 18)
    }
}
