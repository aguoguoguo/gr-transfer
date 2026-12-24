import SwiftUI

@main
struct GRTransferApp: App {
    @State private var model = Self.makeModel()
    @Environment(\.scenePhase) private var phase

    var body: some Scene {
        WindowGroup {
            RootView(model: model)
                .task { await model.launch() }
                .onChange(of: phase) { _, now in
                    if now == .active { model.becameActive(true) }
                    if now == .background { model.becameActive(false) }
                }
        }
    }

    private static func makeModel() -> AppModel {
        #if DEBUG
        // For the walkthrough: trouble that can't be caused on a simulator.
        switch ProcessInfo.processInfo.environment["PRETEND"] {
        case "full":
            var saved = 0
            return AppModel { file, _ in
                saved += 1
                if saved > 2 { throw NSError(domain: "PHPhotosErrorDomain", code: 3305) }
                try FileManager.default.removeItem(at: file)
                return nil
            }
        case "denied":
            let model = AppModel()
            model.photosDenied = true
            return model
        default: break
        }
        #endif
        return AppModel()
    }
}
