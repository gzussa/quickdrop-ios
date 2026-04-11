import Foundation

enum APIError: LocalizedError {
    case notAuthenticated
    case invalidURL
    case httpError(statusCode: Int, message: String)
    case decodingError(Error)
    case networkError(Error)
    case wifiRequired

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
        case .wifiRequired:
            return "Wi-Fi required. Connect to Wi-Fi or disable Wi-Fi-only mode."
        }
    }

    var isRetryable: Bool {
        switch self {
        case .networkError: return true
        case .httpError(let code, _): return code >= 500 || code == 429
        default: return false
        }
    }
}

actor APIClient {
    static let shared = APIClient()

    private let session: URLSession
    private let decoder: JSONDecoder
    private let userAgent: String

    private init() {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 30
        config.timeoutIntervalForResource = 600
        config.waitsForConnectivity = true
        self.session = URLSession(configuration: config)
        self.decoder = JSONDecoder()

        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0.0.0"
        let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "0"
        self.userAgent = "QuickDrop-iOS/\(version) (build \(build))"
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
        let request = buildRequest(
            url: url.appendingPathComponent("/api/mobile/device"),
            method: "DELETE",
            token: token
        )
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

    /// Uploads raw file data to a signed URL with byte-level progress reporting.
    func uploadViaSignedURL(
        uploadURL: String,
        fileURL: URL,
        contentType: String,
        fileSize: Int,
        progressHandler: (@Sendable (Int64, Int64) -> Void)? = nil
    ) async throws {
        guard let url = URL(string: uploadURL) else {
            throw APIError.invalidURL
        }
        var request = URLRequest(url: url)
        request.httpMethod = "PUT"
        request.setValue(contentType, forHTTPHeaderField: "Content-Type")
        request.setValue("\(fileSize)", forHTTPHeaderField: "Content-Length")

        do {
            let delegate = progressHandler.map { UploadProgressDelegate(handler: $0) }
            let (_, response) = try await session.upload(for: request, fromFile: fileURL, delegate: delegate)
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

    /// In-memory upload for small files (<= proxy threshold).
    func uploadViaSignedURL(
        uploadURL: String,
        fileData: Data,
        contentType: String,
        progressHandler: (@Sendable (Int64, Int64) -> Void)? = nil
    ) async throws {
        guard let url = URL(string: uploadURL) else {
            throw APIError.invalidURL
        }
        var request = URLRequest(url: url)
        request.httpMethod = "PUT"
        request.setValue(contentType, forHTTPHeaderField: "Content-Type")
        request.setValue("\(fileData.count)", forHTTPHeaderField: "Content-Length")

        do {
            let delegate = progressHandler.map { UploadProgressDelegate(handler: $0) }
            let (_, response) = try await session.upload(for: request, from: fileData, delegate: delegate)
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

    /// Multipart proxy upload (small files). Streams from a file URL to avoid duplicating data.
    func uploadViaProxy(
        fileURL: URL,
        filename: String,
        contentType: String,
        fileSize: Int,
        relativePath: String?,
        progressHandler: (@Sendable (Int64, Int64) -> Void)? = nil
    ) async throws -> UploadProxyResponse {
        let (serverURL, token) = try resolveAuth()
        let url = serverURL.appendingPathComponent("/api/mobile/upload")
        let boundary = UUID().uuidString

        let fileData = try Data(contentsOf: fileURL)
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
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        request.httpBody = body

        let delegate = progressHandler.map { UploadProgressDelegate(handler: $0) }
        return try await performDecode(request: request, delegate: delegate)
    }

    /// Legacy in-memory proxy upload for backward compat.
    func uploadViaProxy(
        fileData: Data,
        filename: String,
        contentType: String,
        relativePath: String?,
        progressHandler: (@Sendable (Int64, Int64) -> Void)? = nil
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
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        request.httpBody = body

        let delegate = progressHandler.map { UploadProgressDelegate(handler: $0) }
        return try await performDecode(request: request, delegate: delegate)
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

    // MARK: - Retry

    /// Executes an async closure with exponential backoff retry.
    /// Retries only on retryable errors (network failures, 5xx, 429).
    func withRetry<T>(
        maxAttempts: Int = 3,
        initialDelay: TimeInterval = 1.0,
        operation: @Sendable () async throws -> T
    ) async throws -> T {
        var lastError: Error?
        var delay = initialDelay

        for attempt in 1...maxAttempts {
            do {
                return try await operation()
            } catch let error as APIError where error.isRetryable && attempt < maxAttempts {
                lastError = error
                Log.warning("Attempt \(attempt)/\(maxAttempts) failed: \(error.localizedDescription). Retrying in \(delay)s...")
                try await Task.sleep(for: .seconds(delay))
                delay *= 2
            } catch {
                throw error
            }
        }
        throw lastError!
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
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        if let token {
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        }
        return request
    }

    private func perform(
        request: URLRequest,
        delegate: URLSessionTaskDelegate? = nil
    ) async throws -> (Data, HTTPURLResponse) {
        do {
            let (data, response) = try await session.data(for: request, delegate: delegate)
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

    private func performDecode<T: Decodable>(
        request: URLRequest,
        delegate: URLSessionTaskDelegate? = nil
    ) async throws -> T {
        let (data, _) = try await perform(request: request, delegate: delegate)
        do {
            return try decoder.decode(T.self, from: data)
        } catch {
            throw APIError.decodingError(error)
        }
    }
}

// MARK: - Upload progress delegate

private final class UploadProgressDelegate: NSObject, URLSessionTaskDelegate, Sendable {
    let handler: @Sendable (Int64, Int64) -> Void

    init(handler: @escaping @Sendable (Int64, Int64) -> Void) {
        self.handler = handler
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        didSendBodyData bytesSent: Int64,
        totalBytesSent: Int64,
        totalBytesExpectedToSend: Int64
    ) {
        handler(totalBytesSent, totalBytesExpectedToSend)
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
