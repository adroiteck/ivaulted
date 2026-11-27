import SwiftUI
import VaultKit

extension ItemType {
    /// Accent colour per type, used for icons, chips and sidebar symbols.
    var tint: Color {
        switch self {
        case .login: return .blue
        case .secureNote: return .yellow
        case .apiKey: return .purple
        case .card: return .green
        case .sshKey: return .gray
        case .identity: return .orange
        }
    }
}

/// Item icon. Items with a website get a monogram badge in a colour derived from the site, with a
/// small type glyph in the corner; others show their type symbol. No favicons are fetched, so no
/// third party learns which sites you use.
struct ItemIcon: View {
    let type: ItemType?
    let website: String?
    var size: CGFloat = 28

    var body: some View {
        ZStack(alignment: .bottomTrailing) {
            ZStack {
                if let monogram {
                    Text(monogram)
                        .font(.system(size: size * (monogram.count > 1 ? 0.38 : 0.5), weight: .bold, design: .rounded))
                        .foregroundStyle(.white)
                        .minimumScaleFactor(0.5)
                } else {
                    Image(systemName: type?.systemImage ?? "doc.text")
                        .font(.system(size: size * 0.46, weight: .semibold))
                        .foregroundStyle(.white)
                }
            }
            .frame(width: size, height: size)
            .background(background, in: .rect(cornerRadius: size * 0.28))
            .overlay {
                RoundedRectangle(cornerRadius: size * 0.28)
                    .strokeBorder(.white.opacity(0.18), lineWidth: 0.5)
            }

            if monogram != nil, let type, size >= 28 {
                Image(systemName: type.systemImage)
                    .font(.system(size: size * 0.2, weight: .bold))
                    .foregroundStyle(.white)
                    .frame(width: size * 0.42, height: size * 0.42)
                    .background(type.tint.gradient, in: .circle)
                    .overlay(Circle().strokeBorder(.background, lineWidth: max(size * 0.04, 1)))
                    .offset(x: size * 0.12, y: size * 0.12)
            }
        }
        .accessibilityHidden(true)
    }

    /// First letter of the site's main label (`mail.example.com` → `E`), or digits for IP addresses.
    private var monogram: String? {
        guard let website, !website.isEmpty else { return nil }
        let parts = website.split(separator: ".")
        if parts.allSatisfy({ Int($0) != nil }) { return "IP" }
        let label = parts.count >= 2 ? parts[parts.count - 2] : parts.first ?? Substring(website)
        return label.first.map { String($0).uppercased() }
    }

    private var background: AnyShapeStyle {
        if let website, !website.isEmpty {
            let color = Self.palette[Int(Self.stableHash(website) % UInt64(Self.palette.count))]
            return AnyShapeStyle(color.gradient)
        }
        return AnyShapeStyle((type?.tint ?? .secondary).gradient)
    }

    private static let palette: [Color] = [.blue, .indigo, .purple, .pink, .red, .orange, .teal, .green, .mint, .cyan]

    /// FNV-1a: stable across launches (unlike `hashValue`).
    private static func stableHash(_ text: String) -> UInt64 {
        text.utf8.reduce(14_695_981_039_346_656_037) { ($0 ^ UInt64($1)) &* 1_099_511_628_211 }
    }
}

/// Small Liquid Glass capsule with the item type.
struct TypeChip: View {
    let type: ItemType?

    var body: some View {
        Label(type?.label ?? "Secret", systemImage: type?.systemImage ?? "doc.text")
            .font(.caption.weight(.semibold))
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .glassEffect(.regular.tint((type?.tint ?? .secondary).opacity(0.35)), in: .capsule)
    }
}

/// One field of an item: label, value (masked if secret), reveal, copy, and open for URLs.
struct FieldValueRow: View {
    let label: String
    let value: String
    let isSecret: Bool
    let isMultiline: Bool
    var isURL = false
    let onCopy: (String) -> Void
    @State private var revealed = false
    @State private var copied = false
    @State private var hovering = false

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text(label)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
                Text(shown)
                    .font(isSecret ? .body.monospaced() : .body)
                    .textSelection(.enabled)
                    .lineLimit(isSecret && !revealed ? 1 : nil)
                    .foregroundStyle(isURL ? Color.accentColor : .primary)
                    .accessibilityLabel(isSecret && !revealed ? "Hidden value" : value)
            }
            Spacer(minLength: 8)
            HStack(spacing: 4) {
                if isURL, let url = openableURL {
                    iconButton("arrow.up.right.square", help: "Open in browser") { NSWorkspace.shared.open(url) }
                }
                if isSecret {
                    iconButton(revealed ? "eye.slash" : "eye", help: revealed ? "Hide" : "Reveal") { revealed.toggle() }
                }
                iconButton(copied ? "checkmark" : "doc.on.doc", help: "Copy") {
                    onCopy(value)
                    withAnimation { copied = true }
                    Task {
                        try? await Task.sleep(for: .seconds(1.5))
                        withAnimation { copied = false }
                    }
                }
            }
            .opacity(hovering || copied || revealed ? 1 : 0.55)
        }
        .padding(14)
        .glassEffect(hovering ? .regular.interactive() : .regular, in: .rect(cornerRadius: 14))
        .onHover { hovering = $0 }
        .animation(.easeOut(duration: 0.15), value: hovering)
    }

    private func iconButton(_ symbol: String, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .frame(width: 22, height: 22)
                .contentTransition(.symbolEffect(.replace))
        }
        .buttonStyle(.borderless)
        .help(help)
    }

    private var openableURL: URL? {
        let trimmed = value.trimmingCharacters(in: .whitespaces)
        let withScheme = trimmed.contains("://") ? trimmed : "https://" + trimmed
        guard let url = URL(string: withScheme), let scheme = url.scheme?.lowercased(),
              scheme == "https" || scheme == "http" else { return nil }
        return url
    }

    private var shown: String {
        isSecret && !revealed ? String(repeating: "•", count: 12) : value
    }
}

/// A secure text field with a reveal toggle (single or multi-line).
struct RevealableField: View {
    let label: String
    @Binding var text: String
    var multiline = false
    var secret = true
    @State private var revealed = false

    var body: some View {
        HStack(alignment: multiline ? .top : .firstTextBaseline) {
            Group {
                if multiline {
                    if secret && !revealed {
                        LabeledContent(label) {
                            Text(text.isEmpty ? "Empty" : "\(text.count) characters hidden")
                                .foregroundStyle(.secondary)
                        }
                    } else {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(label)
                            TextEditor(text: $text)
                                .font(.body.monospaced())
                                .frame(minHeight: 80, maxHeight: 200)
                                .scrollContentBackground(.hidden)
                        }
                    }
                } else if secret && !revealed {
                    SecureField(label, text: $text)
                } else {
                    TextField(label, text: $text)
                        .font(secret ? .body.monospaced() : .body)
                }
            }
            if secret {
                Button {
                    revealed.toggle()
                } label: {
                    Image(systemName: revealed ? "eye.slash" : "eye")
                }
                .buttonStyle(.borderless)
                .help(revealed ? "Hide" : "Reveal")
            }
        }
    }
}

extension Date {
    var shortRelative: String {
        formatted(.relative(presentation: .named))
    }
}
