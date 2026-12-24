import SwiftUI

/// The Camera tab: how the camera is doing, and settings.
struct CameraView: View {
    @Bindable var model: AppModel
    @State private var showsLog = false
    @State private var renamesAlbum = false
    @State private var album = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            PageTitle("Camera")
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    HStack(spacing: 16) {
                        CameraDrawing().frame(width: 128, height: 72)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(model.cameraName).font(.system(size: 18, weight: .semibold)).foregroundStyle(Theme.ink)
                            HStack(spacing: 6) {
                                Circle().fill(model.isConnected ? Theme.good : Theme.off).frame(width: 8, height: 8)
                                Text(stateText.keepingWiFi).font(.system(size: 14)).foregroundStyle(Theme.soft)
                            }
                        }
                    }.padding(.horizontal, 16).padding(.bottom, 16)
                    if model.isConnected { connected } else { disconnected }
                    transfers
                    connecting
                }.padding(.bottom, 110)
            }.scrollIndicators(.hidden)
        }
        .sheet(isPresented: $showsLog) { LogView() }
        .alert("Album in Photos", isPresented: $renamesAlbum) {
            TextField("GR", text: $album)
            Button("Cancel", role: .cancel) {}
            Button("Save") {
                let name = album.trimmingCharacters(in: .whitespacesAndNewlines)
                model.albumName = name.isEmpty ? PhotoSaver.defaultAlbum : name
            }
        } message: { Text("New photos go here. The ones already transferred stay where they are.") }
    }

    private var stateText: String {
        if model.isConnected { return "Connected" }
        if case .working(let text) = model.connection { return text }
        return "Off"
    }

    private var connected: some View {
        VStack(spacing: 0) {
            CardGroup {
                HStack(alignment: .top, spacing: 0) {
                    stat(model.status?.battery.map { "\($0)%" }, "Battery")
                    // Only when the camera says so. Nobody has checked this on a real GR III yet.
                    if let shots = model.status?.shotsLeft { stat(shots.formatted(), "Shots left") }
                    stat(model.status?.firmware, "Firmware")
                }.padding(.vertical, 12)
            }
            CardGroup {
                Button("Turn off camera") { Task { await model.turnOffCamera() } }
                    .buttonStyle(LinkButton()).frame(maxWidth: .infinity, minHeight: 50, alignment: .leading)
                    .disabled(model.isTransferring).opacity(model.isTransferring ? 0.4 : 1).accessibilityIdentifier("turnOff")
            }
        }
    }

    private func stat(_ value: String?, _ name: String) -> some View {
        VStack(spacing: 1) {
            Text(value ?? "–").font(.system(size: 18, weight: .semibold)).foregroundStyle(Theme.ink)
            Text(name).font(.system(size: 12)).foregroundStyle(Theme.soft)
        }.frame(maxWidth: .infinity).accessibilityElement(children: .combine)
    }

    @ViewBuilder private var disconnected: some View {
        if case .working = model.connection {
            Button("Cancel") { model.cancelConnecting() }.buttonStyle(PrimaryButton(quiet: true)).padding(.horizontal, 16).padding(.bottom, 18)
        } else {
            Button("Connect") { model.connect() }.buttonStyle(PrimaryButton()).padding(.horizontal, 16).padding(.bottom, 18)
                .accessibilityIdentifier("cameraConnect")
        }
    }

    private var transfers: some View {
        CardGroup("Transfers") {
            Button { model.size = model.size == .xs ? .full : .xs } label: { row("Usual size", value: model.size.rawValue) }
                .accessibilityIdentifier("usualSize")
            line
            Button { album = model.albumName; renamesAlbum = true } label: { row("Album in Photos", value: model.albumName) }
                .accessibilityIdentifier("album")
            line
            toggle("Turn off the camera when finished", $model.turnsOffWhenFinished).accessibilityIdentifier("turnsOffWhenFinished")
        }.buttonStyle(.plain)
    }

    private var connecting: some View {
        CardGroup("Connecting") {
            toggle("Connect when I open the app", $model.connectsOnOpen).accessibilityIdentifier("connectsOnOpen")
            if !model.isConnected {
                line
                Button { model.joinMyself() } label: { row("Join the Wi-Fi myself", opens: true) }.accessibilityIdentifier("joinMyself")
            }
            line
            Button { showsLog = true } label: { row("Connection log", opens: true) }.accessibilityIdentifier("connectionLog")
        }.buttonStyle(.plain)
    }

    private var line: some View { Divider().overlay(Theme.line).padding(.leading, 14) }

    private func toggle(_ title: String, _ value: Binding<Bool>) -> some View {
        Toggle(title, isOn: value).font(.system(size: 16)).foregroundStyle(Theme.ink)
            .padding(.horizontal, 14).padding(.vertical, 8).frame(minHeight: 50)
    }

    private func row(_ title: String, value: String? = nil, opens: Bool = false) -> some View {
        HStack(spacing: 8) {
            Text(title.keepingWiFi).foregroundStyle(Theme.ink)
            Spacer(minLength: 0)
            if let value { Text(value).font(.system(size: 15)).foregroundStyle(Theme.soft).lineLimit(1) }
            if opens { Image(systemName: "chevron.right").font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.soft) }
        }
        .font(.system(size: 16)).padding(.horizontal, 14).padding(.vertical, 8).frame(minHeight: 50).contentShape(Rectangle())
    }
}
