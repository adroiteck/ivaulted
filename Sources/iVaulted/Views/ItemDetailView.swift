import SwiftUI
import VaultKit

/// One item: typed fields (masked secrets, reveal, copy), custom fields, and actions.
struct ItemDetailView: View {
    @Environment(AppModel.self) private var model
    let item: ItemSummary
    @Binding var editorRequest: EditorRequest?
    @State private var showHistory = false
    @State private var confirmRecycle = false
    @State private var confirmDestroy = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                header
                if item.isInRecycleBin {
                    recycleBinBanner
                }
                content
                footer
            }
            .padding(24)
            .frame(maxWidth: 720, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .toolbar { toolbar }
        .sheet(isPresented: $showHistory) {
            HistoryView(item: item)
        }
        .confirmationDialog("Move “\(item.title)” to the Recycle Bin?", isPresented: $confirmRecycle) {
            Button("Move to Recycle Bin", role: .destructive) {
                Task { await model.moveToRecycleBin(item) }
            }
        } message: {
            Text(model.settings.recycleBinRetentionDays > 0
                 ? "You can restore it for \(model.settings.recycleBinRetentionDays) days."
                 : "You can restore it until you delete it permanently.")
        }
        .confirmationDialog("Delete “\(item.title)” permanently?", isPresented: $confirmDestroy) {
            Button("Delete Permanently", role: .destructive) {
                Task { await model.deletePermanently(item) }
            }
        } message: {
            Text("Every version and its history are destroyed in Vault. This cannot be undone.")
        }
    }

    // MARK: - Sections

    private var header: some View {
        HStack(alignment: .center, spacing: 18) {
            ItemIcon(type: item.type, website: item.website, size: 64)
            VStack(alignment: .leading, spacing: 6) {
                Text(item.title)
                    .font(.largeTitle.weight(.semibold))
                    .lineLimit(2)
                    .textSelection(.enabled)
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 8) { chipAndWebsite }
                    VStack(alignment: .leading, spacing: 6) { chipAndWebsite }
                }
            }
            Spacer(minLength: 0)
        }
        .padding(18)
        .glassEffect(.regular.tint((item.type?.tint ?? .secondary).opacity(0.12)), in: .rect(cornerRadius: 22))
    }

    @ViewBuilder
    private var chipAndWebsite: some View {
        TypeChip(type: item.type).fixedSize()
        if let website = item.website {
            Label(website, systemImage: "globe")
                .font(.callout)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.middle)
        }
    }

    private var footer: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 6) {
                if item.currentVersion > 0 { Text("Version \(item.currentVersion)") }
                if let updated = item.updatedTime {
                    Text("·")
                    Text("Modified \(updated.formatted(date: .abbreviated, time: .shortened))")
                }
            }
            Text(item.mount.path + item.path)
                .font(.caption.monospaced())
                .textSelection(.enabled)
        }
        .font(.caption)
        .foregroundStyle(.tertiary)
        .padding(.horizontal, 4)
    }

    private var recycleBinBanner: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Image(systemName: "trash.fill").foregroundStyle(.orange)
                VStack(alignment: .leading, spacing: 2) {
                    Text("In the Recycle Bin").font(.headline)
                    Text(bannerDetail)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            HStack {
                Spacer()
                Button("Delete Permanently…", role: .destructive) { confirmDestroy = true }
                    .buttonStyle(.glass)
                Button("Restore") { Task { await model.restoreFromRecycleBin(item) } }
                    .buttonStyle(.glassProminent)
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .glassEffect(.regular.tint(.orange.opacity(0.22)), in: .rect(cornerRadius: 18))
    }

    private var bannerDetail: String {
        let days = model.settings.recycleBinRetentionDays
        guard let deletedAt = item.deletedAt else { return "It was deleted by another Vault client." }
        guard days > 0 else { return "Deleted \(deletedAt.shortRelative)." }
        let purge = deletedAt.addingTimeInterval(Double(days) * 86_400)
        return "Deleted \(deletedAt.shortRelative). Permanently deleted \(purge.formatted(date: .abbreviated, time: .omitted))."
    }

    @ViewBuilder
    private var content: some View {
        if item.isInRecycleBin {
            EmptyView()
        } else if let secret = model.secret, secret.path == item.path, secret.mount == item.mount {
            fields(for: secret)
        } else if model.isLoadingSecret {
            ProgressView().frame(maxWidth: .infinity)
        } else {
            ContentUnavailableView("Could Not Load Item", systemImage: "exclamationmark.lock")
        }
    }

    private func fields(for secret: Secret) -> some View {
        let draft = ItemDraft(secret: secret, summary: item)
        let specs = Dictionary(uniqueKeysWithValues: (item.type?.fields ?? []).map { ($0.key, $0) })
        return GlassEffectContainer(spacing: 12) {
            VStack(spacing: 12) {
                ForEach(draft.fields.filter { !$0.value.isEmpty }) { field in
                    let spec = specs[field.key]
                    FieldValueRow(label: spec?.label ?? field.key,
                                  value: field.value,
                                  isSecret: spec?.kind.isSecret ?? (item.type == nil || Self.looksSecret(field.key)),
                                  isMultiline: spec?.kind.isMultiline ?? field.value.contains("\n"),
                                  isURL: spec?.kind == .url) { value in
                        model.copyToClipboard(value)
                    }
                }
            }
        }
    }

    /// For custom fields of typed items: mask names that look sensitive.
    private static func looksSecret(_ key: String) -> Bool {
        let lowered = key.lowercased()
        return ["pass", "secret", "token", "key", "pin", "cvv", "otp", "private"].contains { lowered.contains($0) }
    }

    // MARK: - Toolbar

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        ToolbarItemGroup(placement: .primaryAction) {
            if item.mount.version == 2 && !item.isInRecycleBin {
                Button {
                    if let secret = model.secret, secret.path == item.path { editorRequest = .edit(item, secret) }
                } label: {
                    Label("Edit", systemImage: "pencil")
                }
                .keyboardShortcut("e")
                .disabled(model.secret?.path != item.path)

                Button {
                    showHistory = true
                } label: {
                    Label("History", systemImage: "clock.arrow.circlepath")
                }

                Button(role: .destructive) {
                    confirmRecycle = true
                } label: {
                    Label("Move to Recycle Bin", systemImage: "trash")
                }
                .keyboardShortcut(.delete, modifiers: .command)
            }
        }
    }
}
