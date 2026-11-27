import SwiftUI
import VaultKit

/// Password / passphrase generator. Used inline from the editor (with `onUse`) and as its own window.
struct GeneratorView: View {
    @Environment(AppModel.self) private var model
    var onUse: ((String) -> Void)?
    @State private var output = ""
    @State private var copied = false

    var body: some View {
        @Bindable var model = model
        let options = $model.settings.generator
        VStack(alignment: .leading, spacing: 16) {
            Picker("Type", selection: options.mode) {
                Text("Password").tag(GeneratorOptions.Mode.password)
                Text("Passphrase").tag(GeneratorOptions.Mode.passphrase)
            }
            .pickerStyle(.segmented)
            .labelsHidden()

            outputCard

            StrengthMeter(bits: PasswordGenerator.entropyBits(for: model.settings.generator), exact: true)

            Group {
                switch model.settings.generator.mode {
                case .password:
                    LabeledContent("Length") {
                        HStack {
                            Slider(value: intBinding(options.length), in: rangeDouble(GeneratorOptions.lengthRange), step: 1)
                            Text("\(model.settings.generator.length)")
                                .monospacedDigit()
                                .frame(width: 28, alignment: .trailing)
                        }
                    }
                    Toggle("Numbers (0–9)", isOn: options.includeNumbers)
                    Toggle("Symbols (!@#…)", isOn: options.includeSymbols)
                    Toggle("Avoid look-alike characters (l, 1, O, 0…)", isOn: options.avoidAmbiguous)
                case .passphrase:
                    LabeledContent("Words") {
                        HStack {
                            Slider(value: intBinding(options.wordCount), in: rangeDouble(GeneratorOptions.wordCountRange), step: 1)
                            Text("\(model.settings.generator.wordCount)")
                                .monospacedDigit()
                                .frame(width: 28, alignment: .trailing)
                        }
                    }
                    Picker("Separator", selection: options.separator) {
                        Text("Hyphen  -").tag("-")
                        Text("Period  .").tag(".")
                        Text("Underscore  _").tag("_")
                        Text("Space").tag(" ")
                    }
                    Toggle("Capitalize words", isOn: options.capitalize)
                    Toggle("Add a number", isOn: options.includeNumberInPassphrase)
                }
            }
            .controlSize(.regular)

            if let onUse {
                HStack {
                    Spacer()
                    Button("Use This Password") { onUse(output) }
                        .buttonStyle(.glassProminent)
                        .keyboardShortcut(.defaultAction)
                }
            }
        }
        .padding(20)
        .frame(width: 400)
        .onAppear { regenerate() }
        .onChange(of: model.settings.generator) { regenerate() }
    }

    private var outputCard: some View {
        HStack(alignment: .center, spacing: 10) {
            Text(output)
                .font(.system(.title3, design: .monospaced))
                .textSelection(.enabled)
                .lineLimit(3)
                .minimumScaleFactor(0.6)
                .frame(maxWidth: .infinity, alignment: .leading)
            Button {
                regenerate()
            } label: {
                Image(systemName: "arrow.clockwise")
            }
            .buttonStyle(.borderless)
            .help("Generate another")
            Button {
                model.copyToClipboard(output)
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

    private func regenerate() {
        output = PasswordGenerator.generate(model.settings.generator)
    }

    private func intBinding(_ binding: Binding<Int>) -> Binding<Double> {
        Binding(get: { Double(binding.wrappedValue) }, set: { binding.wrappedValue = Int($0.rounded()) })
    }

    private func rangeDouble(_ range: ClosedRange<Int>) -> ClosedRange<Double> {
        Double(range.lowerBound)...Double(range.upperBound)
    }
}

/// Coloured bar + label for password strength.
struct StrengthMeter: View {
    let bits: Double
    /// True when `bits` is the exact entropy of a generated value (not an estimate).
    var exact = false

    var body: some View {
        let strength = PasswordStrength(bits: bits)
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 4) {
                ForEach(PasswordStrength.allCases, id: \.self) { level in
                    Capsule()
                        .fill(level <= strength ? color(strength) : Color.secondary.opacity(0.2))
                        .frame(height: 5)
                }
            }
            HStack {
                Text(strength.label).font(.caption.weight(.semibold)).foregroundStyle(color(strength))
                Spacer()
                Text("\(exact ? "" : "≈")\(Int(bits.rounded())) bits")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Strength: \(strength.label)")
    }

    private func color(_ strength: PasswordStrength) -> Color {
        switch strength {
        case .veryWeak: return .red
        case .weak: return .orange
        case .fair: return .yellow
        case .strong: return .green
        case .veryStrong: return .mint
        }
    }
}
