import SwiftUI

@main
struct GRTransferApp: App {
    @State private var model = AppModel()
    @Environment(\.scenePhase) private var phase

    var body: some Scene {
        WindowGroup {
            RootView(model: model)
                .preferredColorScheme(.light)
                .task { await model.launch() }
                .onChange(of: phase) { _, now in
                    if now == .active { model.becameActive(true) }
                    if now == .background { model.becameActive(false) }
                }
        }
    }
}
