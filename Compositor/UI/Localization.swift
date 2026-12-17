import AppKit

extension String {
    /// This English text in the app's language, looked up in Localizable.strings by the English itself. For names made
    /// at run time that are also identifiers, such as an enum's raw value saved in projects or a shortcut's title, whose
    /// English has to stay as it is; text written in place uses SwiftUI's own lookup or `String(localized:)`.
    nonisolated var localized: String { Bundle.main.localizedString(forKey: self, value: self, table: nil) }
}

/// The language the app's text is shown in: the system's, or one chosen in Settings. macOS reads the choice as the app
/// starts, so a new one takes effect when Compositor next opens; Settings offers to restart it then and there.
enum AppLanguage: String, CaseIterable, Identifiable {
    case system = "", english = "en", simplifiedChinese = "zh-Hans"

    var id: Self { self }

    /// Each language by its own name, as language menus show them; System in the app's current language.
    var title: String {
        switch self {
        case .system: String(localized: "System")
        case .english: "English"
        case .simplifiedChinese: "简体中文"
        }
    }

    private static let defaultsKey = "AppleLanguages"

    /// The one chosen in Settings, or System when none is: the app's own preference, not the system-wide list that
    /// `UserDefaults.standard` falls back to.
    static var chosen: AppLanguage {
        guard let identifier = Bundle.main.bundleIdentifier,
              let languages = UserDefaults.standard.persistentDomain(forName: identifier)?[defaultsKey] as? [String],
              let first = languages.first else { return .system }
        if let language = AppLanguage(rawValue: first), language != .system { return language }
        return first.hasPrefix("zh") ? .simplifiedChinese : first.hasPrefix("en") ? .english : .system
    }

    /// The language the app is showing now, which a choice made since it opened hasn't changed yet. Read first as the
    /// app starts (see the app delegate), so it's the choice from before any made in Settings.
    static let showing: AppLanguage = chosen

    /// Remembers the choice for the next time the app opens.
    func choose() {
        if self == .system { UserDefaults.standard.removeObject(forKey: Self.defaultsKey) }
        else { UserDefaults.standard.set([rawValue], forKey: Self.defaultsKey) }
    }

    /// Set by Restart Now in Settings: once the quit goes ahead, a new copy of the app opens (see the app delegate).
    static var relaunchesOnQuit = false

    /// Opens a new copy of the app, for a quit that's going ahead to hand over to.
    static func relaunch() {
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.createsNewApplicationInstance = true
        NSWorkspace.shared.openApplication(at: Bundle.main.bundleURL, configuration: configuration)
    }
}
