import SwiftUI
import VaultKit

@main
struct iVaultedApp: App {
    @State private var model = AppModel.makeForLaunch()

    var body: some Scene {
        Window("iVaulted", id: "main") {
            RootView()
                .environment(model)
                .frame(minWidth: 900, minHeight: 560)
                .task { await model.restore() }
        }
        .commands {
            CommandGroup(after: .toolbar) {
                GeneratorMenuButton()
                Button("Quick Search") { model.showQuickSearch() }
                Divider()
                Button("Refresh") { Task { await model.refresh() } }
                    .keyboardShortcut("r")
                    .disabled(model.phase != .signedIn)
            }
            CommandGroup(after: .appSettings) {
                Button("Lock iVaulted") { model.lockNow() }
                    .keyboardShortcut("l")
                    .disabled(!model.canLock)
            }
        }

        Window("Password Generator", id: "generator") {
            GeneratorView()
                .environment(model)
        }
        .windowResizability(.contentSize)

        Settings {
            SettingsView()
                .environment(model)
        }

        MenuBarExtra("iVaulted", systemImage: "lock.rectangle.stack", isInserted: $model.settings.showMenuBarIcon) {
            MenuBarMenu()
                .environment(model)
        }
    }
}

private struct MenuBarMenu: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Button("Quick Search  \(model.settings.quickSearchEnabled ? model.settings.quickSearchShortcut.displayString : "")") {
            model.showQuickSearch()
        }
        Button("Open iVaulted") {
            NSApp.activate()
            openWindow(id: "main")
        }
        Button("Password Generator…") {
            NSApp.activate()
            openWindow(id: "generator")
        }
        Divider()
        if model.phase == .locked {
            Button("Unlock…") { Task { await model.unlock() } }
        } else {
            Button("Lock") { model.lockNow() }
                .disabled(!model.canLock)
        }
        Divider()
        SettingsLink { Text("Settings…") }
        Button("Quit iVaulted") { NSApp.terminate(nil) }
    }
}

private struct GeneratorMenuButton: View {
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Button("Password Generator…") { openWindow(id: "generator") }
            .keyboardShortcut("g", modifiers: [.command, .shift])
    }
}
