import Foundation

// MARK: - Register Device

struct RegisterDeviceRequest: Encodable {
    let email: String
    let password: String
    let deviceName: String
    let deviceType: String

    enum CodingKeys: String, CodingKey {
        case email, password
        case deviceName = "device_name"
        case deviceType = "device_type"
    }
}

struct RegisterDeviceResponse: Decodable {
    let ok: Bool
    let importerID: String
    let token: String
    let uploadPrefix: String
    let label: String

    enum CodingKeys: String, CodingKey {
        case ok, token, label
        case importerID = "importer_id"
        case uploadPrefix = "upload_prefix"
    }
}

// MARK: - Me

struct MeResponse: Decodable {
    let storageKey: String
    let email: String
    let importerID: String
    let uploadPrefix: String
    let stats: MeStats

    enum CodingKeys: String, CodingKey {
        case email, stats
        case storageKey = "storage_key"
        case importerID = "importer_id"
        case uploadPrefix = "upload_prefix"
    }
}

struct MeStats: Decodable {
    let totalFiles: Int
    let totalBytes: Int
    let lastUploadAt: String?

    enum CodingKeys: String, CodingKey {
        case totalFiles = "total_files"
        case totalBytes = "total_bytes"
        case lastUploadAt = "last_upload_at"
    }
}

// MARK: - Signed URL

struct SignedURLRequest: Encodable {
    let filename: String
    let contentType: String
    let fileSize: Int?
    let relativePath: String?

    enum CodingKeys: String, CodingKey {
        case filename
        case contentType = "content_type"
        case fileSize = "file_size"
        case relativePath = "relative_path"
    }
}

struct SignedURLResponse: Decodable {
    let ok: Bool
    let uploadMode: String
    let uploadURL: String?
    let sessionURL: String?
    let objectName: String
    let expiresIn: Int

    enum CodingKeys: String, CodingKey {
        case ok
        case uploadMode = "upload_mode"
        case uploadURL = "upload_url"
        case sessionURL = "session_url"
        case objectName = "object_name"
        case expiresIn = "expires_in"
    }
}

// MARK: - Verify

struct VerifyResponse: Decodable {
    let exists: Bool
    let size: Int?
    let contentType: String?

    enum CodingKeys: String, CodingKey {
        case exists, size
        case contentType = "content_type"
    }
}

// MARK: - Synced

struct SyncedResponse: Decodable {
    let objects: [String]
    let nextCursor: String?

    enum CodingKeys: String, CodingKey {
        case objects
        case nextCursor = "next_cursor"
    }
}

// MARK: - Upload proxy response

struct UploadProxyResponse: Decodable {
    let ok: Bool
    let objectName: String?
    let error: String?

    enum CodingKeys: String, CodingKey {
        case ok, error
        case objectName = "object_name"
    }
}

// MARK: - Generic error

struct APIErrorResponse: Decodable {
    let detail: String?
    let error: String?

    var message: String {
        detail ?? error ?? "Unknown error"
    }
}
