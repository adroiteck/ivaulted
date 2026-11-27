import SwiftUI
import VaultKit

/// KV v2 versions of an item, with a masked preview and "restore this version".
struct HistoryView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let item: ItemSummary

    @State private var versions: [SecretVersion]?
    @State private var selected: Int?
    @State private var preview: Secret?
    @State private var errorText: String?
    @State private var confirmRestore = false
    @State private var isRestoring = false

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("History").font(.title2.weight(.semibold))
                    Text(item.title).foregroundStyle(.secondary)
                }
                Spacer()
                Button("Done") { dismiss() }
                    .buttonStyle(.glass)
                    .keyboardShortcut(.cancelAction)
            }
            .padding(20)

            HStack(spacing: 0) {
                List(versions ?? [], selection: $selected) { version in
                    VStack(alignment: .leading, spacing: 2) {
                        HStack {
                            Text("Version \(version.version)").font(.headline)
                            if version.version == item.currentVersion {
                                Text("Current")
                                    .font(.caption2.weight(.semibold))
                                    .padding(.horizontal, 6).padding(.vertical, 2)
                                    .glassEffect(.regular.tint(.accentColor.opacity(0.4)), in: .capsule)
                            }
                        }
                        Text(status(of: version)).font(.caption).foregroundStyle(.secondary)
                    }
                    .tag(version.version)
                }
                .frame(width: 220)
                .overlay { if versions == nil { ProgressView() } }

                Divider()

                previewPane
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .frame(width: 720, height: 500)
        .task { await loadVersions() }
        .onChange(of: selected) { _, version in
            preview = nil
            if let version { Task { await loadPreview(version) } }
        }
        .confirmationDialog("Restore version \(selected ?? 0)?", isPresented: $confirmRestore) {
            Button("Restore as New Version") { Task { await restore() } }
        } message: {
            Text("Its values are saved as version \(item.currentVersion + 1). Nothing is lost: the current version stays in the history.")
        }
    }

    @ViewBuilder
    private var previewPane: some View {
        if let errorText {
            ContentUnavailableView("Unavailable", systemImage: "exclamationmark.triangle", description: Text(errorText))
        } else if let version = selected, let info = versions?.first(where: { $0.version == version }), !info.isReadable {
            ContentUnavailableView(info.destroyed ? "Version Destroyed" : "Version Deleted", systemImage: "trash",
                                   description: Text("This version's values are not available."))
        } else if let preview {
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    let draft = ItemDraft(secret: preview, summary: item)
                    let specs = Dictionary(uniqueKeysWithValues: (item.type?.fields ?? []).map { ($0.key, $0) })
                    ForEach(draft.fields.filter { !$0.value.isEmpty }) { field in
                        FieldValueRow(label: specs[field.key]?.label ?? field.key, value: field.value,
                                      isSecret: specs[field.key]?.kind.isSecret ?? true,
                                      isMultiline: field.value.contains("\n")) { model.copyToClipboard($0) }
                    }
                    if let version = selected, version != item.currentVersion {
                        Button("Restore This Version…") { confirmRestore = true }
                            .buttonStyle(.glassProminent)
                            .disabled(isRestoring)
                            .padding(.top, 8)
                    }
                }
                .padding(20)
            }
        } else if selected != nil {
            ProgressView()
        } else {
            ContentUnavailableView("Select a Version", systemImage: "clock.arrow.circlepath")
        }
    }

    private func status(of version: SecretVersion) -> String {
        if version.destroyed { return "Destroyed" }
        if let deleted = version.deletionTime { return "Deleted \(deleted.shortRelative)" }
        return version.createdTime.map { $0.formatted(date: .abbreviated, time: .shortened) } ?? ""
    }

    private func loadVersions() async {
        do {
            let loaded = try await model.versions(of: item)
            versions = loaded
            selected = loaded.first?.version
        } catch {
            errorText = error.localizedDescription
            versions = []
        }
    }

    private func loadPreview(_ version: Int) async {
        guard versions?.first(where: { $0.version == version })?.isReadable == true else { return }
        do {
            let secret = try await model.read(item, version: version)
            if selected == version { preview = secret }
        } catch {
            errorText = error.localizedDescription
        }
    }

    private func restore() async {
        guard let version = selected else { return }
        isRestoring = true
        defer { isRestoring = false }
        do {
            try await model.restoreVersion(item, version: version)
            dismiss()
        } catch {
            errorText = error.localizedDescription
        }
    }
}
