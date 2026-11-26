import SwiftUI

struct PlaceholderItem: Identifiable, Hashable {
    let id = UUID()
    let name: String
    let path: String
}

struct ContentView: View {
    private let items: [PlaceholderItem] = [
        .init(name: "Example login", path: "kv/example/login"),
        .init(name: "Example API key", path: "kv/example/api-key"),
    ]
    @State private var selection: PlaceholderItem?

    var body: some View {
        NavigationSplitView {
            List(items, selection: $selection) { item in
                Label(item.name, systemImage: "key")
                    .tag(item)
            }
            .navigationTitle("iVaulted")
        } detail: {
            if let selection {
                VStack(alignment: .leading, spacing: 8) {
                    Text(selection.name).font(.title)
                    Text(selection.path).font(.body.monospaced()).foregroundStyle(.secondary)
                    Spacer()
                }
                .padding()
                .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                ContentUnavailableView("No item selected", systemImage: "lock",
                                       description: Text("Not connected to a Vault server yet."))
            }
        }
    }
}

#Preview {
    ContentView()
}
