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
    /// Vault returned no `auth_url`, which means the redirect URI is not allowed for the role.
    case oidcRedirectNotAllowed(String)
    case oidcStateMismatch
    /// The identity provider redirected back with `error` / `error_description`.
    case oidcProviderError(String)
    case oidcTimedOut
    case oidcNoFreePort([UInt16])

    public var errorDescription: String? {
        switch self {
        case .oidcRedirectNotAllowed(let uri):
            return "Vault did not return a sign-in URL. Ask your Vault admin to allow the redirect URI \(uri) for this OIDC role."
        case .oidcStateMismatch:
            return "The browser sign-in response did not match this request, so it was rejected. Please try again."
        case .oidcProviderError(let message):
            return "The identity provider reported an error: \(message)"
        case .oidcTimedOut:
            return "Browser sign-in timed out. Please try again."
        case .oidcNoFreePort(let ports):
            return "Could not listen for the browser sign-in on localhost port \(ports.map(String.init).joined(separator: " or ")). Another sign-in (for example the vault CLI) may be in progress."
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
