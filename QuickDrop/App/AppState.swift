import SwiftUI
import Combine

@MainActor
final class AppState: ObservableObject {
    @Published var isAuthenticated = false
    @Published var serverURL: URL?
    @Published var deviceName: String = ""
    @Published var email: String = ""
    @Published var uploadPrefix: String = ""

    private let authManager = AuthManager.shared

    init() {
        restore()
    }

    func restore() {
        guard let creds = authManager.storedCredentials() else {
            isAuthenticated = false
            return
        }
        isAuthenticated = true
        serverURL = creds.serverURL
        deviceName = creds.deviceName
        email = creds.email
        uploadPrefix = creds.uploadPrefix
    }

    func login(serverURL: URL, email: String, password: String, deviceName: String) async throws {
        let result = try await authManager.login(
            serverURL: serverURL,
            email: email,
            password: password,
            deviceName: deviceName
        )
        self.serverURL = serverURL
        self.email = email
        self.deviceName = deviceName
        self.uploadPrefix = result.uploadPrefix
        self.isAuthenticated = true
    }

    func logout() async {
        do {
            try await authManager.logout()
        } catch {
            Log.warning("Logout API call failed: \(error)")
        }
        authManager.clearCredentials()
        isAuthenticated = false
        serverURL = nil
        email = ""
        deviceName = ""
        uploadPrefix = ""
    }
}
