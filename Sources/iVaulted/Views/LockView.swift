import SwiftUI
import VaultKit

/// Shown while iVaulted is locked. Nothing from Vault is loaded until the user unlocks.
struct LockView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(spacing: 20) {
            Image(systemName: "lock.fill")
                .font(.system(size: 44, weight: .semibold))
                .frame(width: 96, height: 96)
                .glassEffect(.regular.tint(.accentColor.opacity(0.35)), in: .circle)
            VStack(spacing: 6) {
                Text("iVaulted Is Locked").font(.title.weight(.semibold))
                if let server = model.activeServer {
                    Text(server.displayName).foregroundStyle(.secondary)
                }
            }
            Button {
                Task { await model.unlock() }
            } label: {
                Label("Unlock with \(model.authenticator.methodName)",
                      systemImage: model.authenticator.methodName == "Touch ID" ? "touchid" : "key")
                    .padding(.horizontal, 8)
            }
            .buttonStyle(.glassProminent)
            .controlSize(.large)
            .keyboardShortcut(.defaultAction)
            .disabled(model.isUnlocking)

            if let error = model.unlockError {
                Label(error, systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.red)
                    .font(.callout)
            }

            Button("Sign Out", role: .destructive) { model.signOut() }
                .buttonStyle(.borderless)
                .foregroundStyle(.secondary)
                .font(.callout)
                .padding(.top, 8)
        }
        .padding(40)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .task {
            // Ask right away when the window opens locked.
            await model.unlock()
        }
    }
}
