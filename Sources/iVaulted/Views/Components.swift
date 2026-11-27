import SwiftUI
import VaultKit

/// Icon for an item: a website monogram badge for items with a website, otherwise the type symbol.
struct ItemIcon: View {
    let type: ItemType?
    let website: String?
    var size: CGFloat = 28

    var body: some View {
        ZStack {
            if let website, let letter = website.first {
                Text(String(letter).uppercased())
                    .font(.system(size: size * 0.5, weight: .bold, design: .rounded))
                    .foregroundStyle(.white)
            } else {
                Image(systemName: type?.systemImage ?? "doc.text")
                    .font(.system(size: size * 0.46, weight: .semibold))
                    .foregroundStyle(.white)
            }
        }
        .frame(width: size, height: size)
        .background(color.gradient, in: .rect(cornerRadius: size * 0.28))
        .accessibilityHidden(true)
    }

    private var color: Color {
        if let website { return Self.palette[Int(Self.stableHash(website) % UInt64(Self.palette.count))] }
        switch type {
        case .login: return .blue
        case .secureNote: return .yellow
        case .apiKey: return .purple
        case .card: return .green
        case .sshKey: return .gray
        case .identity: return .orange
        case nil: return .secondary
        }
    }

    private static let palette: [Color] = [.blue, .indigo, .purple, .pink, .red, .orange, .teal, .green, .mint, .cyan]

    /// FNV-1a: stable across launches (unlike `hashValue`).
    private static func stableHash(_ text: String) -> UInt64 {
        text.utf8.reduce(14_695_981_039_346_656_037) { ($0 ^ UInt64($1)) &* 1_099_511_628_211 }
    }
}

/// One field of an item: label, value (masked if secret), reveal and copy.
struct FieldValueRow: View {
    let label: String
    let value: String
    let isSecret: Bool
    let isMultiline: Bool
    let onCopy: (String) -> Void
    @State private var revealed = false
    @State private var copied = false

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text(label)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
                Text(shown)
                    .font(isSecret || isMultiline ? .body.monospaced() : .body)
                    .textSelection(.enabled)
                    .lineLimit(isSecret && !revealed ? 1 : nil)
                    .accessibilityLabel(isSecret && !revealed ? "Hidden value" : value)
            }
            Spacer(minLength: 8)
            if isSecret {
                Button {
                    revealed.toggle()
                } label: {
                    Image(systemName: revealed ? "eye.slash" : "eye")
                }
                .buttonStyle(.borderless)
                .help(revealed ? "Hide" : "Reveal")
            }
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
            .help("Copy")
        }
        .padding(14)
        .glassEffect(.regular, in: .rect(cornerRadius: 14))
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
