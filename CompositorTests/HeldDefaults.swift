import Foundation

/// Preferences of a test's own that never reach the disk. A suite (`UserDefaults(suiteName:)`) leaves its file in the user's
/// Library/Preferences for good, emptied or not.
final class HeldDefaults: UserDefaults {
    private var values: [String: Any] = [:]
    override func object(forKey name: String) -> Any? { values[name] }
    override func data(forKey name: String) -> Data? { values[name] as? Data }
    override func stringArray(forKey name: String) -> [String]? { values[name] as? [String] }
    override func bool(forKey name: String) -> Bool { values[name] as? Bool ?? false }
    override func integer(forKey name: String) -> Int { values[name] as? Int ?? 0 }
    override func set(_ value: Any?, forKey name: String) {
        // The real ones take nothing else either.
        precondition(value.map { PropertyListSerialization.propertyList($0, isValidFor: .binary) } ?? true)
        values[name] = value
    }
    override func set(_ value: Bool, forKey name: String) { values[name] = value }
    override func set(_ value: Int, forKey name: String) { values[name] = value }
    override func removeObject(forKey name: String) { values[name] = nil }
}
