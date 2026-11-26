import XCTest
@testable import VaultKit

final class StorageTests: XCTestCase {
    /// Throwaway self-signed test certificate (its private key was discarded).
    static let testCAPEM = """
    -----BEGIN CERTIFICATE-----
    MIIBaTCCARCgAwIBAgIUCEArekHlpdPPU+5tjivaLsEsZBkwCgYIKoZIzj0EAwIw
    GzEZMBcGA1UEAwwQaVZhdWx0ZWQgVGVzdCBDQTAeFw0yNjExMjYwNjUzMDdaFw0z
    NjExMjMwNjUzMDdaMBsxGTAXBgNVBAMMEGlWYXVsdGVkIFRlc3QgQ0EwWTATBgcq
    hkjOPQIBBggqhkjOPQMBBwNCAATTQgg6HHLsbxXAEubMYcKK/DUsQpaXaef6Rhjw
    u21WiQyz7GQyUqDtoyC55H+IMTnTX0FW62BRB9thmgVjsF1FozIwMDAdBgNVHQ4E
    FgQUEsXo0WieMlKb/7imTJWqzLStpnYwDwYDVR0TAQH/BAUwAwEB/zAKBggqhkjO
    PQQDAgNHADBEAiAilyUTQb/blIyXevvSzbAHYxbeOw4b/Zb0SMQ+Bp08xQIgEJZa
    QQ85PIGqZtqPTI+IUkt8EZdu6lUHgG5gwLHJZ7U=
    -----END CERTIFICATE-----

    """

    func testServerStoreRoundTripHasNoCredentials() throws {
        let suite = "ivaulted-tests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = ServerStore(defaults: defaults)
        XCTAssertEqual(store.load(), ServerList())

        var list = ServerList()
        let first = ServerConfig(address: "https://a.example.test:8200", authMethod: .userpass, usernames: ["userpass": "cesar"])
        let second = ServerConfig(address: "https://b.example.test", authMethod: .token, caCertificatePEM: Self.testCAPEM)
        list.upsertAndActivate(first)
        list.upsertAndActivate(second)
        var renamed = first
        renamed.name = "Primary"
        list.upsertAndActivate(renamed)
        store.save(list)

        let loaded = store.load()
        XCTAssertEqual(loaded, list)
        XCTAssertEqual(loaded.servers.count, 2)
        XCTAssertEqual(loaded.active?.name, "Primary")

        let raw = String(decoding: try XCTUnwrap(defaults.data(forKey: ServerStore.defaultsKey)), as: UTF8.self)
        XCTAssertFalse(raw.localizedCaseInsensitiveContains("password"))
        XCTAssertFalse(raw.localizedCaseInsensitiveContains("token\":\""))
    }

    func testCertificateParsingPEMAndDER() throws {
        let der = try Certificates.derCertificates(from: Data(Self.testCAPEM.utf8))
        XCTAssertEqual(der.count, 1)
        XCTAssertEqual(Certificates.subjectSummary(of: der[0]), "iVaulted Test CA")
        XCTAssertEqual(try Certificates.derCertificates(from: der[0]), der)

        let bundle = Certificates.pem(from: der + der)
        XCTAssertEqual(try Certificates.derCertificates(from: Data(bundle.utf8)).count, 2)

        XCTAssertThrowsError(try Certificates.derCertificates(from: Data("not a cert".utf8)))
        let server = ServerConfig(address: "https://x.test", caCertificatePEM: Self.testCAPEM)
        XCTAssertEqual(server.caCertificates(), der)
    }

    func testKeychainRoundTrip() throws {
        let keychain = KeychainStore(service: "com.ivaulted.tests.\(UUID().uuidString)")
        let account = UUID().uuidString
        defer { try? keychain.deleteToken(account: account) }

        XCTAssertNil(try keychain.token(account: account))
        try keychain.saveToken("first", account: account)
        XCTAssertEqual(try keychain.token(account: account), "first")
        try keychain.saveToken("second", account: account)
        XCTAssertEqual(try keychain.token(account: account), "second")
        try keychain.deleteToken(account: account)
        XCTAssertNil(try keychain.token(account: account))
        XCTAssertNoThrow(try keychain.deleteToken(account: account))
    }

    func testJSONValueDisplay() throws {
        let value = try JSONDecoder().decode(JSONValue.self, from: Data(#"{"b":false,"a":1.5,"n":null}"#.utf8))
        XCTAssertEqual(value.displayString, #"{"a":1.5,"b":false,"n":null}"#)
    }
}
