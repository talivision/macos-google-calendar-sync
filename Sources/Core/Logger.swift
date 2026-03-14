import Foundation

/// Log levels for filtering output
public enum LogLevel: Int, Comparable, Codable {
    case debug = 0
    case info = 1
    case warning = 2
    case error = 3

    public static func < (lhs: LogLevel, rhs: LogLevel) -> Bool {
        lhs.rawValue < rhs.rawValue
    }

    var prefix: String {
        switch self {
        case .debug: return "[DEBUG]"
        case .info: return "[INFO]"
        case .warning: return "[WARN]"
        case .error: return "[ERROR]"
        }
    }
}

/// Logger with file output and error tracking
public class Logger {
    /// Shared logger instance
    public static let shared = Logger()

    /// Minimum level to log (messages below this level are ignored)
    public var minLevel: LogLevel = .info

    /// Whether to include timestamps in output (always true for file logging)
    public var includeTimestamp: Bool = true

    /// Callback when an error is logged (for UI updates)
    public var onError: ((String) -> Void)?

    /// Whether there are recent errors (within last hour)
    public private(set) var hasRecentErrors: Bool = false

    /// Most recent error message
    public private(set) var lastErrorMessage: String?

    /// Time of last error
    public private(set) var lastErrorTime: Date?

    private let dateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return formatter
    }()

    private let fileManager = FileManager.default
    private var logFileHandle: FileHandle?
    private var currentLogDate: String?
    private let logDirectory: URL
    private let maxLogFiles = 7 // Keep 7 days of logs
    private let maxLogSize: UInt64 = 10 * 1024 * 1024 // 10 MB per file

    /// Directory where logs are stored
    public var logDirectoryPath: String {
        logDirectory.path
    }

    private init() {
        // Use ~/Library/Logs/CalendarSync for logs
        let logsDir = fileManager.urls(for: .libraryDirectory, in: .userDomainMask).first!
            .appendingPathComponent("Logs")
            .appendingPathComponent("CalendarSync")
        logDirectory = logsDir

        // Create log directory if needed
        try? fileManager.createDirectory(at: logDirectory, withIntermediateDirectories: true)

        // Clean up old logs on startup
        cleanOldLogs()
    }

    deinit {
        logFileHandle?.closeFile()
    }

    /// Logs a message at the specified level
    public func log(_ level: LogLevel, _ message: String) {
        guard level >= minLevel else { return }

        let timestamp = dateFormatter.string(from: Date())
        let output = "[\(timestamp)] \(level.prefix) \(message)"

        // Track errors
        if level == .error {
            lastErrorMessage = message
            lastErrorTime = Date()
            hasRecentErrors = true
            onError?(message)
        }

        // Print to stdout
        print(output)

        // Write to file
        writeToFile(output)
    }

    /// Clear the error state (call after user acknowledges)
    public func clearErrorState() {
        hasRecentErrors = false
    }

    /// Check if errors are still recent (within 1 hour)
    public func updateErrorState() {
        if let lastTime = lastErrorTime {
            hasRecentErrors = Date().timeIntervalSince(lastTime) < 3600
        }
    }

    private func writeToFile(_ message: String) {
        let today = String(dateFormatter.string(from: Date()).prefix(10)) // YYYY-MM-DD

        // Rotate log file if date changed
        if today != currentLogDate {
            logFileHandle?.closeFile()
            logFileHandle = nil
            currentLogDate = today
            cleanOldLogs()
        }

        // Open log file if needed
        if logFileHandle == nil {
            let logFile = logDirectory.appendingPathComponent("calendarsync-\(today).log")

            if !fileManager.fileExists(atPath: logFile.path) {
                fileManager.createFile(atPath: logFile.path, contents: nil)
            }

            logFileHandle = FileHandle(forWritingAtPath: logFile.path)
            logFileHandle?.seekToEndOfFile()
        }

        // Check file size and rotate if needed
        if let handle = logFileHandle, handle.offsetInFile > maxLogSize {
            handle.closeFile()
            let logFile = logDirectory.appendingPathComponent("calendarsync-\(today).log")
            let rotatedFile = logDirectory.appendingPathComponent("calendarsync-\(today)-\(Int(Date().timeIntervalSince1970)).log")
            try? fileManager.moveItem(at: logFile, to: rotatedFile)
            fileManager.createFile(atPath: logFile.path, contents: nil)
            logFileHandle = FileHandle(forWritingAtPath: logFile.path)
        }

        // Write message
        if let data = (message + "\n").data(using: .utf8) {
            logFileHandle?.write(data)
        }
    }

    private func cleanOldLogs() {
        guard let files = try? fileManager.contentsOfDirectory(at: logDirectory, includingPropertiesForKeys: [.creationDateKey]) else {
            return
        }

        let logFiles = files.filter { $0.pathExtension == "log" }
            .sorted { file1, file2 in
                let date1 = (try? file1.resourceValues(forKeys: [.creationDateKey]).creationDate) ?? Date.distantPast
                let date2 = (try? file2.resourceValues(forKeys: [.creationDateKey]).creationDate) ?? Date.distantPast
                return date1 > date2
            }

        // Keep only maxLogFiles
        for file in logFiles.dropFirst(maxLogFiles) {
            try? fileManager.removeItem(at: file)
        }
    }

    /// Log at debug level
    public func debug(_ message: String) {
        log(.debug, message)
    }

    /// Log at info level
    public func info(_ message: String) {
        log(.info, message)
    }

    /// Log at warning level
    public func warning(_ message: String) {
        log(.warning, message)
    }

    /// Log at error level
    public func error(_ message: String) {
        log(.error, message)
    }
}

/// Convenience global functions for logging
public func logDebug(_ message: String) {
    Logger.shared.debug(message)
}

public func logInfo(_ message: String) {
    Logger.shared.info(message)
}

public func logWarning(_ message: String) {
    Logger.shared.warning(message)
}

public func logError(_ message: String) {
    Logger.shared.error(message)
}
