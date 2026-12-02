import Foundation

/// Lightweight file log for diagnosing selection issues.
/// Written to ~/Library/Logs/GlanceTranslate.log
enum Diagnostics {
    static let logPath = NSHomeDirectory() + "/Library/Logs/GlanceTranslate.log"

    static func log(_ message: String) {
        let stamp = ISO8601DateFormatter().string(from: Date())
        let line = "[\(stamp)] \(message)\n"
        let folder = NSHomeDirectory() + "/Library/Logs"
        try? FileManager.default.createDirectory(
            atPath: folder,
            withIntermediateDirectories: true
        )
        let url = URL(fileURLWithPath: logPath)
        if let handle = try? FileHandle(forWritingTo: url) {
            handle.seekToEndOfFile()
            handle.write(Data(line.utf8))
            try? handle.close()
        } else {
            try? Data(line.utf8).write(to: url)
        }
    }
}
