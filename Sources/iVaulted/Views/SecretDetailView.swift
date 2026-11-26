import SwiftUI
import VaultKit

/// Fields of one secret. Values are masked until revealed; each can be copied.
struct SecretDetailView: View {
    @Environment(AppModel.self) private var model
    let ref: SecretRef
    @State private var revealed: Set<String> = []

    var body: some View {
        Group {
            if let secret = model.secret, secret.path == ref.fullPath, secret.mount == ref.folder.mount {
                ScrollView {
                    VStack(alignment: .leading, spacing: 20) {
                        header(secret)
                        if secret.isDeleted {
                            Label("The latest version of this secret is deleted.", systemImage: "trash")
                                .foregroundStyle(.secondary)
                        }
                        GlassEffectContainer(spacing: 12) {
                            VStack(spacing: 12) {
                                ForEach(secret.sortedFieldNames, id: \.self) { name in
                                    FieldRow(name: name,
                                             value: secret.fields[name]?.displayString ?? "",
                                             isRevealed: revealed.contains(name)) {
                                        toggle(name)
                                    } onCopy: { value in
                                        model.copyToClipboard(value)
                                    }
                                }
                            }
                        }
                    }
                    .padding(24)
                    .frame(maxWidth: 720, alignment: .leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            } else if model.isLoadingSecret {
                ProgressView()
            } else {
                ContentUnavailableView("Could Not Load Secret", systemImage: "exclamationmark.lock")
            }
        }
        .onChange(of: ref) { revealed = [] }
    }

    private func header(_ secret: Secret) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(ref.key).font(.largeTitle.weight(.semibold))
            Text(secret.mount.path + secret.path)
                .font(.callout.monospaced())
                .foregroundStyle(.secondary)
                .textSelection(.enabled)
            if let version = secret.version {
                Text("Version \(version) · KV v\(secret.mount.version)")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
            }
        }
    }

    private func toggle(_ name: String) {
        if revealed.contains(name) { revealed.remove(name) } else { revealed.insert(name) }
    }
}

private struct FieldRow: View {
    let name: String
    let value: String
    let isRevealed: Bool
    let onToggle: () -> Void
    let onCopy: (String) -> Void
    @State private var copied = false

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text(name)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
                Text(isRevealed ? value : String(repeating: "•", count: 12))
                    .font(.body.monospaced())
                    .textSelection(.enabled)
                    .lineLimit(isRevealed ? nil : 1)
                    .accessibilityLabel(isRevealed ? value : "Hidden value")
            }
            Spacer(minLength: 8)
            Button {
                onToggle()
            } label: {
                Image(systemName: isRevealed ? "eye.slash" : "eye")
            }
            .buttonStyle(.borderless)
            .help(isRevealed ? "Hide" : "Reveal")
            Button {
                onCopy(value)
                copied = true
                Task {
                    try? await Task.sleep(for: .seconds(1.5))
                    copied = false
                }
            } label: {
                Image(systemName: copied ? "checkmark" : "doc.on.doc")
            }
            .buttonStyle(.borderless)
            .help("Copy (clipboard clears after 60 seconds)")
        }
        .padding(14)
        .glassEffect(.regular, in: .rect(cornerRadius: 14))
    }
}
