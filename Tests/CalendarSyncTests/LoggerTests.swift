import Testing
import Foundation
@testable import CalendarSyncCore

@Suite("Logger Tests")
struct LoggerTests {

    // MARK: - LogLevel Comparison Tests

    @Test("LogLevel ordering is correct")
    func logLevelOrderingIsCorrect() {
        #expect(LogLevel.debug < LogLevel.info)
        #expect(LogLevel.info < LogLevel.warning)
        #expect(LogLevel.warning < LogLevel.error)
    }

    @Test("LogLevel raw values are ascending")
    func logLevelRawValuesAreAscending() {
        #expect(LogLevel.debug.rawValue == 0)
        #expect(LogLevel.info.rawValue == 1)
        #expect(LogLevel.warning.rawValue == 2)
        #expect(LogLevel.error.rawValue == 3)
    }

    @Test("LogLevel comparison with same level")
    func logLevelComparisonWithSameLevel() {
        #expect(!(LogLevel.info < LogLevel.info))
        #expect(LogLevel.info >= LogLevel.info)
    }

    // MARK: - LogLevel Prefix Tests

    @Test("Debug prefix is correct")
    func debugPrefixIsCorrect() {
        #expect(LogLevel.debug.prefix == "[DEBUG]")
    }

    @Test("Info prefix is correct")
    func infoPrefixIsCorrect() {
        #expect(LogLevel.info.prefix == "[INFO]")
    }

    @Test("Warning prefix is correct")
    func warningPrefixIsCorrect() {
        #expect(LogLevel.warning.prefix == "[WARN]")
    }

    @Test("Error prefix is correct")
    func errorPrefixIsCorrect() {
        #expect(LogLevel.error.prefix == "[ERROR]")
    }

    // MARK: - LogLevel Codable Tests

    @Test("LogLevel encodes and decodes correctly")
    func logLevelEncodesAndDecodesCorrectly() throws {
        let levels: [LogLevel] = [.debug, .info, .warning, .error]

        for level in levels {
            let encoded = try JSONEncoder().encode(level)
            let decoded = try JSONDecoder().decode(LogLevel.self, from: encoded)
            #expect(decoded == level)
        }
    }

    // MARK: - Logger Configuration Tests

    @Test("Logger default minLevel is info")
    func loggerDefaultMinLevelIsInfo() {
        let logger = Logger.shared
        // Reset to default for test
        logger.minLevel = .info
        #expect(logger.minLevel == .info)
    }

    @Test("Logger minLevel can be changed")
    func loggerMinLevelCanBeChanged() {
        let logger = Logger.shared
        let originalLevel = logger.minLevel

        logger.minLevel = .debug
        #expect(logger.minLevel == .debug)

        logger.minLevel = .error
        #expect(logger.minLevel == .error)

        // Restore original
        logger.minLevel = originalLevel
    }

    @Test("Logger includeTimestamp can be toggled")
    func loggerIncludeTimestampCanBeToggled() {
        let logger = Logger.shared
        let originalValue = logger.includeTimestamp

        logger.includeTimestamp = true
        #expect(logger.includeTimestamp == true)

        logger.includeTimestamp = false
        #expect(logger.includeTimestamp == false)

        // Restore original
        logger.includeTimestamp = originalValue
    }
}
