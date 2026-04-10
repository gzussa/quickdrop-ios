import Foundation

enum APIError: LocalizedError {
    case notAuthenticated
    case invalidURL
    case httpError(statusCode: Int, message: String)
    case decodingError(Error)
    case networkError(Error)

    var errorDescription: String? {
        switch self {
        case .notAuthenticated:
            return "Not authenticated. Please log in."
        case .invalidURL:
            return "Invalid server URL."
        case .httpError(let code, let message):
            return "Server error (\(code)): \(message)"
        case .decodingError(let error):
            return "Failed to parse response: \(error.localizedDescription)"
        case .networkError(let error):
            return "Network error: \(error.localizedDescription)"
        }
    }
}

actor APIClient {
    static let shared = APIClient()

    private let session: URLSession
    private let decoder: JSONDecoder

    private init() {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 30
        config.timeoutIntervalForResource = 300
        config.waitsForConnectivity = true
        self.session = URLSession(configuration: config)
        self.decoder = JSONDecoder()
    }

    // MARK: - Public API

    func registerDevice(
        serverURL: URL,
        email: String,
        password: String,
        deviceName: String
    ) async throws -> RegisterDeviceResponse {
        let body = RegisterDeviceRequest(
            email: email,
            password: password,
            deviceName: deviceName,
            deviceType: "phone"
        )
        return try await post(
            url: serverURL.appendingPathComponent("/api/mobile/register-device"),
            body: body,
            token: nil
        )
    }

    func revokeDevice() async throws {
        let (url, token) = try resolveAuth()
        let request = buildRequest(url: url.appendingPathComponent("/api/mobile/device"), method: "DELETE", token: token)
        let _ = try await perform(request: request)
    }

    func me() async throws -> MeResponse {
        let (url, token) = try resolveAuth()
        return try await get(
            url: url.appendingPathComponent("/api/mobile/me"),
            token: token
        )
    }

    func requestSignedURL(
        filename: String,
        contentType: String,
        fileSize: Int?,
        relativePath: String?
    ) async throws -> SignedURLResponse {
        let (url, token) = try resolveAuth()
        let body = SignedURLRequest(
            filename: filename,
            contentType: contentType,
            fileSize: fileSize,
            relativePath: relativePath
        )
        return try await post(
            url: url.appendingPathComponent("/api/mobile/signed-url"),
            body: body,
            token: token
        )
    }

    func uploadViaSignedURL(
        uploadURL: String,
        fileData: Data,
        contentType: String
    ) async throws {
        guard let url = URL(string: uploadURL) else {
            throw APIError.invalidURL
        }
        var request = URLRequest(url: url)
        request.httpMethod = "PUT"
        request.setValue(contentType, forHTTPHeaderField: "Content-Type")
        request.setValue("\(fileData.count)", forHTTPHeaderField: "Content-Length")

        do {
            let (_, response) = try await session.upload(for: request, from: fileData)
            guard let http = response as? HTTPURLResponse else { return }
            if http.statusCode < 200 || http.statusCode >= 300 {
                throw APIError.httpError(
                    statusCode: http.statusCode,
                    message: "Signed URL upload failed"
                )
            }
        } catch let error as APIError {
            throw error
        } catch {
            throw APIError.networkError(error)
        }
    }

    func uploadViaProxy(
        fileData: Data,
        filename: String,
        contentType: String,
        relativePath: String?
    ) async throws -> UploadProxyResponse {
        let (serverURL, token) = try resolveAuth()
        let url = serverURL.appendingPathComponent("/api/mobile/upload")
        let boundary = UUID().uuidString

        var body = Data()
        if let rp = relativePath {
            body.appendMultipartField(name: "relative_path", value: rp, boundary: boundary)
        }
        body.appendMultipartFile(
            name: "file",
            filename: filename,
            contentType: contentType,
            data: fileData,
            boundary: boundary
        )
        body.append("--\(boundary)--\r\n".data(using: .utf8)!)

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        request.httpBody = body

        return try await performDecode(request: request)
    }

    func verify(objectName: String) async throws -> VerifyResponse {
        let (serverURL, token) = try resolveAuth()
        var components = URLComponents(
            url: serverURL.appendingPathComponent("/api/mobile/verify"),
            resolvingAgainstBaseURL: false
        )!
        components.queryItems = [URLQueryItem(name: "object_name", value: objectName)]
        guard let url = components.url else { throw APIError.invalidURL }
        return try await get(url: url, token: token)
    }

    func synced(cursor: String? = nil, limit: Int = 500) async throws -> SyncedResponse {
        let (serverURL, token) = try resolveAuth()
        var components = URLComponents(
            url: serverURL.appendingPathComponent("/api/mobile/synced"),
            resolvingAgainstBaseURL: false
        )!
        var items: [URLQueryItem] = [URLQueryItem(name: "limit", value: "\(limit)")]
        if let c = cursor, !c.isEmpty {
            items.append(URLQueryItem(name: "cursor", value: c))
        }
        components.queryItems = items
        guard let url = components.url else { throw APIError.invalidURL }
        return try await get(url: url, token: token)
    }

    // MARK: - Private helpers

    private func resolveAuth() throws -> (URL, String) {
        guard let creds = AuthManager.shared.storedCredentials() else {
            throw APIError.notAuthenticated
        }
        return (creds.serverURL, creds.token)
    }

    private func get<T: Decodable>(url: URL, token: String) async throws -> T {
        let request = buildRequest(url: url, method: "GET", token: token)
        return try await performDecode(request: request)
    }

    private func post<B: Encodable, T: Decodable>(
        url: URL,
        body: B,
        token: String?
    ) async throws -> T {
        var request = buildRequest(url: url, method: "POST", token: token)
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode(body)
        return try await performDecode(request: request)
    }

    private func buildRequest(url: URL, method: String, token: String?) -> URLRequest {
        var request = URLRequest(url: url)
        request.httpMethod = method
        if let token {
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        }
        return request
    }

    private func perform(request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        do {
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse else {
                throw APIError.httpError(statusCode: 0, message: "Invalid response")
            }
            if http.statusCode >= 400 {
                let errorMsg: String
                if let decoded = try? decoder.decode(APIErrorResponse.self, from: data) {
                    errorMsg = decoded.message
                } else {
                    errorMsg = String(data: data, encoding: .utf8) ?? "Unknown error"
                }
                throw APIError.httpError(statusCode: http.statusCode, message: errorMsg)
            }
            return (data, http)
        } catch let error as APIError {
            throw error
        } catch {
            throw APIError.networkError(error)
        }
    }

    private func performDecode<T: Decodable>(request: URLRequest) async throws -> T {
        let (data, _) = try await perform(request: request)
        do {
            return try decoder.decode(T.self, from: data)
        } catch {
            throw APIError.decodingError(error)
        }
    }
}

// MARK: - Multipart helpers

private extension Data {
    mutating func appendMultipartField(name: String, value: String, boundary: String) {
        append("--\(boundary)\r\n".data(using: .utf8)!)
        append("Content-Disposition: form-data; name=\"\(name)\"\r\n\r\n".data(using: .utf8)!)
        append("\(value)\r\n".data(using: .utf8)!)
    }

    mutating func appendMultipartFile(name: String, filename: String, contentType: String, data: Data, boundary: String) {
        append("--\(boundary)\r\n".data(using: .utf8)!)
        append("Content-Disposition: form-data; name=\"\(name)\"; filename=\"\(filename)\"\r\n".data(using: .utf8)!)
        append("Content-Type: \(contentType)\r\n\r\n".data(using: .utf8)!)
        append(data)
        append("\r\n".data(using: .utf8)!)
    }
}
