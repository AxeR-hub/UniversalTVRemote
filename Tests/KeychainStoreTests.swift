import XCTest
@testable import UniversalTVRemote

final class KeychainStoreTests: XCTestCase {
    func testSetDataUpdatesExistingAccount() throws {
        let account = "test.keychain.\(UUID().uuidString)"
        defer { KeychainStore.remove(account: account) }

        let firstValue = Data("first-secret".utf8)
        let secondValue = Data("updated-secret".utf8)

        try KeychainStore.setData(firstValue, account: account)
        XCTAssertEqual(KeychainStore.getData(account: account), firstValue)

        try KeychainStore.setData(secondValue, account: account)
        XCTAssertEqual(KeychainStore.getData(account: account), secondValue)
    }

    func testSetStringRoundTripsUnicode() throws {
        let account = "test.keychain.string.\(UUID().uuidString)"
        defer { KeychainStore.remove(account: account) }

        let value = "Телевизор — гостиная 📺"
        try KeychainStore.setString(value, account: account)

        XCTAssertEqual(KeychainStore.getString(account: account), value)
    }

    func testRemoveIsIdempotent() throws {
        let account = "test.keychain.remove.\(UUID().uuidString)"
        try KeychainStore.setString("temporary", account: account)

        KeychainStore.remove(account: account)
        KeychainStore.remove(account: account)

        XCTAssertNil(KeychainStore.getData(account: account))
    }
}
