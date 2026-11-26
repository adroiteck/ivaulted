import SwiftUI
import VaultKit

struct RootView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        NavigationSplitView {
            SidebarView()
                .navigationSplitViewColumnWidth(min: 200, ideal: 240)
        } content: {
            SecretListView()
                .navigationSplitViewColumnWidth(min: 220, ideal: 280)
        } detail: {
            if let ref = model.selectedSecret {
                SecretDetailView(ref: ref)
            } else {
                ContentUnavailableView(
                    model.phase == .signedIn ? "No Secret Selected" : "Not Signed In",
                    systemImage: model.phase == .signedIn ? "key" : "lock",
                    description: Text(model.phase == .signedIn
                                      ? "Choose a secret to see its fields."
                                      : "Sign in to a Vault server to browse secrets."))
            }
        }
        .toolbar { AccountToolbar() }
        .sheet(isPresented: $model.showSignIn) {
            SignInView(initial: model.draftServer)
                .interactiveDismissDisabled(model.phase != .signedIn)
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
        ToolbarItem(placement: .primaryAction) {
            Button {
                Task { await model.refresh() }
            } label: {
                Label("Refresh", systemImage: "arrow.clockwise")
            }
            .disabled(model.phase != .signedIn)
        }
        ToolbarItem(placement: .primaryAction) {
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
