import Foundation

/// User preferences. Contains no secrets, so it is safe to sync (e.g. via iCloud key-value storage).
public struct AppSettings: Codable, Sendable, Equatable {
    /// KV v2 mount where new items are saved, e.g. `secret/`.
    public var saveMount: String = "secret/"
    /// Folder inside `saveMount`, e.g. `logins/`.
    public var saveFolder: String = "logins/"
    /// Recycle Bin items older than this are permanently deleted. 0 = never.
    public var recycleBinRetentionDays: Int = 30
    /// Lock after this many minutes without activity. 0 = never.
    public var autoLockMinutes: Int = 5
    public var lockOnSleep: Bool = true
    /// Unlock with Touch ID / the Mac password instead of only on app launch.
    public var requireUnlock: Bool = true
    public var clipboardClearSeconds: Int = 60
    public var quickSearchEnabled: Bool = true
    public var quickSearchShortcut: KeyShortcut = .defaultQuickSearch
    public var showMenuBarIcon: Bool = true
    public var generator: GeneratorOptions = .init()

    public init() {}

    public init(from decoder: Decoder) throws {
        // Every field is optional so new settings never break older saved data.
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let defaults = AppSettings()
        saveMount = try c.decodeIfPresent(String.self, forKey: .saveMount) ?? defaults.saveMount
        saveFolder = try c.decodeIfPresent(String.self, forKey: .saveFolder) ?? defaults.saveFolder
        recycleBinRetentionDays = try c.decodeIfPresent(Int.self, forKey: .recycleBinRetentionDays) ?? defaults.recycleBinRetentionDays
        autoLockMinutes = try c.decodeIfPresent(Int.self, forKey: .autoLockMinutes) ?? defaults.autoLockMinutes
        lockOnSleep = try c.decodeIfPresent(Bool.self, forKey: .lockOnSleep) ?? defaults.lockOnSleep
        requireUnlock = try c.decodeIfPresent(Bool.self, forKey: .requireUnlock) ?? defaults.requireUnlock
        clipboardClearSeconds = try c.decodeIfPresent(Int.self, forKey: .clipboardClearSeconds) ?? defaults.clipboardClearSeconds
        quickSearchEnabled = try c.decodeIfPresent(Bool.self, forKey: .quickSearchEnabled) ?? defaults.quickSearchEnabled
        quickSearchShortcut = try c.decodeIfPresent(KeyShortcut.self, forKey: .quickSearchShortcut) ?? defaults.quickSearchShortcut
        showMenuBarIcon = try c.decodeIfPresent(Bool.self, forKey: .showMenuBarIcon) ?? defaults.showMenuBarIcon
        generator = try c.decodeIfPresent(GeneratorOptions.self, forKey: .generator) ?? defaults.generator
    }

    /// `saveMount` normalized to end with `/`.
    public var normalizedSaveMount: String {
        let trimmed = saveMount.trimmingCharacters(in: CharacterSet(charactersIn: "/ "))
        return trimmed.isEmpty ? "secret/" : trimmed + "/"
    }

    /// `saveFolder` normalized to `""` or `name/`.
    public var normalizedSaveFolder: String {
        let trimmed = saveFolder.trimmingCharacters(in: CharacterSet(charactersIn: "/ "))
        return trimmed.isEmpty ? "" : trimmed + "/"
    }
}

/// A keyboard shortcut stored as a virtual key code + modifier names.
public struct KeyShortcut: Codable, Sendable, Equatable {
    /// Carbon virtual key code (e.g. 49 = Space).
    public var keyCode: UInt32
    public var command: Bool
    public var option: Bool
    public var control: Bool
    public var shift: Bool

    public init(keyCode: UInt32, command: Bool = false, option: Bool = false, control: Bool = false, shift: Bool = false) {
        self.keyCode = keyCode
        self.command = command
        self.option = option
        self.control = control
        self.shift = shift
    }

    /// ⌥⌘Space
    public static let defaultQuickSearch = KeyShortcut(keyCode: 49, command: true, option: true)

    public var hasModifier: Bool { command || option || control }

    public var displayString: String {
        var text = ""
        if control { text += "⌃" }
        if option { text += "⌥" }
        if shift { text += "⇧" }
        if command { text += "⌘" }
        return text + Self.keyName(keyCode)
    }

    static func keyName(_ code: UInt32) -> String {
        let names: [UInt32: String] = [
            49: "Space", 36: "↩", 48: "⇥", 53: "⎋", 51: "⌫",
            0: "A", 11: "B", 8: "C", 2: "D", 14: "E", 3: "F", 5: "G", 4: "H", 34: "I", 38: "J", 40: "K",
            37: "L", 46: "M", 45: "N", 31: "O", 35: "P", 12: "Q", 15: "R", 1: "S", 17: "T", 32: "U",
            9: "V", 13: "W", 7: "X", 16: "Y", 6: "Z",
            29: "0", 18: "1", 19: "2", 20: "3", 21: "4", 23: "5", 22: "6", 26: "7", 28: "8", 25: "9",
            47: ".", 43: ",", 44: "/", 41: ";", 39: "'", 33: "[", 30: "]", 42: "\\", 27: "-", 24: "=", 50: "`",
        ]
        return names[code] ?? "Key \(code)"
    }
}

/// Persists `AppSettings` in UserDefaults.
public struct SettingsStore {
    public static let defaultsKey = "settings.v1"
    private let defaults: UserDefaults

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    public func load() -> AppSettings {
        guard let data = defaults.data(forKey: Self.defaultsKey),
              let settings = try? JSONDecoder().decode(AppSettings.self, from: data) else { return AppSettings() }
        return settings
    }

    public func save(_ settings: AppSettings) {
        guard let data = try? JSONEncoder().encode(settings) else { return }
        defaults.set(data, forKey: Self.defaultsKey)
    }
}
