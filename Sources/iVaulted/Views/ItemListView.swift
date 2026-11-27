import SwiftUI
import VaultKit

/// Items for the sidebar selection, filterable, with a "New Item" menu.
struct ItemListView: View {
    @Environment(AppModel.self) private var model
    @Binding var editorRequest: EditorRequest?
    @State private var searchText = ""

    var body: some View {
        @Bindable var model = model
        let items = filtered(model.currentItems)
        List(selection: $model.selectedItemID) {
            ForEach(items ?? []) { item in
                ItemRow(item: item, showsDeleted: model.sidebarSelection != .recycleBin)
                    .tag(item.id)
            }
        }
        .overlay { overlay(items) }
        .navigationTitle(title)
        .navigationSubtitle(subtitle)
        .searchable(text: $searchText, placement: .toolbar, prompt: "Search items")
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Menu {
                    ForEach(ItemType.allCases) { type in
                        Button {
                            editorRequest = .new(type)
                        } label: {
                            Label(type.label, systemImage: type.systemImage)
                        }
                    }
                } label: {
                    Label("New Item", systemImage: "plus")
                } primaryAction: {
                    editorRequest = .new(.login)
                }
                .disabled(model.phase != .signedIn)
                .help("New login (click) or choose a type (hold)")
            }
        }
    }

    @ViewBuilder
    private func overlay(_ items: [ItemSummary]?) -> some View {
        if model.phase != .signedIn {
            EmptyView()
        } else if items == nil {
            ProgressView()
        } else if items?.isEmpty == true {
            if !searchText.isEmpty {
                ContentUnavailableView.search(text: searchText)
            } else if model.sidebarSelection == .recycleBin {
                ContentUnavailableView("Recycle Bin Is Empty", systemImage: "trash",
                                       description: Text(retentionText))
            } else if case .folder = model.sidebarSelection {
                ContentUnavailableView("No Secrets", systemImage: "key.slash",
                                       description: Text("This folder has no secrets. Subfolders are in the sidebar."))
            } else {
                ContentUnavailableView {
                    Label("No Items Yet", systemImage: "key")
                } description: {
                    Text("New items are saved in \(model.saveFolder.mount.path)\(model.saveFolder.path)")
                } actions: {
                    Button("New Login") { editorRequest = .new(.login) }
                        .buttonStyle(.glassProminent)
                }
            }
        }
    }

    private var retentionText: String {
        let days = model.settings.recycleBinRetentionDays
        return days > 0 ? "Deleted items stay here for \(days) days, then they are permanently deleted."
                        : "Deleted items stay here until you delete them permanently."
    }

    private var title: String {
        switch model.sidebarSelection {
        case .allItems: return "All Items"
        case .type(let type): return type.pluralLabel
        case .recycleBin: return "Recycle Bin"
        case .folder(let folder): return folder.name
        case nil: return "iVaulted"
        }
    }

    private var subtitle: String {
        guard let folder = model.currentFolder else { return "" }
        return folder.mount.path + folder.path
    }

    private func filtered(_ items: [ItemSummary]?) -> [ItemSummary]? {
        let query = searchText.trimmingCharacters(in: .whitespaces)
        guard let items, !query.isEmpty else { return items }
        return items.filter {
            $0.title.localizedCaseInsensitiveContains(query)
                || ($0.website?.localizedCaseInsensitiveContains(query) ?? false)
                || $0.key.localizedCaseInsensitiveContains(query)
        }
    }
}

private struct ItemRow: View {
    let item: ItemSummary
    let showsDeleted: Bool

    var body: some View {
        HStack(spacing: 12) {
            ItemIcon(type: item.type, website: item.website, size: 34)
            VStack(alignment: .leading, spacing: 2) {
                Text(item.title)
                    .font(.body.weight(.medium))
                    .lineLimit(1)
                    .strikethrough(showsDeleted && item.isInRecycleBin)
                Text(subtitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 4)
            if item.type == nil {
                Text("KV")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 5).padding(.vertical, 1)
                    .glassEffect(.regular, in: .capsule)
                    .help("A secret created outside iVaulted")
            }
        }
        .padding(.vertical, 4)
    }

    private var subtitle: String {
        if let deletedAt = item.deletedAt { return "Deleted \(deletedAt.shortRelative)" }
        if item.isCurrentVersionDeleted { return "Deleted outside iVaulted" }
        if let website = item.website { return website }
        return item.type?.label ?? item.key
    }
}

/// What the editor sheet should open.
enum EditorRequest: Identifiable {
    case new(ItemType)
    case edit(ItemSummary, Secret)

    var id: String {
        switch self {
        case .new(let type): return "new-\(type.rawValue)"
        case .edit(let item, _): return "edit-\(item.id)"
        }
    }
}
