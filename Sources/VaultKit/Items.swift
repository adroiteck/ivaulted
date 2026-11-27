import Foundation

/// The kinds of items iVaulted creates. Stored in KV `custom_metadata` so lists can be shown
/// without reading any secret data.
public enum ItemType: String, CaseIterable, Codable, Sendable, Identifiable {
    case login
    case secureNote = "note"
    case apiKey = "api_key"
    case card
    case sshKey = "ssh_key"
    case identity

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .login: return "Login"
        case .secureNote: return "Secure Note"
        case .apiKey: return "API Key"
        case .card: return "Card"
        case .sshKey: return "SSH Key"
        case .identity: return "Identity"
        }
    }

    public var pluralLabel: String {
        switch self {
        case .login: return "Logins"
        case .secureNote: return "Secure Notes"
        case .apiKey: return "API Keys"
        case .card: return "Cards"
        case .sshKey: return "SSH Keys"
        case .identity: return "Identities"
        }
    }

    public var systemImage: String {
        switch self {
        case .login: return "person.badge.key"
        case .secureNote: return "note.text"
        case .apiKey: return "key.horizontal"
        case .card: return "creditcard"
        case .sshKey: return "terminal"
        case .identity: return "person.text.rectangle"
        }
    }

    /// Fields in display order. Keys are the KV data keys.
    public var fields: [FieldSpec] {
        switch self {
        case .login:
            return [.init("username", "Username", .text), .init("password", "Password", .password),
                    .init("url", "Website", .url), .init("notes", "Notes", .multiline)]
        case .secureNote:
            return [.init("notes", "Note", .secretMultiline)]
        case .apiKey:
            return [.init("key_id", "Key ID", .text), .init("api_key", "API key", .secret),
                    .init("url", "Website", .url), .init("notes", "Notes", .multiline)]
        case .card:
            return [.init("cardholder", "Cardholder", .text), .init("number", "Number", .secret),
                    .init("expiry", "Expiry (MM/YY)", .text), .init("cvv", "Security code", .secret),
                    .init("pin", "PIN", .secret), .init("notes", "Notes", .multiline)]
        case .sshKey:
            return [.init("private_key", "Private key", .secretMultiline), .init("public_key", "Public key", .multiline),
                    .init("passphrase", "Passphrase", .password), .init("notes", "Notes", .multiline)]
        case .identity:
            return [.init("first_name", "First name", .text), .init("last_name", "Last name", .text),
                    .init("email", "Email", .text), .init("phone", "Phone", .text),
                    .init("company", "Company", .text), .init("address", "Address", .multiline),
                    .init("national_id", "ID number", .secret), .init("notes", "Notes", .multiline)]
        }
    }
}

public enum FieldKind: Sendable, Equatable {
    case text
    case url
    case multiline
    /// Masked by default.
    case secret
    /// Masked by default; the password generator is offered.
    case password
    /// Masked by default, multi-line.
    case secretMultiline

    public var isSecret: Bool { self == .secret || self == .password || self == .secretMultiline }
    public var isMultiline: Bool { self == .multiline || self == .secretMultiline }
}

public struct FieldSpec: Sendable, Equatable, Identifiable {
    public let key: String
    public let label: String
    public let kind: FieldKind
    public var id: String { key }

    public init(_ key: String, _ label: String, _ kind: FieldKind) {
        self.key = key
        self.label = label
        self.kind = kind
    }
}

/// Keys iVaulted writes into KV v2 `custom_metadata`.
public enum ItemMetadataKey {
    public static let type = "ivaulted-type"
    public static let title = "ivaulted-title"
    /// Website host only, for badges and search (never a full URL with credentials or paths).
    public static let website = "ivaulted-website"
    /// RFC 3339 time it was moved to the Recycle Bin; empty when not deleted.
    public static let deletedAt = "ivaulted-deleted-at"
    /// The version that was soft-deleted, to undelete on restore.
    public static let deletedVersion = "ivaulted-deleted-version"

    /// Vault limit for a custom_metadata value.
    static let maxValueBytes = 512
}

/// An item (or any KV secret) as shown in lists: built from metadata only.
public struct ItemSummary: Sendable, Hashable, Identifiable {
    public let mount: KVMount
    /// Path within the mount, e.g. `logins/github-3fa1c2`.
    public let path: String
    /// `nil` for secrets not created by iVaulted.
    public let type: ItemType?
    public let title: String
    public let website: String?
    /// When iVaulted moved it to the Recycle Bin.
    public let deletedAt: Date?
    /// The current version is deleted (by iVaulted or another client).
    public let isCurrentVersionDeleted: Bool
    public let currentVersion: Int
    public let updatedTime: Date?
    public let customMetadata: [String: String]

    public var id: String { mount.path + path }
    public var key: String { String(path.split(separator: "/").last ?? Substring(path)) }
    public var isInRecycleBin: Bool { deletedAt != nil || isCurrentVersionDeleted }

    public init(mount: KVMount, path: String, metadata: SecretMetadata?) {
        self.mount = mount
        self.path = path
        let custom = metadata?.customMetadata ?? [:]
        customMetadata = custom
        type = custom[ItemMetadataKey.type].flatMap(ItemType.init(rawValue:))
        let key = String(path.split(separator: "/").last ?? Substring(path))
        let title = custom[ItemMetadataKey.title]?.trimmingCharacters(in: .whitespaces) ?? ""
        self.title = title.isEmpty ? key : title
        let website = custom[ItemMetadataKey.website] ?? ""
        self.website = website.isEmpty ? nil : website
        deletedAt = VaultTime.parse(custom[ItemMetadataKey.deletedAt])
        isCurrentVersionDeleted = metadata?.current.map { $0.isDeleted || $0.destroyed } ?? false
        currentVersion = metadata?.currentVersion ?? 0
        updatedTime = metadata?.updatedTime
    }
}

/// Editable contents of an item.
public struct ItemDraft: Sendable, Equatable {
    public struct Field: Sendable, Equatable, Identifiable {
        public var id = UUID()
        public var key: String
        public var value: String
        /// The original non-string JSON value, kept when the text is not edited.
        var original: JSONValue?

        public init(key: String, value: String) {
            self.key = key
            self.value = value
        }

        init(key: String, json: JSONValue) {
            self.key = key
            value = json.displayString
            if case .string = json { original = nil } else { original = json }
        }

        var jsonValue: JSONValue {
            if let original, original.displayString == value { return original }
            return .string(value)
        }

        public static func == (lhs: Field, rhs: Field) -> Bool { lhs.key == rhs.key && lhs.value == rhs.value }
    }

    /// `nil` edits the secret as plain key/value pairs.
    public var type: ItemType?
    public var title: String
    /// Typed fields (in the type's order), then custom fields.
    public var fields: [Field]

    public init(type: ItemType?, title: String = "", fields: [Field]? = nil) {
        self.type = type
        self.title = title
        self.fields = fields ?? (type?.fields.map { Field(key: $0.key, value: "") } ?? [])
    }

    /// Builds a draft from a secret and its summary. Unknown keys become custom fields.
    public init(secret: Secret, summary: ItemSummary) {
        type = summary.type
        title = summary.type == nil ? summary.key : summary.title
        var remaining = secret.fields
        var fields: [Field] = []
        for spec in summary.type?.fields ?? [] {
            fields.append(remaining.removeValue(forKey: spec.key).map { Field(key: spec.key, json: $0) }
                          ?? Field(key: spec.key, value: ""))
        }
        for key in remaining.keys.sorted() {
            fields.append(Field(key: key, json: remaining[key]!))
        }
        self.fields = fields
    }

    public func value(_ key: String) -> String {
        fields.first { $0.key == key }?.value ?? ""
    }

    public var specKeys: Set<String> { Set(type?.fields.map(\.key) ?? []) }

    /// KV data to write. Empty typed fields are left out; custom fields need a non-empty key.
    public func dataPayload() -> [String: JSONValue] {
        var data: [String: JSONValue] = [:]
        for field in fields {
            let key = field.key.trimmingCharacters(in: .whitespaces)
            guard !key.isEmpty else { continue }
            if specKeys.contains(key) && field.value.isEmpty { continue }
            data[key] = field.jsonValue
        }
        return data
    }

    /// Problems that block saving.
    public var validationErrors: [String] {
        var errors: [String] = []
        if type != nil && title.trimmingCharacters(in: .whitespaces).isEmpty { errors.append("Enter a title.") }
        let keys = fields.map { $0.key.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        if Set(keys).count != keys.count { errors.append("Field names must be unique.") }
        if dataPayload().isEmpty { errors.append("Add at least one value.") }
        return errors
    }

    /// The website host for badges, e.g. `github.com`.
    public var websiteHost: String? {
        let raw = value("url").trimmingCharacters(in: .whitespaces)
        guard !raw.isEmpty else { return nil }
        let withScheme = raw.contains("://") ? raw : "https://" + raw
        guard let host = URL(string: withScheme)?.host(), !host.isEmpty else { return nil }
        return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
    }

    /// custom_metadata to write: iVaulted keys updated, other keys preserved.
    public func customMetadata(merging existing: [String: String] = [:]) -> [String: String] {
        var metadata = existing
        guard let type else { return metadata }
        metadata[ItemMetadataKey.type] = type.rawValue
        metadata[ItemMetadataKey.title] = Self.truncated(title.trimmingCharacters(in: .whitespaces))
        metadata[ItemMetadataKey.website] = websiteHost.map(Self.truncated) ?? ""
        if metadata[ItemMetadataKey.deletedAt] == nil { metadata[ItemMetadataKey.deletedAt] = "" }
        return metadata
    }

    static func truncated(_ value: String) -> String {
        var result = value
        while result.utf8.count > ItemMetadataKey.maxValueBytes { result.removeLast() }
        return result
    }

    /// A readable, unique KV key for a new item: `github-com-3fa1c2`.
    public static func makeKey(title: String, suffix: String = String(UUID().uuidString.prefix(6)).lowercased()) -> String {
        let allowed = CharacterSet.alphanumerics
        let slug = title.lowercased().folding(options: [.diacriticInsensitive], locale: nil)
            .unicodeScalars.map { allowed.contains($0) && $0.isASCII ? Character($0) : "-" }
        let collapsed = String(slug).split(separator: "-").joined(separator: "-")
        let base = String(collapsed.prefix(40))
        return base.isEmpty ? "item-\(suffix)" : "\(base)-\(suffix)"
    }
}

// MARK: - Quick search

extension ItemType {
    /// The field quick search copies with ↩ (password, API key, card number…).
    public var secretFieldKey: String {
        switch self {
        case .login: return "password"
        case .secureNote: return "notes"
        case .apiKey: return "api_key"
        case .card: return "number"
        case .sshKey: return "private_key"
        case .identity: return "national_id"
        }
    }

    /// The field quick search copies with ⌘↩ (username, key ID, cardholder, email…).
    public var identifierFieldKey: String? {
        switch self {
        case .login: return "username"
        case .secureNote: return nil
        case .apiKey: return "key_id"
        case .card: return "cardholder"
        case .sshKey: return "public_key"
        case .identity: return "email"
        }
    }
}

public enum QuickSearch {
    static let genericSecretKeys = ["password", "secret", "token", "api_key", "apikey", "key", "value", "pass"]
    static let genericIdentifierKeys = ["username", "user", "login", "email", "client_id", "key_id", "id"]

    /// The value to copy from `secret` and a label for it, or `nil` if the item has no such field.
    public static func value(in secret: Secret, type: ItemType?, wantSecret: Bool) -> (label: String, value: String)? {
        if let type {
            guard let key = wantSecret ? type.secretFieldKey : type.identifierFieldKey,
                  let value = secret.fields[key]?.displayString, !value.isEmpty else { return nil }
            let label = type.fields.first { $0.key == key }?.label.lowercased() ?? key
            return (label, value)
        }
        let preferred = wantSecret ? genericSecretKeys : genericIdentifierKeys
        let lowered = Dictionary(secret.fields.map { ($0.key.lowercased(), $0.key) }, uniquingKeysWith: { first, _ in first })
        for candidate in preferred {
            if let key = lowered[candidate], let value = secret.fields[key]?.displayString, !value.isEmpty {
                return (key, value)
            }
        }
        // A secret with a single field: copy it as the secret.
        if wantSecret, secret.fields.count == 1, let (key, value) = secret.fields.first {
            return (key, value.displayString)
        }
        return nil
    }

    /// Items matching `query`, best first: title prefix, word prefix, title contains, website/key contains.
    public static func rank(_ items: [ItemSummary], query: String, limit: Int = 50) -> [ItemSummary] {
        let q = query.trimmingCharacters(in: .whitespaces).lowercased()
        let candidates = items.filter { !$0.isInRecycleBin }
        guard !q.isEmpty else {
            return Array(candidates.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }.prefix(limit))
        }
        func score(_ item: ItemSummary) -> Int? {
            let title = item.title.lowercased()
            if title == q { return 0 }
            if title.hasPrefix(q) { return 1 }
            if title.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).contains(where: { $0.hasPrefix(q) }) { return 2 }
            if title.contains(q) { return 3 }
            if let website = item.website?.lowercased(), website.contains(q) { return 4 }
            if item.key.lowercased().contains(q) { return 5 }
            return nil
        }
        var scored: [(item: ItemSummary, score: Int)] = []
        for item in candidates {
            if let value = score(item) { scored.append((item, value)) }
        }
        scored.sort { lhs, rhs in
            if lhs.score != rhs.score { return lhs.score < rhs.score }
            return lhs.item.title.localizedStandardCompare(rhs.item.title) == .orderedAscending
        }
        return Array(scored.prefix(limit).map(\.item))
    }
}
