import Foundation

/// Password-manager operations on top of KV v2: list with metadata, create, edit, versions,
/// Recycle Bin (soft delete) and permanent deletion.
public struct ItemService: Sendable {
    public let client: VaultClient
    /// Parallel metadata requests when listing a folder.
    public var maxConcurrentRequests = 8

    public init(client: VaultClient) {
        self.client = client
    }

    // MARK: - Listing

    /// Summaries of the secrets directly in `folder` (no subfolders), from metadata only.
    /// If metadata cannot be read (KV v1 or no permission), the key name is used.
    public func summaries(mount: KVMount, folder: String) async throws -> [ItemSummary] {
        let keys = try await client.list(mount: mount, path: folder).filter { !$0.hasSuffix("/") }
        let paths = keys.map { folder + $0 }
        guard mount.version == 2 else { return paths.map { ItemSummary(mount: mount, path: $0, metadata: nil) } }

        var results: [Int: ItemSummary] = [:]
        try await withThrowingTaskGroup(of: (Int, ItemSummary).self) { group in
            var next = 0
            func addNext() {
                guard next < paths.count else { return }
                let index = next
                let path = paths[index]
                next += 1
                group.addTask {
                    let metadata = try? await client.metadata(mount: mount, path: path)
                    return (index, ItemSummary(mount: mount, path: path, metadata: metadata))
                }
            }
            for _ in 0..<min(maxConcurrentRequests, paths.count) { addNext() }
            while let (index, summary) = try await group.next() {
                results[index] = summary
                addNext()
            }
        }
        return paths.indices.compactMap { results[$0] }
    }

    // MARK: - Reading

    public func read(_ item: ItemSummary, version: Int? = nil) async throws -> Secret {
        try await client.read(mount: item.mount, path: item.path, version: version)
    }

    public func versions(_ item: ItemSummary) async throws -> [SecretVersion] {
        try await client.metadata(mount: item.mount, path: item.path).versions
    }

    // MARK: - Writing

    /// Creates a new item at `<folder><slug>`. Fails rather than overwrite an existing secret.
    @discardableResult
    public func create(_ draft: ItemDraft, mount: KVMount, folder: String) async throws -> ItemSummary {
        let normalizedFolder = folder.isEmpty || folder.hasSuffix("/") ? folder : folder + "/"
        let path = normalizedFolder + ItemDraft.makeKey(title: draft.title)
        try await client.writeData(mount: mount, path: path, data: draft.dataPayload(), cas: 0)
        let metadata = draft.customMetadata()
        if !metadata.isEmpty {
            try await client.writeCustomMetadata(mount: mount, path: path, metadata)
        }
        return try await summary(mount: mount, path: path)
    }

    /// Saves `draft` as a new version. Uses check-and-set so a concurrent change is not overwritten.
    @discardableResult
    public func update(_ item: ItemSummary, with draft: ItemDraft) async throws -> ItemSummary {
        try await client.writeData(mount: item.mount, path: item.path, data: draft.dataPayload(), cas: item.currentVersion)
        let current = try await client.metadata(mount: item.mount, path: item.path).customMetadata
        let metadata = draft.customMetadata(merging: current)
        if metadata != current {
            try await client.writeCustomMetadata(mount: item.mount, path: item.path, metadata)
        }
        return try await summary(mount: item.mount, path: item.path)
    }

    /// Writes the data of an older version as a new version.
    @discardableResult
    public func restoreVersion(_ item: ItemSummary, version: Int) async throws -> ItemSummary {
        let old = try await client.read(mount: item.mount, path: item.path, version: version)
        guard !old.isDeleted else {
            throw VaultError.http(status: 400, messages: ["Version \(version) is deleted or destroyed and cannot be restored."])
        }
        try await client.writeData(mount: item.mount, path: item.path, data: old.fields, cas: item.currentVersion)
        return try await summary(mount: item.mount, path: item.path)
    }

    // MARK: - Recycle Bin

    /// Soft-deletes the current version and records when, so it can be restored or pruned later.
    public func moveToRecycleBin(_ item: ItemSummary, now: Date = Date()) async throws {
        let metadata = try await client.metadata(mount: item.mount, path: item.path)
        var custom = metadata.customMetadata
        custom[ItemMetadataKey.deletedAt] = VaultTime.format(now)
        custom[ItemMetadataKey.deletedVersion] = String(metadata.currentVersion)
        // Metadata first: if it cannot be written, nothing is deleted.
        try await client.writeCustomMetadata(mount: item.mount, path: item.path, custom)
        try await client.deleteLatestVersion(mount: item.mount, path: item.path)
    }

    /// Undeletes the version that was moved to the Recycle Bin.
    public func restoreFromRecycleBin(_ item: ItemSummary) async throws {
        let metadata = try await client.metadata(mount: item.mount, path: item.path)
        var custom = metadata.customMetadata
        let version = Int(custom[ItemMetadataKey.deletedVersion] ?? "") ?? metadata.currentVersion
        try await client.undelete(mount: item.mount, path: item.path, versions: [version])
        if custom[ItemMetadataKey.deletedAt] != nil || custom[ItemMetadataKey.deletedVersion] != nil {
            // Cleared with empty values (works whether Vault replaces or merges custom_metadata).
            custom[ItemMetadataKey.deletedAt] = ""
            custom[ItemMetadataKey.deletedVersion] = ""
            try await client.writeCustomMetadata(mount: item.mount, path: item.path, custom)
        }
    }

    /// Permanently deletes every version and the metadata. Cannot be undone.
    public func deletePermanently(_ item: ItemSummary) async throws {
        try await client.deleteAllVersions(mount: item.mount, path: item.path)
    }

    /// Items iVaulted moved to the Recycle Bin more than `days` days before `now`.
    /// Items deleted by other clients are never pruned. `days <= 0` disables pruning.
    public static func expired(_ items: [ItemSummary], olderThanDays days: Int, now: Date = Date()) -> [ItemSummary] {
        guard days > 0 else { return [] }
        let cutoff = now.addingTimeInterval(-Double(days) * 86_400)
        return items.filter { item in
            guard let deletedAt = item.deletedAt, item.isCurrentVersionDeleted else { return false }
            return deletedAt < cutoff
        }
    }

    /// Permanently deletes expired Recycle Bin items in `folder`. Returns what was deleted.
    @discardableResult
    public func pruneRecycleBin(mount: KVMount, folder: String, olderThanDays days: Int, now: Date = Date()) async throws -> [ItemSummary] {
        guard days > 0, mount.version == 2 else { return [] }
        let expired = Self.expired(try await summaries(mount: mount, folder: folder), olderThanDays: days, now: now)
        for item in expired {
            try await deletePermanently(item)
        }
        return expired
    }

    // MARK: - Helpers

    public func summary(mount: KVMount, path: String) async throws -> ItemSummary {
        ItemSummary(mount: mount, path: path, metadata: try await client.metadata(mount: mount, path: path))
    }
}
