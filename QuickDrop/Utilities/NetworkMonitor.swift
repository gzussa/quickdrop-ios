import Foundation
import Network

/// Observes network path changes via NWPathMonitor.
/// Used by SyncEngine to respect the user's Wi-Fi-only preference.
@MainActor
final class NetworkMonitor: ObservableObject {
    static let shared = NetworkMonitor()

    @Published private(set) var isConnected = true
    @Published private(set) var isOnWiFi = true
    @Published private(set) var isExpensive = false

    private let monitor = NWPathMonitor()
    private let queue = DispatchQueue(label: "com.quickdrop.ios.network-monitor")

    private init() {
        monitor.pathUpdateHandler = { [weak self] path in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.isConnected = path.status == .satisfied
                self.isOnWiFi = !path.isExpensive && !path.usesInterfaceType(.cellular)
                self.isExpensive = path.isExpensive
            }
        }
        monitor.start(queue: queue)
    }

    var isWiFiOnly: Bool {
        UserDefaults.standard.bool(forKey: "wifi_only")
    }

    /// Returns true if sync is allowed under the current connectivity and user preferences.
    var isSyncAllowed: Bool {
        guard isConnected else { return false }
        if isWiFiOnly && !isOnWiFi { return false }
        return true
    }
}
