import SwiftUI
import VaultKit

/// Create or edit an item. Typed items show their fields; other secrets edit as key/value pairs.
struct ItemEditorView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss

    private let existing: ItemSummary?
    @State private var draft: ItemDraft
    @State private var isSaving = false
    @State private var errorText: String?

    init(request: EditorRequest) {
        switch request {
        case .new(let type):
            existing = nil
            _draft = State(initialValue: ItemDraft(type: type))
        case .edit(let item, let secret):
            existing = item
            _draft = State(initialValue: ItemDraft(secret: secret, summary: item))
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            Form {
                if draft.type != nil {
                    Section {
                        TextField("Title", text: $draft.title, prompt: Text("e.g. GitHub"))
                    }
                }
                if let type = draft.type {
                    Section(type.label) {
                        ForEach(type.fields) { spec in
                            fieldEditor(spec)
                        }
                    }
                }
                Section {
                    ForEach($draft.fields) { $field in
                        if !draft.specKeys.contains(field.key) || draft.type == nil {
                            customFieldRow($field)
                        }
                    }
                    Button {
                        draft.fields.append(.init(key: "", value: ""))
                    } label: {
                        Label("Add Field", systemImage: "plus.circle")
                    }
                    .buttonStyle(.borderless)
                } header: {
                    Text(draft.type == nil ? "Keys and values" : "Custom fields")
                }
            }
            .formStyle(.grouped)
            .scrollContentBackground(.hidden)
            .disabled(isSaving)
            footer
        }
        .frame(width: 560, height: 620)
    }

    // MARK: - Pieces

    private var header: some View {
        HStack(spacing: 14) {
            ItemIcon(type: draft.type, website: draft.websiteHost, size: 44)
            VStack(alignment: .leading, spacing: 2) {
                Text(existing == nil ? "New \(draft.type?.label ?? "Secret")" : "Edit \(existing?.title ?? "")")
                    .font(.title2.weight(.semibold))
                    .lineLimit(1)
                Text(existing.map { "\($0.mount.path)\($0.path) · saves version \($0.currentVersion + 1)" }
                     ?? "Saved in \(model.saveFolder.mount.path)\(model.saveFolder.path)")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer()
        }
        .padding([.horizontal, .top], 24)
        .padding(.bottom, 4)
    }

    private var footer: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let errorText {
                Label(errorText, systemImage: "exclamationmark.triangle").foregroundStyle(.red)
            }
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                    .buttonStyle(.glass)
                    .keyboardShortcut(.cancelAction)
                Button(existing == nil ? "Save" : "Save Changes") { Task { await save() } }
                    .buttonStyle(.glassProminent)
                    .keyboardShortcut(.defaultAction)
                    .disabled(isSaving || !draft.validationErrors.isEmpty)
            }
        }
        .font(.callout)
        .padding(24)
    }

    @ViewBuilder
    private func fieldEditor(_ spec: FieldSpec) -> some View {
        let binding = valueBinding(spec.key)
        switch spec.kind {
        case .text:
            TextField(spec.label, text: binding)
        case .url:
            TextField(spec.label, text: binding, prompt: Text(verbatim: "https://example.com"))
                .autocorrectionDisabled()
        case .multiline:
            VStack(alignment: .leading, spacing: 4) {
                Text(spec.label)
                TextEditor(text: binding)
                    .frame(minHeight: 60, maxHeight: 160)
                    .scrollContentBackground(.hidden)
            }
        case .secret:
            RevealableField(label: spec.label, text: binding)
        case .password:
            PasswordFieldEditor(label: spec.label, text: binding)
        case .secretMultiline:
            RevealableField(label: spec.label, text: binding, multiline: true)
        }
    }

    private func customFieldRow(_ field: Binding<ItemDraft.Field>) -> some View {
        HStack {
            TextField("Name", text: field.key)
                .frame(maxWidth: 160)
            RevealableField(label: "Value", text: field.value)
            Button {
                draft.fields.removeAll { $0.id == field.wrappedValue.id }
            } label: {
                Image(systemName: "minus.circle.fill").foregroundStyle(.red)
            }
            .buttonStyle(.borderless)
            .help("Remove field")
        }
    }

    private func valueBinding(_ key: String) -> Binding<String> {
        Binding(
            get: { draft.fields.first { $0.key == key }?.value ?? "" },
            set: { value in
                if let index = draft.fields.firstIndex(where: { $0.key == key }) {
                    draft.fields[index].value = value
                } else {
                    draft.fields.append(.init(key: key, value: value))
                }
            }
        )
    }

    // MARK: - Save

    private func save() async {
        isSaving = true
        errorText = nil
        defer { isSaving = false }
        do {
            if let existing {
                try await model.updateItem(existing, with: draft)
            } else {
                try await model.createItem(draft)
            }
            dismiss()
        } catch VaultError.http(400, let messages) where messages.contains(where: { $0.contains("check-and-set") }) {
            errorText = "This item was changed elsewhere since you opened it. Close and reopen it, then edit again."
        } catch {
            errorText = error.localizedDescription
        }
    }
}

/// Password field with reveal, a generator popover and a strength meter.
private struct PasswordFieldEditor: View {
    let label: String
    @Binding var text: String
    @State private var showGenerator = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                RevealableField(label: label, text: $text)
                Button {
                    showGenerator = true
                } label: {
                    Image(systemName: "wand.and.sparkles")
                }
                .buttonStyle(.borderless)
                .help("Generate a password")
                .popover(isPresented: $showGenerator, arrowEdge: .trailing) {
                    GeneratorView { generated in
                        text = generated
                        showGenerator = false
                    }
                }
            }
            if !text.isEmpty {
                StrengthMeter(bits: PasswordStrength.estimateBits(text))
            }
        }
    }
}
