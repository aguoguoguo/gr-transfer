import Foundation
import NetworkExtension

/// Joins the camera's Wi-Fi. Needs the Hotspot Configuration permission in the app's signature;
/// without it iOS answers "internal error" and the manual path is the way in.
enum WiFiJoiner {
    enum JoinError: Error, Equatable {
        case declined, noPermission, notFound
    }

    /// The network appears some seconds after Bluetooth asks for it, so keep trying for a while.
    static func join(_ wifi: WiFiCredentials, timeout: Duration = .seconds(60)) async throws {
        let clock = ContinuousClock()
        let end = clock.now + timeout
        var internalErrors = 0
        while true {
            try Task.checkCancellation()
            let setup = wifi.passphrase.isEmpty
                ? NEHotspotConfiguration(ssid: wifi.ssid)
                : NEHotspotConfiguration(ssid: wifi.ssid, passphrase: wifi.passphrase, isWEP: false)
            // joinOnce would drop the camera whenever the app leaves the screen for a moment.
            setup.joinOnce = false
            do {
                try await NEHotspotConfigurationManager.shared.apply(setup)
                log("Wi-Fi: iOS accepted the camera's network")
                return
            } catch let error as NSError {
                log("Wi-Fi: join failed, \(error.domain) \(error.code)")
                if error.domain == NEHotspotConfigurationErrorDomain {
                    switch NEHotspotConfigurationError(rawValue: error.code) {
                    case .alreadyAssociated: return
                    case .userDenied: throw JoinError.declined
                    case .internal, .systemConfiguration:
                        // Also happens in passing, so only believe it the third time.
                        internalErrors += 1
                        if internalErrors == 3 { throw JoinError.noPermission }
                    default: break
                    }
                } else {
                    throw JoinError.noPermission
                }
            }
            guard clock.now < end else { throw JoinError.notFound }
            try await Task.sleep(for: .seconds(3))
        }
    }

    /// Whether the installed app's profile mentions the permission. For the connection log: it tells
    /// a signing problem apart from a camera problem. Nil when there is no profile (simulator).
    static var profileAllowsJoining: Bool? {
        guard let url = Bundle.main.url(forResource: "embedded", withExtension: "mobileprovision"),
              let data = try? Data(contentsOf: url) else { return nil }
        return data.range(of: Data("com.apple.developer.networking.HotspotConfiguration".utf8)) != nil
    }
}
