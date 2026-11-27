import XCTest
@testable import VaultKit

final class GeneratorTests: XCTestCase {
    /// Deterministic generator for reproducible structure checks (not used by the app).
    struct SeededRNG: RandomNumberGenerator {
        var state: UInt64
        mutating func next() -> UInt64 {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return z ^ (z >> 31)
        }
    }

    func testPasswordLengthAndRequiredClasses() {
        var options = GeneratorOptions()
        for length in [8, 20, 64] {
            options.length = length
            for _ in 0..<200 {
                let password = PasswordGenerator.generate(options)
                XCTAssertEqual(password.count, length)
                XCTAssertTrue(password.contains(where: \.isLowercase))
                XCTAssertTrue(password.contains(where: \.isUppercase))
                XCTAssertTrue(password.contains(where: \.isNumber))
                XCTAssertTrue(password.contains(where: { PasswordGenerator.symbols.contains($0) }))
            }
        }
    }

    func testLengthIsClamped() {
        var options = GeneratorOptions()
        options.length = 2
        XCTAssertEqual(PasswordGenerator.generate(options).count, 8)
        options.length = 500
        XCTAssertEqual(PasswordGenerator.generate(options).count, 64)
    }

    func testTogglesExcludeCharacterClasses() {
        var options = GeneratorOptions()
        options.includeNumbers = false
        options.includeSymbols = false
        options.avoidAmbiguous = false
        for _ in 0..<200 {
            let password = PasswordGenerator.generate(options)
            XCTAssertTrue(password.allSatisfy(\.isLetter), password)
        }
    }

    func testAvoidAmbiguous() {
        var options = GeneratorOptions()
        options.length = 64
        options.avoidAmbiguous = true
        for _ in 0..<200 {
            XCTAssertTrue(PasswordGenerator.generate(options).allSatisfy { !PasswordGenerator.ambiguous.contains($0) })
        }
    }

    func testPasswordsAreNotRepeated() {
        let options = GeneratorOptions()
        let passwords = Set((0..<1000).map { _ in PasswordGenerator.generate(options) })
        XCTAssertEqual(passwords.count, 1000)
    }

    func testPassphraseShape() {
        var options = GeneratorOptions()
        options.mode = .passphrase
        options.wordCount = 6
        options.separator = "."
        options.capitalize = true
        options.includeNumberInPassphrase = true
        var rng = SeededRNG(state: 42)
        for _ in 0..<200 {
            let phrase = PasswordGenerator.generate(options, using: &rng)
            let words = phrase.split(separator: ".")
            XCTAssertEqual(words.count, 6, phrase)
            XCTAssertTrue(words.allSatisfy { $0.first?.isUppercase == true }, phrase)
            XCTAssertEqual(phrase.filter(\.isNumber).count, 1, phrase)
        }
        options.capitalize = false
        options.includeNumberInPassphrase = false
        options.separator = "-"
        let plain = PasswordGenerator.generate(options, using: &rng)
        XCTAssertTrue(plain.split(separator: "-").allSatisfy { Wordlist.words.contains(String($0)) }, plain)
    }

    func testWordlistQuality() {
        let words = Wordlist.words
        XCTAssertGreaterThanOrEqual(words.count, 1024)
        XCTAssertEqual(Set(words).count, words.count)
        XCTAssertTrue(words.allSatisfy { $0.count >= 3 && $0.count <= 9 && $0.allSatisfy { ("a"..."z").contains($0) } })
    }

    func testEntropy() {
        var options = GeneratorOptions()
        options.length = 20
        options.avoidAmbiguous = false
        // 26 + 26 + 10 + 25 symbols = 87 characters
        XCTAssertEqual(PasswordGenerator.entropyBits(for: options), 20 * log2(87), accuracy: 0.001)
        XCTAssertEqual(PasswordStrength(bits: PasswordGenerator.entropyBits(for: options)), .veryStrong)

        options.mode = .passphrase
        options.wordCount = 6
        options.includeNumberInPassphrase = false
        XCTAssertEqual(PasswordGenerator.entropyBits(for: options), 6 * log2(Double(Wordlist.words.count)), accuracy: 0.001)
        XCTAssertGreaterThanOrEqual(PasswordStrength(bits: PasswordGenerator.entropyBits(for: GeneratorOptions())), .strong)
    }

    func testStrengthEstimates() {
        XCTAssertEqual(PasswordStrength.of(""), .veryWeak)
        XCTAssertEqual(PasswordStrength.of("password"), .veryWeak)
        XCTAssertEqual(PasswordStrength.of("P@ssw0rd"), .veryWeak, "common passwords are rated very weak")
        XCTAssertEqual(PasswordStrength.of("aaaaaaaaaaaa"), .veryWeak)
        XCTAssertLessThan(PasswordStrength.estimateBits("abcdefghijkl"), PasswordStrength.estimateBits("qmzrtxwvbnlk"))
        XCTAssertEqual(PasswordStrength.of("kT9#mQ2$vL7!pX4&"), .veryStrong)
        XCTAssertGreaterThan(PasswordStrength.of("correct-horse-battery-staple"), .fair)
    }

    func testSettingsRoundTripIncludesGenerator() throws {
        var settings = AppSettings()
        settings.generator.mode = .passphrase
        settings.generator.wordCount = 8
        let decoded = try JSONDecoder().decode(AppSettings.self, from: JSONEncoder().encode(settings))
        XCTAssertEqual(decoded, settings)
        let legacy = try JSONDecoder().decode(AppSettings.self, from: Data("{}".utf8))
        XCTAssertEqual(legacy.generator, GeneratorOptions())
    }
}
