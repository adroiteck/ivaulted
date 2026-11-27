import AppKit
import SwiftUI
import VaultKit

/// Borderless floating panel that can take keyboard focus without activating the app.
final class QuickSearchPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

/// Shows / hides the quick search panel (menu bar item and global shortcut).
@MainActor
final class QuickSearchController {
    private let panel: QuickSearchPanel
    private weak var model: AppModel?
    private var resignObserver: NSObjectProtocol?

    init(model: AppModel) {
        self.model = model
        panel = QuickSearchPanel(contentRect: NSRect(x: 0, y: 0, width: 620, height: 420),
                                 styleMask: [.nonactivatingPanel, .borderless, .fullSizeContentView],
                                 backing: .buffered, defer: true)
        panel.isFloatingPanel = true
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.isMovableByWindowBackground = true
        panel.isReleasedWhenClosed = false
        let root = QuickSearchView(close: { [weak self] in self?.hide() }).environment(model)
        panel.contentView = NSHostingView(rootView: root)
        resignObserver = NotificationCenter.default.addObserver(forName: NSWindow.didResignKeyNotification,
                                                                object: panel, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.hide() }
        }
    }

    var isVisible: Bool { panel.isVisible }

    func toggle() {
        isVisible ? hide() : show()
    }

    func show() {
        let screen = NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? NSScreen.main
        if let frame = screen?.visibleFrame {
            let size = panel.frame.size
            panel.setFrameOrigin(NSPoint(x: frame.midX - size.width / 2, y: frame.maxY - size.height - frame.height * 0.18))
        }
        NotificationCenter.default.post(name: .quickSearchWillShow, object: nil)
        panel.makeKeyAndOrderFront(nil)
        model?.quickSearchDidShow()
    }

    func hide() {
        guard panel.isVisible else { return }
        panel.orderOut(nil)
    }
}

extension Notification.Name {
    static let quickSearchWillShow = Notification.Name("iVaulted.quickSearchWillShow")
}

/// The panel's content: search field + results; ↩ copies the password, ⌘↩ the username.
struct QuickSearchView: View {
    @Environment(AppModel.self) private var model
    let close: () -> Void
    @State private var query = ""
    @State private var selection = 0
    @State private var status: String?
    @FocusState private var searchFocused: Bool

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Image(systemName: "magnifyingglass")
                    .font(.title2)
                    .foregroundStyle(.secondary)
                TextField("Search iVaulted", text: $query)
                    .textFieldStyle(.plain)
                    .font(.title2)
                    .focused($searchFocused)
                    .onSubmit { copy(.secret) }
                if let status {
                    Label(status, systemImage: "checkmark.circle.fill")
                        .labelStyle(.titleAndIcon)
                        .font(.callout)
                        .foregroundStyle(.green)
                        .transition(.opacity)
                }
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 16)

            Divider().opacity(0.5)
            content
        }
        .frame(width: 620, height: 420, alignment: .top)
        .glassEffect(.regular, in: .rect(cornerRadius: 24))
        .onKeyPress(.downArrow) { move(1); return .handled }
        .onKeyPress(.upArrow) { move(-1); return .handled }
        .onKeyPress(.escape) { close(); return .handled }
        .onKeyPress(keys: [.return]) { press in
            copy(press.modifiers.contains(.command) ? .identifier : .secret)
            return .handled
        }
        .onChange(of: query) { selection = 0 }
        .onReceive(NotificationCenter.default.publisher(for: .quickSearchWillShow)) { _ in
            query = ""
            selection = 0
            status = nil
            searchFocused = true
        }
        .onAppear { searchFocused = true }
    }

    @ViewBuilder
    private var content: some View {
        switch model.phase {
        case .locked:
            VStack(spacing: 14) {
                Image(systemName: "lock.fill").font(.largeTitle).foregroundStyle(.secondary)
                Text("iVaulted is locked").font(.headline)
                Button("Unlock with \(model.authenticator.methodName)") { Task { await model.unlock() } }
                    .buttonStyle(.glassProminent)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        case .signedOut, .restoring:
            ContentUnavailableView("Not Signed In", systemImage: "person.crop.circle.badge.questionmark",
                                   description: Text("Open iVaulted to sign in to your Vault."))
        case .signedIn:
            let results = model.quickSearchResults(query)
            if results.isEmpty {
                ContentUnavailableView(query.isEmpty ? "No Items" : "No Matches", systemImage: "magnifyingglass")
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        VStack(spacing: 4) {
                            ForEach(Array(results.enumerated()), id: \.element.id) { index, item in
                                QuickSearchRow(item: item, isSelected: index == selection) { which in
                                    selection = index
                                    copy(which)
                                }
                                .id(index)
                                .onTapGesture { selection = index }
                            }
                        }
                        .padding(10)
                    }
                    .onChange(of: selection) { _, value in proxy.scrollTo(value) }
                }
                footer
            }
        }
    }

    private var footer: some View {
        HStack(spacing: 16) {
            Text("↩ Copy password").font(.caption)
            Text("⌘↩ Copy username").font(.caption)
            Text("esc Close").font(.caption)
            Spacer()
            Text("Clears in \(model.settings.clipboardClearSeconds)s").font(.caption)
        }
        .foregroundStyle(.secondary)
        .padding(.horizontal, 20)
        .padding(.vertical, 10)
    }

    private func move(_ delta: Int) {
        let count = model.quickSearchResults(query).count
        guard count > 0 else { return }
        selection = min(max(selection + delta, 0), count - 1)
    }

    private func copy(_ which: QuickCopy) {
        let results = model.quickSearchResults(query)
        guard results.indices.contains(selection) else { return }
        let item = results[selection]
        Task {
            if let label = await model.quickCopy(which, from: item) {
                withAnimation { status = "Copied \(label)" }
                try? await Task.sleep(for: .milliseconds(450))
                close()
            }
        }
    }
}

enum QuickCopy {
    /// Password, API key, card number…
    case secret
    /// Username, key ID, cardholder, email…
    case identifier
}

private struct QuickSearchRow: View {
    let item: ItemSummary
    let isSelected: Bool
    let onCopy: (QuickCopy) -> Void

    var body: some View {
        HStack(spacing: 12) {
            ItemIcon(type: item.type, website: item.website, size: 32)
            VStack(alignment: .leading, spacing: 2) {
                Text(item.title).font(.body.weight(.medium)).lineLimit(1)
                Text(item.website ?? item.type?.label ?? item.key)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer()
            if isSelected {
                Button { onCopy(.identifier) } label: { Image(systemName: "person") }
                    .buttonStyle(.glass)
                    .help("Copy username")
                Button { onCopy(.secret) } label: { Image(systemName: "key") }
                    .buttonStyle(.glass)
                    .help("Copy password")
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(isSelected ? Color.accentColor.opacity(0.18) : .clear, in: .rect(cornerRadius: 12))
        .contentShape(.rect)
    }
}
