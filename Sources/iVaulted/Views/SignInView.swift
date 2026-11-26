import SwiftUI
import UniformTypeIdentifiers
import VaultKit

struct SignInView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss

    @State private var server: ServerConfig
    @State private var secret = ""
    @State private var isWorking = false
    @State private var status: Status?
    @State private var showAdvanced: Bool
    @State private var importingCA = false

    enum Status {
        case info(String)
        case error(String)
    }

    init(initial: ServerConfig) {
        _server = State(initialValue: initial)
        _showAdvanced = State(initialValue: initial.caCertificatePEM != nil || initial.authMount != "userpass")
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            Form {
                Section {
                    TextField("Server address", text: $server.address, prompt: Text("https://vault.example.com:8200"))
                        .textContentType(.URL)
                    Picker("Sign in with", selection: $server.authMethod) {
                        ForEach(AuthMethod.allCases) { Text($0.label).tag($0) }
                    }
                }
                Section {
                    switch server.authMethod {
                    case .userpass:
                        TextField("Username", text: $server.username)
                            .textContentType(.username)
                        SecureField("Password", text: $secret)
                            .textContentType(.password)
                    case .token:
                        SecureField("Token", text: $secret)
                    }
                }
                Section(isExpanded: $showAdvanced) {
                    if server.authMethod == .userpass {
                        TextField("Auth mount", text: $server.authMount, prompt: Text("userpass"))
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
        .frame(width: 520)
        .fileImporter(isPresented: $importingCA,
                      allowedContentTypes: [.x509Certificate, UTType(filenameExtension: "pem") ?? .data, .data]) { result in
            importCA(result)
        }
    }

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

    private var footer: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let status {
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
                if isWorking { ProgressView().controlSize(.small) }
                Spacer()
                if model.phase == .signedIn {
                    Button("Cancel", role: .cancel) { dismiss() }
                        .buttonStyle(.glass)
                }
                Button("Sign In") { Task { await signIn() } }
                    .buttonStyle(.glassProminent)
                    .keyboardShortcut(.defaultAction)
                    .disabled(!canSignIn)
            }
            .disabled(isWorking)
        }
        .font(.callout)
        .padding(24)
    }

    private var canSignIn: Bool {
        !server.address.isEmpty && !secret.isEmpty && (server.authMethod == .token || !server.username.isEmpty)
    }

    private var caSummary: String {
        let certificates = server.caCertificates()
        guard let first = certificates.first else { return "System trust only" }
        let name = Certificates.subjectSummary(of: first) ?? "Certificate"
        return certificates.count > 1 ? "\(name) +\(certificates.count - 1)" : name
    }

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
        isWorking = true
        defer { isWorking = false }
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

    private func signIn() async {
        isWorking = true
        defer { isWorking = false }
        status = nil
        do {
            try await model.signIn(server: server, secret: secret)
            secret = ""
        } catch {
            status = .error(error.localizedDescription)
        }
    }
}
