import SwiftUI
import VaultKit

/// Items (save folder by type), the Recycle Bin, and every KV mount with lazily loaded folders.
struct SidebarView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        List(selection: $model.sidebarSelection) {
            if model.phase == .signedIn {
                Section("Items") {
                    Label("All Items", systemImage: "square.grid.2x2")
                        .tag(SidebarItem.allItems)
                    ForEach(ItemType.allCases) { type in
                        Label(type.pluralLabel, systemImage: type.systemImage)
                            .badge(model.count(of: type))
                            .tag(SidebarItem.type(type))
                    }
                    Label("Recycle Bin", systemImage: "trash")
                        .badge(model.recycleBinCount)
                        .tag(SidebarItem.recycleBin)
                }
                Section {
                    ForEach(model.mounts) { mount in
                        FolderRow(folder: FolderRef(mount: mount, path: ""), systemImage: "cylinder.split.1x2")
                    }
                } header: {
                    Text("Secrets Engines")
                } footer: {
                    if model.usingFallbackMount {
                        Text("Your token cannot list mounts, so the default secret/ mount is shown.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
        .listStyle(.sidebar)
        .navigationTitle(model.activeServer?.displayName ?? "iVaulted")
    }
}

private struct FolderRow: View {
    @Environment(AppModel.self) private var model
    let folder: FolderRef
    var systemImage = "folder"
    @State private var isExpanded = false

    var body: some View {
        let children = model.subfolders(of: folder)
        if let children, children.isEmpty {
            label
        } else {
            DisclosureGroup(isExpanded: $isExpanded) {
                ForEach(children ?? [], id: \.self) { child in
                    FolderRow(folder: child)
                }
            } label: {
                label
            }
            .onChange(of: isExpanded) { _, expanded in
                if expanded && children == nil {
                    Task { await model.loadListing(folder) }
                }
            }
        }
    }

    private var label: some View {
        Label(folder.name, systemImage: systemImage)
            .tag(SidebarItem.folder(folder))
            .help(folder.mount.path + folder.path)
    }
}
