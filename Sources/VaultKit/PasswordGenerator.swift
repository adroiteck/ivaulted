import Foundation

/// Options for generated passwords and passphrases. Stored in settings (no secrets).
public struct GeneratorOptions: Codable, Sendable, Equatable {
    public enum Mode: String, Codable, Sendable, CaseIterable {
        case password
        case passphrase
    }

    public var mode: Mode = .password
    // Password
    public var length: Int = 20
    public var includeNumbers: Bool = true
    public var includeSymbols: Bool = true
    public var avoidAmbiguous: Bool = true
    // Passphrase
    public var wordCount: Int = 6
    public var separator: String = "-"
    public var capitalize: Bool = true
    public var includeNumberInPassphrase: Bool = true

    public static let lengthRange = 8...64
    public static let wordCountRange = 3...10

    public init() {}

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = GeneratorOptions()
        mode = (try? c.decodeIfPresent(Mode.self, forKey: .mode)) ?? d.mode
        length = try c.decodeIfPresent(Int.self, forKey: .length) ?? d.length
        includeNumbers = try c.decodeIfPresent(Bool.self, forKey: .includeNumbers) ?? d.includeNumbers
        includeSymbols = try c.decodeIfPresent(Bool.self, forKey: .includeSymbols) ?? d.includeSymbols
        avoidAmbiguous = try c.decodeIfPresent(Bool.self, forKey: .avoidAmbiguous) ?? d.avoidAmbiguous
        wordCount = try c.decodeIfPresent(Int.self, forKey: .wordCount) ?? d.wordCount
        separator = try c.decodeIfPresent(String.self, forKey: .separator) ?? d.separator
        capitalize = try c.decodeIfPresent(Bool.self, forKey: .capitalize) ?? d.capitalize
        includeNumberInPassphrase = try c.decodeIfPresent(Bool.self, forKey: .includeNumberInPassphrase) ?? d.includeNumberInPassphrase
    }
}

/// Generates passwords and passphrases with the system's cryptographically secure random source.
public enum PasswordGenerator {
    static let lowercase = Array("abcdefghijklmnopqrstuvwxyz")
    static let uppercase = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZ")
    static let digits = Array("0123456789")
    static let symbols = Array("!@#$%^&*()-_=+[]{};:,.?/~")
    /// Characters that are easy to confuse when read or typed.
    static let ambiguous = Set("Il1O0o|`'\";:,.")

    /// Character classes for `options` (each class guarantees at least one character).
    static func classes(for options: GeneratorOptions) -> [[Character]] {
        var sets = [lowercase, uppercase]
        if options.includeNumbers { sets.append(digits) }
        if options.includeSymbols { sets.append(symbols) }
        if options.avoidAmbiguous { sets = sets.map { $0.filter { !ambiguous.contains($0) } } }
        return sets.filter { !$0.isEmpty }
    }

    public static func generate(_ options: GeneratorOptions) -> String {
        var rng = SystemRandomNumberGenerator()
        return generate(options, using: &rng)
    }

    public static func generate<R: RandomNumberGenerator>(_ options: GeneratorOptions, using rng: inout R) -> String {
        switch options.mode {
        case .password: return password(options, using: &rng)
        case .passphrase: return passphrase(options, using: &rng)
        }
    }

    static func password<R: RandomNumberGenerator>(_ options: GeneratorOptions, using rng: inout R) -> String {
        let length = min(max(options.length, GeneratorOptions.lengthRange.lowerBound), GeneratorOptions.lengthRange.upperBound)
        let sets = classes(for: options)
        let pool = sets.flatMap { $0 }
        // One from each class, the rest from the whole pool, then shuffled.
        var characters = sets.map { $0.randomElement(using: &rng)! }
        while characters.count < length {
            characters.append(pool.randomElement(using: &rng)!)
        }
        characters.shuffle(using: &rng)
        return String(characters)
    }

    static func passphrase<R: RandomNumberGenerator>(_ options: GeneratorOptions, using rng: inout R) -> String {
        let count = min(max(options.wordCount, GeneratorOptions.wordCountRange.lowerBound), GeneratorOptions.wordCountRange.upperBound)
        var words = (0..<count).map { _ in Wordlist.words.randomElement(using: &rng)! }
        if options.capitalize {
            words = words.map { $0.prefix(1).uppercased() + $0.dropFirst() }
        }
        if options.includeNumberInPassphrase {
            let index = Int.random(in: 0..<words.count, using: &rng)
            words[index] += String(Int.random(in: 0...9, using: &rng))
        }
        return words.joined(separator: options.separator)
    }

    /// Entropy in bits of a password generated with `options` (what an attacker who knows the options faces).
    public static func entropyBits(for options: GeneratorOptions) -> Double {
        switch options.mode {
        case .password:
            let pool = Double(classes(for: options).reduce(0) { $0 + $1.count })
            return Double(options.length) * log2(pool)
        case .passphrase:
            var bits = Double(options.wordCount) * log2(Double(Wordlist.words.count))
            if options.includeNumberInPassphrase { bits += log2(10) + log2(Double(options.wordCount)) }
            return bits
        }
    }
}

/// Strength rating from estimated entropy.
public enum PasswordStrength: Int, Sendable, Comparable, CaseIterable {
    case veryWeak, weak, fair, strong, veryStrong

    public static func < (lhs: Self, rhs: Self) -> Bool { lhs.rawValue < rhs.rawValue }

    public init(bits: Double) {
        switch bits {
        case ..<28: self = .veryWeak
        case ..<36: self = .weak
        case ..<60: self = .fair
        case ..<80: self = .strong
        default: self = .veryStrong
        }
    }

    public var label: String {
        switch self {
        case .veryWeak: return "Very weak"
        case .weak: return "Weak"
        case .fair: return "Fair"
        case .strong: return "Strong"
        case .veryStrong: return "Very strong"
        }
    }

    /// Rough entropy estimate for a password a person typed: character pool × length,
    /// discounted for repeats, sequences and very common passwords.
    public static func estimateBits(_ password: String) -> Double {
        guard !password.isEmpty else { return 0 }
        let lowered = password.lowercased()
        if commonPasswords.contains(lowered) { return 5 }

        var pool = 0
        if password.contains(where: \.isLowercase) { pool += 26 }
        if password.contains(where: \.isUppercase) { pool += 26 }
        if password.contains(where: \.isNumber) { pool += 10 }
        if password.contains(where: { !$0.isLetter && !$0.isNumber && !$0.isWhitespace }) { pool += 33 }
        if password.contains(where: \.isWhitespace) { pool += 1 }
        if password.unicodeScalars.contains(where: { !$0.isASCII }) { pool += 100 }

        // Count only characters that are not a repeat or a step of a run (aaa, abc, 123, cba).
        let scalars = Array(lowered.unicodeScalars.map(\.value))
        var effective = 1.0
        for i in 1..<max(scalars.count, 1) where i < scalars.count {
            let step = Int64(scalars[i]) - Int64(scalars[i - 1])
            let previousStep = i >= 2 ? Int64(scalars[i - 1]) - Int64(scalars[i - 2]) : Int64.max
            if step == 0 || (abs(step) == 1 && step == previousStep) {
                effective += 0.25
            } else {
                effective += 1
            }
        }
        return effective * log2(Double(max(pool, 2)))
    }

    public static func of(_ password: String) -> PasswordStrength {
        PasswordStrength(bits: estimateBits(password))
    }

    static let commonPasswords: Set<String> = [
        "password", "123456", "12345678", "123456789", "1234567890", "qwerty", "qwertyuiop", "abc123",
        "password1", "password123", "111111", "000000", "iloveyou", "admin", "welcome", "letmein",
        "monkey", "dragon", "football", "baseball", "sunshine", "princess", "master", "shadow",
        "trustno1", "passw0rd", "p@ssw0rd", "p@ssword", "changeme", "secret", "login", "root", "toor",
        "qwerty123", "1q2w3e4r", "zaq12wsx", "starwars", "superman", "hello", "freedom", "whatever",
    ]
}
