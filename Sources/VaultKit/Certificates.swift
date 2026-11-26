import Foundation
import Security

/// Loading CA certificates (PEM or DER) for servers that use a private CA,
/// the equivalent of the Vault CLI's `VAULT_CACERT`.
public enum Certificates {
    public enum LoadError: Error, Equatable, LocalizedError {
        case noCertificates
        case invalidCertificate

        public var errorDescription: String? {
            switch self {
            case .noCertificates: return "The file does not contain a certificate."
            case .invalidCertificate: return "The file contains an invalid certificate."
            }
        }
    }

    /// Returns the DER encoding of every certificate in `data`, which may be PEM (one or more blocks) or DER.
    public static func derCertificates(from data: Data) throws -> [Data] {
        let text = String(decoding: data, as: UTF8.self)
        let begin = "-----BEGIN CERTIFICATE-----"
        let end = "-----END CERTIFICATE-----"
        if text.contains(begin) {
            var result: [Data] = []
            var remainder = Substring(text)
            while let start = remainder.range(of: begin), let stop = remainder.range(of: end, range: start.upperBound..<remainder.endIndex) {
                let body = remainder[start.upperBound..<stop.lowerBound]
                    .components(separatedBy: .whitespacesAndNewlines).joined()
                guard let der = Data(base64Encoded: body), SecCertificateCreateWithData(nil, der as CFData) != nil else {
                    throw LoadError.invalidCertificate
                }
                result.append(der)
                remainder = remainder[stop.upperBound...]
            }
            if result.isEmpty { throw LoadError.noCertificates }
            return result
        }
        guard SecCertificateCreateWithData(nil, data as CFData) != nil else { throw LoadError.noCertificates }
        return [data]
    }

    /// Re-encodes DER certificates as a PEM bundle (for storage in settings).
    public static func pem(from derCertificates: [Data]) -> String {
        derCertificates.map { der in
            let base64 = der.base64EncodedString(options: [.lineLength64Characters, .endLineWithLineFeed])
            return "-----BEGIN CERTIFICATE-----\n\(base64)\n-----END CERTIFICATE-----\n"
        }.joined()
    }

    /// Human-readable subject summary (common name) of a DER certificate.
    public static func subjectSummary(of der: Data) -> String? {
        guard let certificate = SecCertificateCreateWithData(nil, der as CFData) else { return nil }
        return SecCertificateCopySubjectSummary(certificate) as String?
    }
}

/// Session delegate that additionally trusts the given CA certificates (system roots stay trusted).
/// Hostname validation is unchanged: the server trust object carries the SSL policy for the host.
final class CustomCATrustDelegate: NSObject, URLSessionDelegate, @unchecked Sendable {
    private let anchors: [SecCertificate]

    init(derCertificates: [Data]) {
        anchors = derCertificates.compactMap { SecCertificateCreateWithData(nil, $0 as CFData) }
    }

    func urlSession(
        _ session: URLSession,
        didReceive challenge: URLAuthenticationChallenge
    ) async -> (URLSession.AuthChallengeDisposition, URLCredential?) {
        guard challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust,
              let trust = challenge.protectionSpace.serverTrust,
              !anchors.isEmpty else {
            return (.performDefaultHandling, nil)
        }
        SecTrustSetAnchorCertificates(trust, anchors as CFArray)
        SecTrustSetAnchorCertificatesOnly(trust, false)
        var error: CFError?
        guard SecTrustEvaluateWithError(trust, &error) else {
            return (.cancelAuthenticationChallenge, nil)
        }
        return (.useCredential, URLCredential(trust: trust))
    }
}
