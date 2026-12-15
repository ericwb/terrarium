import Foundation
import os

/// Diagnostics: unified log (public, subsystem local.terrarium) and
/// ~/Library/Logs/Terrarium.log.
enum Log {
    private static let logger = Logger(subsystem: "local.terrarium", category: "machine")
    private static let file = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Logs/Terrarium.log")

    static func info(_ message: String) {
        logger.log("\(message, privacy: .public)")
        let line = "\(ISO8601DateFormatter().string(from: Date())) [\(getpid())] \(message)\n"
        if let h = try? FileHandle(forWritingTo: file) {
            h.seekToEndOfFile(); h.write(Data(line.utf8)); try? h.close()
        } else {
            try? line.write(to: file, atomically: true, encoding: .utf8)
        }
    }
}
