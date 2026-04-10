import Foundation
import SwiftData

/// Tracks the sync state of a local photo/video asset.
@Model
final class SyncRecord {
    /// PhotoKit local identifier (e.g. "A1B2C3D4-...")
    @Attribute(.unique) var localIdentifier: String

    /// Server-side object name returned after upload
    var objectName: String

    /// Original filename on device
    var filename: String

    /// MIME type
    var contentType: String

    /// File size in bytes
    var fileSize: Int

    /// When the asset was created on-device (from PhotoKit)
    var creationDate: Date?

    /// When we successfully uploaded it
    var syncedAt: Date

    /// Whether server-side verification succeeded
    var verified: Bool

    /// SHA-256 hash of the exported file data, hex-encoded
    var sha256: String?

    init(
        localIdentifier: String,
        objectName: String,
        filename: String,
        contentType: String,
        fileSize: Int,
        creationDate: Date?,
        syncedAt: Date = .now,
        verified: Bool = false,
        sha256: String? = nil
    ) {
        self.localIdentifier = localIdentifier
        self.objectName = objectName
        self.filename = filename
        self.contentType = contentType
        self.fileSize = fileSize
        self.creationDate = creationDate
        self.syncedAt = syncedAt
        self.verified = verified
        self.sha256 = sha256
    }
}
