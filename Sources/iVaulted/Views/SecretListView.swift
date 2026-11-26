import SwiftUI
import VaultKit

/// Secrets (non-folder keys) in the selected folder.
struct SecretListView: View {
    @Environment(AppModel.self) private var model
    @State private var searchText = ""

    var body: some View {
        @Bindable var model = model
        Group {
            if let folder = model.selectedFolder {
                let keys = filtered(model.secretKeys(in: folder))
                List(selection: $model.selectedSecret) {
                    ForEach(keys ?? [], id: \.self) { key in
                        Label(key, systemImage: "key")
                            .tag(SecretRef(folder: folder, key: key))
                    }
                }
                .overlay {
                    if keys == nil {
                        ProgressView()
                    } else if keys?.isEmpty == true {
                        ContentUnavailableView(searchText.isEmpty ? "No Secrets" : "No Matches",
                                               systemImage: "key.slash",
                                               description: Text(searchText.isEmpty
                                                                 ? "This folder has no secrets. Subfolders are in the sidebar."
                                                                 : "No secret name contains “\(searchText)”."))
                    }
                }
                .navigationTitle(folder.name)
                .navigationSubtitle(folder.mount.path + folder.path)
            } else {
                ContentUnavailableView("No Folder Selected", systemImage: "folder")
            }
        }
        .searchable(text: $searchText, placement: .toolbar, prompt: "Filter secrets")
    }

    private func filtered(_ keys: [String]?) -> [String]? {
        guard let keys, !searchText.isEmpty else { return keys }
        return keys.filter { $0.localizedCaseInsensitiveContains(searchText) }
    }
}
