import SwiftUI

@main
struct iVaultedApp: App {
    @State private var model = AppModel()

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(model)
                .frame(minWidth: 900, minHeight: 560)
                .task { await model.restore() }
        }
        Window("Password Generator", id: "generator") {
            GeneratorView()
                .environment(model)
        }
        .windowResizability(.contentSize)
        .commands {
            CommandGroup(after: .toolbar) {
                GeneratorMenuButton()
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
    }
}

private struct GeneratorMenuButton: View {
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Button("Password Generator…") { openWindow(id: "generator") }
            .keyboardShortcut("g", modifiers: [.command, .shift])
    }
}
