import XCTest
@testable import VaultKit

final class QuickSearchTests: XCTestCase {
    private let mount = KVMount(path: "secret/", version: 2)

    private func secret(_ fields: [String: String]) -> Secret {
        Secret(mount: mount, path: "x", fields: fields.mapValues { .string($0) }, version: 1, createdTime: nil, isDeleted: false)
    }

    private func item(_ title: String, website: String? = nil, deleted: Bool = false, key: String? = nil) -> ItemSummary {
        var custom = [ItemMetadataKey.type: "login", ItemMetadataKey.title: title]
        if let website { custom[ItemMetadataKey.website] = website }
        if deleted { custom[ItemMetadataKey.deletedAt] = "2026-11-01T00:00:00Z" }
        let metadata = SecretMetadata(currentVersion: 1, createdTime: nil, updatedTime: nil, customMetadata: custom,
                                      versions: [SecretVersion(version: 1, createdTime: nil,
                                                               deletionTime: deleted ? Date() : nil, destroyed: false)])
        return ItemSummary(mount: mount, path: "logins/" + (key ?? title.lowercased()), metadata: metadata)
    }

    func testTypedItemsCopyTheirFields() {
        let login = secret(["username": "me@example.com", "password": "pw", "url": "x"])
        XCTAssertEqual(QuickSearch.value(in: login, type: .login, wantSecret: true)?.value, "pw")
        XCTAssertEqual(QuickSearch.value(in: login, type: .login, wantSecret: true)?.label, "password")
        XCTAssertEqual(QuickSearch.value(in: login, type: .login, wantSecret: false)?.value, "me@example.com")

        let card = secret(["number": "4111", "cardholder": "C"])
        XCTAssertEqual(QuickSearch.value(in: card, type: .card, wantSecret: true)?.value, "4111")
        XCTAssertEqual(QuickSearch.value(in: card, type: .card, wantSecret: false)?.value, "C")
        XCTAssertEqual(QuickSearch.value(in: secret(["api_key": "k"]), type: .apiKey, wantSecret: true)?.value, "k")
        XCTAssertNil(QuickSearch.value(in: secret(["notes": "n"]), type: .secureNote, wantSecret: false))
        XCTAssertNil(QuickSearch.value(in: secret(["username": "u"]), type: .login, wantSecret: true), "empty password: nothing to copy")
        for type in ItemType.allCases {
            XCTAssertTrue(type.fields.contains { $0.key == type.secretFieldKey }, "\(type)")
            if let id = type.identifierFieldKey { XCTAssertTrue(type.fields.contains { $0.key == id }, "\(type)") }
        }
    }

    func testGenericSecretsUseCommonKeyNames() {
        XCTAssertEqual(QuickSearch.value(in: secret(["DB_PASSWORD": "a", "Password": "b"]), type: nil, wantSecret: true)?.value, "b")
        XCTAssertEqual(QuickSearch.value(in: secret(["token": "t", "user": "u"]), type: nil, wantSecret: true)?.value, "t")
        XCTAssertEqual(QuickSearch.value(in: secret(["token": "t", "user": "u"]), type: nil, wantSecret: false)?.value, "u")
        XCTAssertEqual(QuickSearch.value(in: secret(["only": "v"]), type: nil, wantSecret: true)?.value, "v")
        XCTAssertNil(QuickSearch.value(in: secret(["a": "1", "b": "2"]), type: nil, wantSecret: true))
    }

    func testRanking() {
        let items = [item("Git Server", key: "gs"), item("GitHub", website: "github.com"), item("Work Github Enterprise"),
                     item("Digital Ocean"), item("Bank", website: "mybank.com"), item("GitLab Old", deleted: true)]
        XCTAssertEqual(QuickSearch.rank(items, query: "git").map(\.title),
                       ["Git Server", "GitHub", "Work Github Enterprise", "Digital Ocean"])
        XCTAssertEqual(QuickSearch.rank(items, query: "github").map(\.title), ["GitHub", "Work Github Enterprise"])
        XCTAssertEqual(QuickSearch.rank(items, query: "mybank").map(\.title), ["Bank"], "website matches")
        XCTAssertEqual(QuickSearch.rank(items, query: "").count, 5, "empty query lists all but the Recycle Bin")
        XCTAssertEqual(QuickSearch.rank(items, query: "", limit: 2).count, 2)
        XCTAssertTrue(QuickSearch.rank(items, query: "gitlab").isEmpty, "Recycle Bin items are not offered")
    }

    func testShortcutDisplay() {
        XCTAssertEqual(KeyShortcut.defaultQuickSearch.displayString, "⌥⌘Space")
        XCTAssertEqual(KeyShortcut(keyCode: 35, command: true, control: true, shift: true).displayString, "⌃⇧⌘P")
        XCTAssertFalse(KeyShortcut(keyCode: 35, shift: true).hasModifier)
    }
}
