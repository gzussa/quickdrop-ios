import Foundation
import os

/// Lightweight logging facade backed by os.Logger.
enum Log {
    private static let subsystem = "com.quickdrop.ios"
    private static let logger = Logger(subsystem: subsystem, category: "app")

    static func info(_ message: String) {
        logger.info("\(message, privacy: .public)")
    }

    static func warning(_ message: String) {
        logger.warning("\(message, privacy: .public)")
    }

    static func error(_ message: String) {
        logger.error("\(message, privacy: .public)")
    }

    static func debug(_ message: String) {
        logger.debug("\(message, privacy: .public)")
    }
}
