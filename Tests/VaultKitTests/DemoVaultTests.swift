import XCTest
@testable import VaultKit

/// The DEBUG demo vault used for screenshots must behave like the real KV v2 paths the app uses.
final class DemoVaultTests: XCTestCase {
    func testSampleVaultServesSignInAndItems() async throws {
        let vault = DemoVault.sample()
        let client = try VaultClient(addressString: "https://vault.demo.invalid", token: "demo",
                                     session: DemoVault.session(for: vault))
        let identity = try await client.lookupSelf()
        XCTAssertEqual(identity.displayName, "demo")
        let mounts = try await client.listKVMounts()
        XCTAssertEqual(mounts, [KVMount(path: "secret/", version: 2, description: "Demo key/value store")])
        let health = try await client.health()
        XCTAssertFalse(health.sealed)

        let items = try await ItemService(client: client).summaries(mount: mounts[0], folder: "logins/")
        XCTAssertEqual(items.count, 11)
        XCTAssertEqual(Set(items.compactMap(\.type)), Set(ItemType.allCases))
        XCTAssertEqual(items.filter(\.isInRecycleBin).map(\.title), ["Old Forum"])
        XCTAssertEqual(items.filter { $0.type == nil }.map(\.title), ["legacy-db"])
        let github = try XCTUnwrap(items.first { $0.title == "GitHub" })
        XCTAssertEqual(github.currentVersion, 3)
        XCTAssertEqual(github.website, "github.com")
        let secret = try await ItemService(client: client).read(github)
        XCTAssertEqual(secret.fields["username"], .string("octo-demo"))
    }
}
