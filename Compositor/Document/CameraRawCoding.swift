import Foundation

extension KeyedDecodingContainer {
    /// Reads `key` into `value` when it's there, leaving the value it had when it isn't.
    nonisolated func read<Value: Decodable>(_ key: Key, into value: inout Value) throws {
        if let found = try decodeIfPresent(Value.self, forKey: key) { value = found }
    }
}
