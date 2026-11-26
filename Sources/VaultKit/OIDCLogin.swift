import Foundation
import Network
import Security

/// What the identity provider sends back to the redirect URI.
public struct OIDCCallback: Sendable, Equatable {
    public let code: String
    public let state: String
}

/// A one-shot HTTP listener on loopback that receives the OIDC redirect, like the vault CLI does.
///
/// The redirect URI always uses the host `localhost` (Vault servers commonly allow
/// `http://localhost:8250/oidc/callback` and match localhost ports loosely, but treat `127.0.0.1`
/// as a different host). Codes, states and tokens are never logged.
public final class LoopbackCallbackServer: @unchecked Sendable {
    public static let defaultPorts: [UInt16] = [8250, 8251]

    public let port: UInt16
    public var redirectURI: String { "http://localhost:\(port)/oidc/callback" }

    private let listener: NWListener
    private let queue = DispatchQueue(label: "com.ivaulted.oidc-loopback")
    private let lock = NSLock()
    private var expectedState: String?
    private var outcome: Result<OIDCCallback, Error>?
    private var waiter: CheckedContinuation<OIDCCallback, Error>?

    /// Starts on the first port in `ports` that can be bound on the loopback interface.
    public static func start(ports: [UInt16] = defaultPorts) async throws -> LoopbackCallbackServer {
        try await firstAvailable(ports) { port in try await LoopbackCallbackServer(port: port) }
    }

    /// Tries `start` with each port in order; any failure moves on to the next port.
    static func firstAvailable<T>(_ ports: [UInt16], start: (UInt16) async throws -> T) async throws -> T {
        for port in ports {
            if let value = try? await start(port) { return value }
        }
        throw VaultError.oidcNoFreePort(ports)
    }

    private init(port: UInt16) async throws {
        guard let nwPort = NWEndpoint.Port(rawValue: port) else { throw VaultError.oidcNoFreePort([port]) }
        let parameters = NWParameters.tcp
        parameters.requiredInterfaceType = .loopback
        parameters.acceptLocalOnly = true
        parameters.allowLocalEndpointReuse = false
        listener = try NWListener(using: parameters, on: nwPort)
        self.port = port
        listener.newConnectionHandler = { [weak self] connection in self?.handle(connection) }
        try await waitUntilReady()
    }

    private func waitUntilReady() async throws {
        let listener = self.listener
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            let resumed = OneShot()
            listener.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    if resumed.fire() { continuation.resume() }
                case .failed(let error):
                    listener.cancel()
                    if resumed.fire() { continuation.resume(throwing: error) }
                case .cancelled:
                    if resumed.fire() { continuation.resume(throwing: CancellationError()) }
                default:
                    break
                }
            }
            listener.start(queue: queue)
        }
    }

    /// The `state` Vault put in the auth URL; callbacks with any other state are rejected.
    public func expectState(_ state: String) {
        lock.withLock { expectedState = state }
    }

    /// Waits for the browser redirect. Cancelling the task stops waiting.
    public func waitForCallback() async throws -> OIDCCallback {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let ready: Result<OIDCCallback, Error>? = lock.withLock {
                    if let outcome { return outcome }
                    waiter = continuation
                    return nil
                }
                if let ready { continuation.resume(with: ready) }
            }
        } onCancel: {
            self.finish(.failure(CancellationError()))
        }
    }

    public func stop() {
        listener.cancel()
        finish(.failure(CancellationError()))
    }

    // MARK: - Connection handling

    private func finish(_ result: Result<OIDCCallback, Error>) {
        let continuation: CheckedContinuation<OIDCCallback, Error>? = lock.withLock {
            guard outcome == nil else { return nil }
            outcome = result
            defer { waiter = nil }
            return waiter
        }
        continuation?.resume(with: result)
    }

    private func handle(_ connection: NWConnection) {
        connection.start(queue: queue)
        receive(on: connection, buffer: Data())
    }

    private func receive(on connection: NWConnection, buffer: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 16 * 1024) { [weak self] data, _, isComplete, error in
            guard let self else { connection.cancel(); return }
            var buffer = buffer
            if let data { buffer.append(data) }
            if buffer.range(of: Data("\r\n\r\n".utf8)) != nil || buffer.count > 64 * 1024 || isComplete || error != nil {
                self.respond(to: buffer, on: connection)
            } else {
                self.receive(on: connection, buffer: buffer)
            }
        }
    }

    private func respond(to request: Data, on connection: NWConnection) {
        let (status, page) = route(request)
        let body = Data(page.utf8)
        var head = "HTTP/1.1 \(status)\r\n"
        head += "Content-Type: text/html; charset=utf-8\r\n"
        head += "Content-Length: \(body.count)\r\n"
        head += "Cache-Control: no-store\r\n"
        head += "Referrer-Policy: no-referrer\r\n"
        head += "Connection: close\r\n\r\n"
        connection.send(content: Data(head.utf8) + body, completion: .contentProcessed { _ in connection.cancel() })
    }

    /// Returns the HTTP status line and page, completing the wait when the callback arrives.
    private func route(_ request: Data) -> (String, String) {
        guard let line = String(decoding: request, as: UTF8.self).split(separator: "\r\n").first else {
            return ("400 Bad Request", Self.page(success: false))
        }
        let parts = line.split(separator: " ")
        guard parts.count >= 2, parts[0] == "GET",
              let components = URLComponents(string: "http://localhost" + parts[1]) else {
            return ("400 Bad Request", Self.page(success: false))
        }
        guard components.path == "/oidc/callback" else {
            return ("404 Not Found", Self.page(success: false, notFound: true))
        }
        let alreadyDone = lock.withLock { outcome != nil }
        if alreadyDone { return ("200 OK", Self.page(success: true)) }

        let query = components.queryItems ?? []
        func value(_ name: String) -> String? { query.first { $0.name == name }?.value }

        if let error = value("error") {
            finish(.failure(VaultError.oidcProviderError(value("error_description") ?? error)))
            return ("200 OK", Self.page(success: false))
        }
        guard let code = value("code"), !code.isEmpty, let state = value("state"), !state.isEmpty else {
            return ("400 Bad Request", Self.page(success: false))
        }
        let expected = lock.withLock { expectedState }
        guard let expected, state == expected else {
            finish(.failure(VaultError.oidcStateMismatch))
            return ("200 OK", Self.page(success: false))
        }
        finish(.success(OIDCCallback(code: code, state: state)))
        return ("200 OK", Self.page(success: true))
    }

    static func page(success: Bool, notFound: Bool = false) -> String {
        let title = success ? "Signed in to iVaulted" : (notFound ? "Not found" : "Sign-in did not complete")
        let message = success
            ? "You can close this tab and return to iVaulted."
            : (notFound ? "Nothing here." : "Return to iVaulted for details and try again.")
        let symbol = success ? "&#10003;" : "!"
        let accent = success ? "#34c759" : "#ff9f0a"
        return """
        <!doctype html>
        <html lang="en"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">
        <title>\(title)</title>
        <style>
        :root { color-scheme: light dark; }
        body { margin:0; min-height:100vh; display:grid; place-items:center;
               font: 15px -apple-system, BlinkMacSystemFont, "SF Pro Text", sans-serif;
               background: light-dark(#f2f2f7, #1c1c1e); color: light-dark(#1c1c1e, #f2f2f7); }
        .card { text-align:center; padding:40px 48px; border-radius:24px;
                background: light-dark(rgba(255,255,255,.75), rgba(44,44,46,.75));
                box-shadow: 0 10px 40px rgba(0,0,0,.12); backdrop-filter: blur(20px); }
        .mark { width:56px; height:56px; margin:0 auto 16px; border-radius:50%; display:grid; place-items:center;
                background:\(accent); color:#fff; font-size:28px; font-weight:700; }
        h1 { font-size:20px; margin:0 0 8px; }
        p { margin:0; opacity:.7; }
        </style></head>
        <body><div class="card"><div class="mark">\(symbol)</div><h1>\(title)</h1><p>\(message)</p></div></body></html>
        """
    }
}

/// Thread-safe "resume once" guard.
private final class OneShot: @unchecked Sendable {
    private let lock = NSLock()
    private var fired = false
    func fire() -> Bool {
        lock.withLock {
            if fired { return false }
            fired = true
            return true
        }
    }
}

/// The OIDC browser sign-in flow used by the vault CLI (`vault login -method=oidc`).
public enum OIDCLogin {
    public static let defaultTimeout: Duration = .seconds(180)

    /// 1. listen on localhost, 2. ask Vault for the provider URL, 3. open it, 4. wait for the redirect,
    /// 5. check `state`, 6. exchange the code for a Vault token.
    public static func run(
        client: VaultClient,
        mount: String,
        role: String,
        ports: [UInt16] = LoopbackCallbackServer.defaultPorts,
        timeout: Duration = defaultTimeout,
        openURL: @escaping @Sendable (URL) async -> Bool
    ) async throws -> AuthInfo {
        let server = try await LoopbackCallbackServer.start(ports: ports)
        defer { server.stop() }

        let nonce = randomNonce()
        let authURL = try await client.oidcAuthURL(mount: mount, role: role, redirectURI: server.redirectURI, clientNonce: nonce)
        guard let state = URLComponents(url: authURL, resolvingAgainstBaseURL: false)?
            .queryItems?.first(where: { $0.name == "state" })?.value, !state.isEmpty else {
            throw VaultError.decoding("OIDC auth URL without state")
        }
        server.expectState(state)

        guard await openURL(authURL) else {
            throw VaultError.transport("Could not open the browser for sign-in.")
        }
        let callback = try await withTimeout(timeout) { try await server.waitForCallback() }
        guard callback.state == state else { throw VaultError.oidcStateMismatch }
        return try await client.oidcCallback(mount: mount, state: callback.state, code: callback.code, clientNonce: nonce)
    }

    static func randomNonce() -> String {
        var bytes = [UInt8](repeating: 0, count: 32)
        if SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) != errSecSuccess {
            bytes = (0..<32).map { _ in UInt8.random(in: .min ... .max) }
        }
        return Data(bytes).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    static func withTimeout<T: Sendable>(_ duration: Duration, _ operation: @escaping @Sendable () async throws -> T) async throws -> T {
        try await withThrowingTaskGroup(of: T.self) { group in
            group.addTask { try await operation() }
            group.addTask {
                try await Task.sleep(for: duration)
                throw VaultError.oidcTimedOut
            }
            defer { group.cancelAll() }
            guard let result = try await group.next() else { throw VaultError.oidcTimedOut }
            return result
        }
    }
}
