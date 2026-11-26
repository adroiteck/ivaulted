import SwiftUI
import UniformTypeIdentifiers
import VaultKit

struct SignInView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss

    @State private var server: ServerConfig
    @State private var secret = ""
    @State private var isTesting = false
    @State private var signInTask: Task<Void, Never>?
    @State private var waitingForBrowser = false
    @State private var status: Status?
    @State private var showAdvanced: Bool
    @State private var importingCA = false

    enum Status {
        case info(String)
        case error(String)
    }

    init(initial: ServerConfig) {
        _server = State(initialValue: initial)
        _showAdvanced = State(initialValue: initial.caCertificatePEM != nil || !initial.authMounts.isEmpty)
    }

    private var isWorking: Bool { isTesting || signInTask != nil }

    var body: some View {
        VStack(spacing: 0) {
            header
            MethodPicker(selection: $server.authMethod)
                .padding(.horizontal, 24)
                .padding(.top, 8)
                .disabled(isWorking)
                .onChange(of: server.authMethod) {
                    secret = ""
                    status = nil
                }
            Form {
                Section {
                    TextField("Server address", text: $server.address, prompt: Text(verbatim: "https://vault.example.com:8200"))
                        .autocorrectionDisabled()
                }
                credentialsSection
                Section(isExpanded: $showAdvanced) {
                    if server.authMethod.defaultMount != nil {
                        TextField("\(server.authMethod.label) mount", text: mountBinding,
                                  prompt: Text(server.authMethod.defaultMount ?? ""))
                    }
                    LabeledContent("CA certificate") {
                        HStack {
                            Text(caSummary).foregroundStyle(.secondary).lineLimit(1)
                            if server.caCertificatePEM != nil {
                                Button("Remove") { server.caCertificatePEM = nil }
                            }
                            Button("Choose…") { importingCA = true }
                        }
                    }
                } header: {
                    Text("Advanced")
                }
            }
            .formStyle(.grouped)
            .scrollContentBackground(.hidden)
            .disabled(isWorking)

            footer
        }
        .frame(width: 560)
        .fileImporter(isPresented: $importingCA,
                      allowedContentTypes: [.x509Certificate, UTType(filenameExtension: "pem") ?? .data, .data]) { result in
            importCA(result)
        }
        .onDisappear { signInTask?.cancel() }
    }

    // MARK: - Sections

    private var header: some View {
        HStack(spacing: 14) {
            Image(systemName: "lock.shield")
                .font(.system(size: 30, weight: .semibold))
                .frame(width: 56, height: 56)
                .glassEffect(.regular.tint(.accentColor.opacity(0.35)), in: .rect(cornerRadius: 14))
            VStack(alignment: .leading, spacing: 2) {
                Text("Sign in to Vault").font(.title2.weight(.semibold))
                Text("Your token is kept in the macOS Keychain. Passwords are never stored.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            Spacer()
        }
        .padding([.horizontal, .top], 24)
        .padding(.bottom, 4)
    }

    @ViewBuilder
    private var credentialsSection: some View {
        Section {
            switch server.authMethod {
            case .oidc:
                TextField("Role", text: $server.oidcRole, prompt: Text("Server default"))
                Text("Opens your browser to sign in with your identity provider, then returns here.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            case .userpass, .ldap:
                TextField("Username", text: usernameBinding)
                    .textContentType(.username)
                SecureField("Password", text: $secret)
                    .textContentType(.password)
            case .github:
                SecureField("Personal access token", text: $secret)
                Text("A GitHub token with the read:org scope.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            case .token:
                SecureField("Vault token", text: $secret)
            }
        } header: {
            Text(server.authMethod.longLabel)
        }
    }

    private var footer: some View {
        VStack(alignment: .leading, spacing: 12) {
            if waitingForBrowser {
                HStack(spacing: 10) {
                    ProgressView().controlSize(.small)
                    Text("Waiting for you to finish signing in in your browser…")
                    Spacer()
                    Button("Cancel", role: .cancel) { signInTask?.cancel() }
                        .buttonStyle(.glass)
                }
                .padding(12)
                .glassEffect(.regular, in: .rect(cornerRadius: 12))
            } else if let status {
                switch status {
                case .info(let text):
                    Label(text, systemImage: "checkmark.seal").foregroundStyle(.green)
                case .error(let text):
                    Label(text, systemImage: "exclamationmark.triangle").foregroundStyle(.red)
                }
            }
            HStack {
                Button("Test Connection") { Task { await testConnection() } }
                    .buttonStyle(.glass)
                if isTesting { ProgressView().controlSize(.small) }
                Spacer()
                if model.phase == .signedIn {
                    Button("Close", role: .cancel) { dismiss() }
                        .buttonStyle(.glass)
                }
                Button(server.authMethod == .oidc ? "Sign In with Browser" : "Sign In") { startSignIn() }
                    .buttonStyle(.glassProminent)
                    .keyboardShortcut(.defaultAction)
                    .disabled(!canSignIn)
            }
            .disabled(isWorking)
        }
        .font(.callout)
        .padding(24)
    }

    // MARK: - Bindings & state

    private var mountBinding: Binding<String> {
        Binding(
            get: { server.authMounts[server.authMethod.rawValue] ?? "" },
            set: { value in
                let trimmed = value.trimmingCharacters(in: .whitespaces)
                server.authMounts[server.authMethod.rawValue] = trimmed.isEmpty ? nil : trimmed
            }
        )
    }

    private var usernameBinding: Binding<String> {
        Binding(
            get: { server.usernames[server.authMethod.rawValue] ?? "" },
            set: { server.usernames[server.authMethod.rawValue] = $0 }
        )
    }

    private var canSignIn: Bool {
        guard !server.address.trimmingCharacters(in: .whitespaces).isEmpty else { return false }
        switch server.authMethod {
        case .oidc: return true
        case .userpass, .ldap: return !server.username(for: server.authMethod).isEmpty && !secret.isEmpty
        case .github, .token: return !secret.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
    }

    private var caSummary: String {
        let certificates = server.caCertificates()
        guard let first = certificates.first else { return "System trust only" }
        let name = Certificates.subjectSummary(of: first) ?? "Certificate"
        return certificates.count > 1 ? "\(name) +\(certificates.count - 1)" : name
    }

    // MARK: - Actions

    private func importCA(_ result: Result<URL, Error>) {
        do {
            let url = try result.get()
            let accessing = url.startAccessingSecurityScopedResource()
            defer { if accessing { url.stopAccessingSecurityScopedResource() } }
            let der = try Certificates.derCertificates(from: Data(contentsOf: url))
            server.caCertificatePEM = Certificates.pem(from: der)
            status = nil
        } catch {
            status = .error(error.localizedDescription)
        }
    }

    private func testConnection() async {
        isTesting = true
        defer { isTesting = false }
        do {
            let health = try await model.testConnection(server)
            if !health.initialized {
                status = .error("Vault \(health.version) is reachable but not initialized.")
            } else if health.sealed {
                status = .error("Vault \(health.version) is reachable but sealed.")
            } else {
                status = .info("Connected: Vault \(health.version), unsealed.")
            }
        } catch {
            status = .error(error.localizedDescription)
        }
    }

    private func startSignIn() {
        guard signInTask == nil else { return }
        status = nil
        waitingForBrowser = server.authMethod == .oidc
        let server = self.server
        let secret = self.secret
        signInTask = Task {
            defer {
                signInTask = nil
                waitingForBrowser = false
            }
            do {
                try await model.signIn(server: server, secret: secret)
                self.secret = ""
            } catch is CancellationError {
                status = .error("Sign-in cancelled.")
            } catch {
                status = .error(error.localizedDescription)
            }
        }
    }
}

/// Sign-in method selector: a row of Liquid Glass capsules that morph between selections.
private struct MethodPicker: View {
    @Binding var selection: AuthMethod
    @Namespace private var glass

    var body: some View {
        GlassEffectContainer(spacing: 6) {
            HStack(spacing: 6) {
                ForEach(AuthMethod.allCases) { method in
                    let selected = method == selection
                    Button {
                        withAnimation(.smooth(duration: 0.25)) { selection = method }
                    } label: {
                        Label(method.label, systemImage: method.systemImage)
                            .font(.callout.weight(selected ? .semibold : .regular))
                            .labelStyle(.titleAndIcon)
                            .lineLimit(1)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 7)
                            .frame(maxWidth: .infinity)
                            .contentShape(.capsule)
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(selected ? Color.white : Color.primary)
                    .glassEffect(selected ? .regular.tint(.accentColor).interactive() : .regular.interactive(),
                                 in: .capsule)
                    .glassEffectID(method.rawValue, in: glass)
                    .help(method.longLabel)
                    .accessibilityAddTraits(selected ? .isSelected : [])
                }
            }
        }
    }
}
