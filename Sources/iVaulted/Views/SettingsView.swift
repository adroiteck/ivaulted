import SwiftUI
import VaultKit

/// iVaulted ▸ Settings… (⌘,). Every configurable value lives here.
struct SettingsView: View {
    var body: some View {
        TabView {
            Tab("General", systemImage: "gearshape") { GeneralSettings() }
            Tab("Security", systemImage: "lock.shield") { SecuritySettings() }
            Tab("Quick Search", systemImage: "magnifyingglass") { QuickSearchSettings() }
            Tab("Generator", systemImage: "wand.and.sparkles") { GeneratorView().padding(.top, 4) }
            Tab("Sync", systemImage: "icloud") { SyncSettings() }
        }
        .frame(width: 520)
        .scenePadding()
    }
}

private struct GeneralSettings: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        Form {
            Section {
                if model.phase == .signedIn, !model.mounts.filter({ $0.version == 2 }).isEmpty {
                    Picker("Save new items in", selection: $model.settings.saveMount) {
                        ForEach(model.mounts.filter { $0.version == 2 }) { mount in
                            Text(mount.path).tag(mount.path)
                        }
                        if !model.mounts.contains(where: { $0.path == model.settings.normalizedSaveMount }) {
                            Text(model.settings.normalizedSaveMount).tag(model.settings.saveMount)
                        }
                    }
                } else {
                    TextField("Save new items in (KV v2 mount)", text: $model.settings.saveMount, prompt: Text("secret/"))
                }
                TextField("Folder", text: $model.settings.saveFolder, prompt: Text("logins/"))
                Text("Items are stored at \(model.settings.normalizedSaveMount)\(model.settings.normalizedSaveFolder)<name>. The mount must be KV version 2.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } header: {
                Text("Storage")
            }
            Section("Recycle Bin") {
                Picker("Permanently delete items after", selection: $model.settings.recycleBinRetentionDays) {
                    Text("7 days").tag(7)
                    Text("14 days").tag(14)
                    Text("30 days").tag(30)
                    Text("60 days").tag(60)
                    Text("90 days").tag(90)
                    Text("Never").tag(0)
                }
            }
        }
        .formStyle(.grouped)
        .onChange(of: model.settings.saveMount) { Task { await model.loadItems(model.saveFolder) } }
        .onChange(of: model.settings.saveFolder) { Task { await model.loadItems(model.saveFolder) } }
    }
}

private struct SecuritySettings: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        Form {
            Section("Lock") {
                Toggle("Require \(model.authenticator.methodName) to unlock", isOn: $model.settings.requireUnlock)
                Picker("Lock after inactivity", selection: $model.settings.autoLockMinutes) {
                    Text("1 minute").tag(1)
                    Text("2 minutes").tag(2)
                    Text("5 minutes").tag(5)
                    Text("10 minutes").tag(10)
                    Text("15 minutes").tag(15)
                    Text("30 minutes").tag(30)
                    Text("1 hour").tag(60)
                    Text("Never").tag(0)
                }
                .disabled(!model.settings.requireUnlock)
                Toggle("Lock when the Mac sleeps or the screen locks", isOn: $model.settings.lockOnSleep)
                    .disabled(!model.settings.requireUnlock)
            }
            Section {
                Picker("Unlock with", selection: $model.unlockMethod) {
                    ForEach(UnlockMethod.allCases) { method in
                        Text(method.label).tag(method)
                            .selectionDisabled(method.allowsYubiKey && model.yubiKeyEnrolment == nil)
                    }
                }
                .disabled(!model.settings.requireUnlock)
                YubiKeySettingsRow()
            } header: {
                Text("Unlock method")
            } footer: {
                Text("The YubiKey setting applies to this Mac only and is never synced.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Section("Clipboard") {
                Picker("Clear copied values after", selection: $model.settings.clipboardClearSeconds) {
                    Text("30 seconds").tag(30)
                    Text("60 seconds").tag(60)
                    Text("90 seconds").tag(90)
                    Text("2 minutes").tag(120)
                    Text("5 minutes").tag(300)
                }
            }
        }
        .formStyle(.grouped)
    }
}

private struct QuickSearchSettings: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        Form {
            Section {
                Toggle("Show iVaulted in the menu bar", isOn: $model.settings.showMenuBarIcon)
                Toggle("Open quick search with a keyboard shortcut", isOn: $model.settings.quickSearchEnabled)
                LabeledContent("Shortcut") {
                    ShortcutRecorder(shortcut: $model.settings.quickSearchShortcut)
                }
                .disabled(!model.settings.quickSearchEnabled)
                if let error = model.hotKeyError {
                    Label(error, systemImage: "exclamationmark.triangle")
                        .foregroundStyle(.orange)
                        .font(.callout)
                }
                Text("⌥⌘Space is also macOS’s shortcut for a Finder search window. If it doesn’t open iVaulted, pick another shortcut here or turn that one off in System Settings ▸ Keyboard ▸ Keyboard Shortcuts ▸ Spotlight.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Section {
                Button("Open Quick Search Now") { model.showQuickSearch() }
            }
        }
        .formStyle(.grouped)
    }
}

/// Click, then press the new shortcut (needs ⌘, ⌥ or ⌃). Esc cancels.
private struct ShortcutRecorder: View {
    @Binding var shortcut: KeyShortcut
    @State private var recording = false
    @State private var monitor: Any?

    var body: some View {
        Button {
            recording ? stop() : start()
        } label: {
            Text(recording ? "Press shortcut…" : shortcut.displayString)
                .monospaced()
                .frame(minWidth: 120)
        }
        .buttonStyle(.glass)
        .onDisappear { stop() }
    }

    private func start() {
        recording = true
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            if event.keyCode == 53 { // Esc
                stop()
                return nil
            }
            let candidate = GlobalHotKey.shortcut(from: event)
            guard candidate.hasModifier else { NSSound.beep(); return nil }
            shortcut = candidate
            stop()
            return nil
        }
    }

    private func stop() {
        recording = false
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
    }
}

private struct SyncSettings: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Form {
            Section("iCloud") {
                LabeledContent("Status") {
                    Label(model.sync.availability == .available ? "On" : "Off",
                          systemImage: model.sync.availability == .available ? "checkmark.icloud" : "icloud.slash")
                        .foregroundStyle(model.sync.availability == .available ? .green : .secondary)
                }
                Text(model.sync.availability.message)
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            Section("What syncs") {
                Label("Settings (storage location, lock, clipboard, quick search, generator)", systemImage: "gearshape")
                Label("Server profiles (address, sign-in method and mounts, usernames, CA certificate)", systemImage: "server.rack")
                Label("Never: Vault tokens, passwords or any secret values", systemImage: "lock.slash")
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }
}

/// Enrol / remove the YubiKey used to unlock (PIV slot 9d, ECDH, touch).
private struct YubiKeySettingsRow: View {
    @Environment(AppModel.self) private var model
    @State private var working = false
    @State private var message: String?
    @State private var messageIsError = false
    @State private var confirmRemove = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            LabeledContent("YubiKey") {
                HStack {
                    if let enrolment = model.yubiKeyEnrolment {
                        Label(enrolment.fingerprint, systemImage: model.enrolledYubiKeyPresent ? "key.fill" : "key")
                            .monospaced()
                            .foregroundStyle(model.enrolledYubiKeyPresent ? .green : .secondary)
                            .help(model.enrolledYubiKeyPresent ? "Enrolled key is inserted" : "Enrolled key is not inserted")
                        Button("Remove…", role: .destructive) { confirmRemove = true }
                    } else {
                        Text("Not enrolled").foregroundStyle(.secondary)
                    }
                    Button(model.yubiKeyEnrolment == nil ? "Enrol…" : "Replace…") { Task { await enrol() } }
                        .disabled(working)
                    if working { ProgressView().controlSize(.small) }
                }
            }
            if model.waitingForYubiKeyTouch && working {
                Label("Touch your YubiKey to confirm.", systemImage: "hand.tap")
                    .font(.callout)
                    .foregroundStyle(.orange)
            } else if let message {
                Label(message, systemImage: messageIsError ? "exclamationmark.triangle" : "checkmark.circle")
                    .font(.callout)
                    .foregroundStyle(messageIsError ? .red : .green)
            }
            Text("Needs a P-256 key and certificate in PIV slot 9d with touch required; see the README for the ykman commands.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .onAppear { model.refreshYubiKeyState() }
        .confirmationDialog("Remove the enrolled YubiKey?", isPresented: $confirmRemove) {
            Button("Remove", role: .destructive) {
                do {
                    try model.removeYubiKey()
                    show("YubiKey removed. Unlock uses Touch ID.", error: false)
                } catch {
                    show(error.localizedDescription, error: true)
                }
            }
        } message: {
            Text("iVaulted will unlock with Touch ID only. Nothing on the YubiKey is changed.")
        }
    }

    private func enrol() async {
        working = true
        message = nil
        defer { working = false }
        do {
            try await model.enrolYubiKey()
            show("YubiKey enrolled. Choose “YubiKey” or “Touch ID or YubiKey” above to use it.", error: false)
        } catch is CancellationError {
            show("Enrolment cancelled.", error: true)
        } catch {
            show(error.localizedDescription, error: true)
        }
    }

    private func show(_ text: String, error: Bool) {
        message = text
        messageIsError = error
    }
}
