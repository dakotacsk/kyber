import Foundation
import os

/// Bounded local event log (FR-28). Never records audio. Rotates at 512 KB, keeping one backup.
public final class DiagnosticsLog: @unchecked Sendable {
    public enum Level: String, Sendable { case info = "INFO", warning = "WARN", error = "ERROR" }

    public static let maxBytes = 512 * 1024

    public let fileURL: URL?
    private let logger = Logger(subsystem: "app.kyber", category: "kyber")
    private let queue = DispatchQueue(label: "app.kyber.log")
    private let formatter = ISO8601DateFormatter()

    /// - Parameter fileURL: nil keeps the log in os.Logger only (tests).
    public init(fileURL: URL? = DiagnosticsLog.defaultURL) {
        self.fileURL = fileURL
    }

    public static var defaultURL: URL {
        FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Logs/kyber/kyber.log")
    }

    public func log(_ message: String, level: Level = .info) {
        switch level {
        case .info: logger.info("\(message, privacy: .public)")
        case .warning: logger.warning("\(message, privacy: .public)")
        case .error: logger.error("\(message, privacy: .public)")
        }
        guard let url = fileURL else { return }
        let line = "\(formatter.string(from: Date())) \(level.rawValue) \(message)\n"
        queue.async {
            let fm = FileManager.default
            try? fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            if let size = (try? fm.attributesOfItem(atPath: url.path)[.size] as? Int), size > DiagnosticsLog.maxBytes {
                let backup = url.appendingPathExtension("1")
                try? fm.removeItem(at: backup)
                try? fm.moveItem(at: url, to: backup)
            }
            if let handle = try? FileHandle(forWritingTo: url) {
                handle.seekToEndOfFile()
                handle.write(Data(line.utf8))
                try? handle.close()
            } else {
                try? Data(line.utf8).write(to: url)
            }
        }
    }

    /// The last `count` lines, for "copy diagnostics".
    public func recentLines(_ count: Int = 200) -> [String] {
        guard let url = fileURL else { return [] }
        return queue.sync {
            guard let text = try? String(contentsOf: url, encoding: .utf8) else { return [] }
            return Array(text.split(separator: "\n").suffix(count).map(String.init))
        }
    }
}
