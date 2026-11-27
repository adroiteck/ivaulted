import SwiftUI
import VaultKit

struct RootView: View {
    @Environment(AppModel.self) private var model
    @State private var editorRequest: EditorRequest?

    var body: some View {
        if model.phase == .locked {
            LockView()
        } else {
            mainView
        }
    }

    private var mainView: some View {
        @Bindable var model = model
        return NavigationSplitView {
            SidebarView()
                .navigationSplitViewColumnWidth(min: 200, ideal: 240)
        } content: {
            ItemListView(editorRequest: $editorRequest)
                .navigationSplitViewColumnWidth(min: 240, ideal: 300)
        } detail: {
            if let item = model.selectedItem {
                ItemDetailView(item: item, editorRequest: $editorRequest)
                    .id(item.id)
            } else {
                ContentUnavailableView(
                    model.phase == .signedIn ? "No Item Selected" : "Not Signed In",
                    systemImage: model.phase == .signedIn ? "key" : "lock",
                    description: Text(model.phase == .signedIn
                                      ? "Choose an item to see its details."
                                      : "Sign in to a Vault server to see your items."))
            }
        }
        .toolbar { AccountToolbar() }
        .sheet(item: $editorRequest) { request in
            ItemEditorView(request: request)
        }
        .sheet(isPresented: $model.showSignIn) {
            SignInView(initial: model.draftServer)
                .interactiveDismissDisabled(model.phase != .signedIn)
        }
        .onChange(of: model.phase) { _, phase in
            if phase != .signedIn { editorRequest = nil }
        }
        .alert("Something went wrong", isPresented: Binding(
            get: { model.errorMessage != nil },
            set: { if !$0 { model.errorMessage = nil } }
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(model.errorMessage ?? "")
        }
    }
}

private struct AccountToolbar: ToolbarContent {
    @Environment(AppModel.self) private var model

    var body: some ToolbarContent {
        ToolbarItem(placement: .navigation) {
            Button {
                Task { await model.refresh() }
            } label: {
                Label("Refresh", systemImage: "arrow.clockwise")
            }
            .disabled(model.phase != .signedIn)
        }
        ToolbarItem(placement: .navigation) {
            if model.phase == .signedIn {
                Menu {
                    if let server = model.activeServer {
                        Text(server.address)
                    }
                    if let policies = model.identity?.policies, !policies.isEmpty {
                        Text("Policies: " + policies.joined(separator: ", "))
                    }
                    Divider()
                    Button("Sign Out", role: .destructive) { model.signOut() }
                } label: {
                    Label(model.identity?.displayName ?? "Account", systemImage: "person.crop.circle")
                }
            } else {
                Button {
                    model.showSignIn = true
                } label: {
                    Label("Sign In", systemImage: "person.crop.circle.badge.plus")
                }
            }
        }
    }
}
