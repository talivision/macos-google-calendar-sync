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

/// Simple logger with configurable log level
public class Logger {
    /// Shared logger instance
    public static let shared = Logger()

    /// Minimum level to log (messages below this level are ignored)
    public var minLevel: LogLevel = .info

    /// Whether to include timestamps in output
    public var includeTimestamp: Bool = false

    private let dateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm:ss"
        return formatter
    }()

    private init() {}

    /// Logs a message at the specified level
    public func log(_ level: LogLevel, _ message: String) {
        guard level >= minLevel else { return }

        var output = level.prefix
        if includeTimestamp {
            output = "[\(dateFormatter.string(from: Date()))] " + output
        }
        output += " \(message)"

        print(output)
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
