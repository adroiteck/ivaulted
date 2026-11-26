import Foundation

public enum VaultError: Error, Equatable, LocalizedError {
    case invalidAddress(String)
    case notSignedIn
    /// 403 from Vault.
    case permissionDenied([String])
    case notFound
    case http(status: Int, messages: [String])
    case untrustedCertificate
    case transport(String)
    case decoding(String)

    public var errorDescription: String? {
        switch self {
        case .invalidAddress(let address):
            return "“\(address)” is not a valid Vault address. Use a full URL such as https://vault.example.com:8200."
        case .notSignedIn:
            return "You are not signed in."
        case .permissionDenied(let messages):
            return messages.isEmpty ? "Permission denied." : "Permission denied: " + messages.joined(separator: "; ")
        case .notFound:
            return "Not found."
        case .http(let status, let messages):
            let detail = messages.isEmpty ? "" : ": " + messages.joined(separator: "; ")
            return "Vault returned HTTP \(status)\(detail)"
        case .untrustedCertificate:
            return "The server's TLS certificate is not trusted. If your Vault uses a private CA, add the CA certificate under Server settings."
        case .transport(let message):
            return "Could not reach the server: \(message)"
        case .decoding(let message):
            return "Unexpected response from Vault: \(message)"
        }
    }
}
