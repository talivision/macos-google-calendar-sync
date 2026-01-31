import Testing
import Foundation
@testable import CalendarSyncCore

@Suite("Keychain Manager Tests")
struct KeychainManagerTests {

    // Use a unique service name to avoid conflicts with real app data
    private let testService = "com.tali.CalendarSync.Tests.\(UUID().uuidString)"

    private func cleanup(account: String) {
        KeychainManager.delete(service: testService, account: account)
    }

    // MARK: - Save and Load Tests

    @Test("Save and load data roundtrip")
    func saveAndLoadDataRoundtrip() {
        let account = "test-roundtrip"
        defer { cleanup(account: account) }

        let testData = "secret-token-12345".data(using: .utf8)!

        let saveResult = KeychainManager.save(data: testData, service: testService, account: account)
        #expect(saveResult == true)

        let loaded = KeychainManager.load(service: testService, account: account)
        #expect(loaded == testData)
    }

    @Test("Save overwrites existing data")
    func saveOverwritesExistingData() {
        let account = "test-overwrite"
        defer { cleanup(account: account) }

        let firstData = "first-value".data(using: .utf8)!
        let secondData = "second-value".data(using: .utf8)!

        KeychainManager.save(data: firstData, service: testService, account: account)
        KeychainManager.save(data: secondData, service: testService, account: account)

        let loaded = KeychainManager.load(service: testService, account: account)
        #expect(loaded == secondData)
    }

    @Test("Load nonexistent account returns nil")
    func loadNonexistentAccountReturnsNil() {
        let loaded = KeychainManager.load(service: testService, account: "nonexistent-account-\(UUID())")
        #expect(loaded == nil)
    }

    // MARK: - Delete Tests

    @Test("Delete removes data")
    func deleteRemovesData() {
        let account = "test-delete"
        defer { cleanup(account: account) }

        let testData = "to-be-deleted".data(using: .utf8)!
        KeychainManager.save(data: testData, service: testService, account: account)

        let deleteResult = KeychainManager.delete(service: testService, account: account)
        #expect(deleteResult == true)

        let loaded = KeychainManager.load(service: testService, account: account)
        #expect(loaded == nil)
    }

    @Test("Delete nonexistent item succeeds")
    func deleteNonexistentItemSucceeds() {
        let result = KeychainManager.delete(service: testService, account: "nonexistent-\(UUID())")
        #expect(result == true)
    }

    // MARK: - Exists Tests

    @Test("Exists returns true for saved item")
    func existsReturnsTrueForSavedItem() {
        let account = "test-exists"
        defer { cleanup(account: account) }

        let testData = "exists-test".data(using: .utf8)!
        KeychainManager.save(data: testData, service: testService, account: account)

        let exists = KeychainManager.exists(service: testService, account: account)
        #expect(exists == true)
    }

    @Test("Exists returns false for nonexistent item")
    func existsReturnsFalseForNonexistentItem() {
        let exists = KeychainManager.exists(service: testService, account: "nonexistent-\(UUID())")
        #expect(exists == false)
    }

    @Test("Exists returns false after delete")
    func existsReturnsFalseAfterDelete() {
        let account = "test-exists-delete"
        defer { cleanup(account: account) }

        let testData = "will-be-deleted".data(using: .utf8)!
        KeychainManager.save(data: testData, service: testService, account: account)

        #expect(KeychainManager.exists(service: testService, account: account) == true)

        KeychainManager.delete(service: testService, account: account)

        #expect(KeychainManager.exists(service: testService, account: account) == false)
    }

    // MARK: - Data Type Tests

    @Test("Save and load binary data")
    func saveAndLoadBinaryData() {
        let account = "test-binary"
        defer { cleanup(account: account) }

        let binaryData = Data([0x00, 0x01, 0x02, 0xFF, 0xFE, 0xFD])

        KeychainManager.save(data: binaryData, service: testService, account: account)
        let loaded = KeychainManager.load(service: testService, account: account)

        #expect(loaded == binaryData)
    }

    @Test("Save and load empty data")
    func saveAndLoadEmptyData() {
        let account = "test-empty"
        defer { cleanup(account: account) }

        let emptyData = Data()

        KeychainManager.save(data: emptyData, service: testService, account: account)
        let loaded = KeychainManager.load(service: testService, account: account)

        #expect(loaded == emptyData)
    }

    @Test("Save and load large data")
    func saveAndLoadLargeData() {
        let account = "test-large"
        defer { cleanup(account: account) }

        // 10KB of random-ish data
        let largeData = Data((0..<10240).map { UInt8($0 % 256) })

        KeychainManager.save(data: largeData, service: testService, account: account)
        let loaded = KeychainManager.load(service: testService, account: account)

        #expect(loaded == largeData)
    }

    @Test("Save and load JSON encoded data")
    func saveAndLoadJSONEncodedData() {
        let account = "test-json"
        defer { cleanup(account: account) }

        struct TokenData: Codable, Equatable {
            let accessToken: String
            let refreshToken: String
            let expiresAt: Date
        }

        let token = TokenData(
            accessToken: "access-123",
            refreshToken: "refresh-456",
            expiresAt: Date(timeIntervalSince1970: 1704067200)
        )

        let encoded = try! JSONEncoder().encode(token)
        KeychainManager.save(data: encoded, service: testService, account: account)

        let loaded = KeychainManager.load(service: testService, account: account)
        #expect(loaded != nil)

        let decoded = try! JSONDecoder().decode(TokenData.self, from: loaded!)
        #expect(decoded == token)
    }

    // MARK: - Multiple Accounts Tests

    @Test("Multiple accounts are independent")
    func multipleAccountsAreIndependent() {
        let account1 = "test-multi-1"
        let account2 = "test-multi-2"
        defer {
            cleanup(account: account1)
            cleanup(account: account2)
        }

        let data1 = "data-for-account-1".data(using: .utf8)!
        let data2 = "data-for-account-2".data(using: .utf8)!

        KeychainManager.save(data: data1, service: testService, account: account1)
        KeychainManager.save(data: data2, service: testService, account: account2)

        let loaded1 = KeychainManager.load(service: testService, account: account1)
        let loaded2 = KeychainManager.load(service: testService, account: account2)

        #expect(loaded1 == data1)
        #expect(loaded2 == data2)

        // Delete one shouldn't affect the other
        KeychainManager.delete(service: testService, account: account1)

        #expect(KeychainManager.load(service: testService, account: account1) == nil)
        #expect(KeychainManager.load(service: testService, account: account2) == data2)
    }
}
