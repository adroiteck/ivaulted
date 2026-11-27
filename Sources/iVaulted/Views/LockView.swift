import SwiftUI
import VaultKit

/// Shown while iVaulted is locked. Nothing from Vault is loaded until the user unlocks.
struct LockView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(spacing: 20) {
            Image(systemName: model.waitingForYubiKeyTouch ? "key.radiowaves.forward.fill" : "lock.fill")
                .font(.system(size: 44, weight: .semibold))
                .contentTransition(.symbolEffect(.replace))
                .symbolEffect(.pulse, isActive: model.waitingForYubiKeyTouch)
                .frame(width: 96, height: 96)
                .glassEffect(.regular.tint(.accentColor.opacity(0.35)), in: .circle)
            VStack(spacing: 6) {
                Text(model.waitingForYubiKeyTouch ? "Touch Your YubiKey" : "iVaulted Is Locked")
                    .font(.title.weight(.semibold))
                if model.waitingForYubiKeyTouch {
                    Text("Touch the metal contact when it blinks.").foregroundStyle(.secondary)
                } else if let server = model.activeServer {
                    Text(server.displayName).foregroundStyle(.secondary)
                }
            }

            GlassEffectContainer(spacing: 12) {
                VStack(spacing: 10) {
                    ForEach(Array(model.unlockFactors.enumerated()), id: \.offset) { index, factor in
                        unlockButton(factor, primary: index == 0)
                    }
                }
            }
            .disabled(model.isUnlocking)

            if model.unlockFactors.contains(.yubiKey), !model.enrolledYubiKeyPresent, !model.waitingForYubiKeyTouch {
                Label("Insert your YubiKey to unlock with it.", systemImage: "info.circle")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }

            if let error = model.unlockError {
                Label(error, systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.red)
                    .font(.callout)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 420)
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

    @ViewBuilder
    private func unlockButton(_ factor: UnlockPolicy.Factor, primary: Bool) -> some View {
        let button = Button {
            Task { await model.unlock(using: factor) }
        } label: {
            switch factor {
            case .touchID:
                Label("Unlock with \(model.authenticator.methodName)",
                      systemImage: model.authenticator.methodName == "Touch ID" ? "touchid" : "key")
                    .frame(minWidth: 220)
            case .yubiKey:
                Label("Unlock with YubiKey", systemImage: "key.horizontal.fill")
                    .frame(minWidth: 220)
            }
        }
        .controlSize(.large)
        if primary {
            button.buttonStyle(.glassProminent).keyboardShortcut(.defaultAction)
        } else {
            button.buttonStyle(.glass)
        }
    }
}
