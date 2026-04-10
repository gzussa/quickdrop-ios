import Foundation

struct StoredCredentials {
    let serverURL: URL
    let token: String
    let importerID: String
    let email: String
    let deviceName: String
    let uploadPrefix: String
}

struct LoginResult {
    let importerID: String
    let uploadPrefix: String
}

final class AuthManager: @unchecked Sendable {
    static let shared = AuthManager()

    private enum Keys {
        static let serverURL = "server_url"
        static let token = "bearer_token"
        static let importerID = "importer_id"
        static let email = "email"
        static let deviceName = "device_name"
        static let uploadPrefix = "upload_prefix"
    }

    private init() {}

    func storedCredentials() -> StoredCredentials? {
        guard
            let urlStr = KeychainHelper.loadString(key: Keys.serverURL),
            let url = URL(string: urlStr),
            let token = KeychainHelper.loadString(key: Keys.token),
            let importerID = KeychainHelper.loadString(key: Keys.importerID),
            let email = KeychainHelper.loadString(key: Keys.email)
        else {
            return nil
        }
        return StoredCredentials(
            serverURL: url,
            token: token,
            importerID: importerID,
            email: email,
            deviceName: KeychainHelper.loadString(key: Keys.deviceName) ?? "Device",
            uploadPrefix: KeychainHelper.loadString(key: Keys.uploadPrefix) ?? ""
        )
    }

    func login(
        serverURL: URL,
        email: String,
        password: String,
        deviceName: String
    ) async throws -> LoginResult {
        let response = try await APIClient.shared.registerDevice(
            serverURL: serverURL,
            email: email,
            password: password,
            deviceName: deviceName
        )

        KeychainHelper.saveString(key: Keys.serverURL, value: serverURL.absoluteString)
        KeychainHelper.saveString(key: Keys.token, value: response.token)
        KeychainHelper.saveString(key: Keys.importerID, value: response.importerID)
        KeychainHelper.saveString(key: Keys.email, value: email)
        KeychainHelper.saveString(key: Keys.deviceName, value: deviceName)
        KeychainHelper.saveString(key: Keys.uploadPrefix, value: response.uploadPrefix)

        return LoginResult(
            importerID: response.importerID,
            uploadPrefix: response.uploadPrefix
        )
    }

    func logout() async throws {
        try await APIClient.shared.revokeDevice()
    }

    func clearCredentials() {
        KeychainHelper.delete(key: Keys.serverURL)
        KeychainHelper.delete(key: Keys.token)
        KeychainHelper.delete(key: Keys.importerID)
        KeychainHelper.delete(key: Keys.email)
        KeychainHelper.delete(key: Keys.deviceName)
        KeychainHelper.delete(key: Keys.uploadPrefix)
    }
}
