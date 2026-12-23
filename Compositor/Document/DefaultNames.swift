import Foundation

/// The names new layers, folders and documents are given, in the language the app is used in. Nothing finds a layer by
/// one: a project made in one language works the same in another, and a new name only avoids those already there.
nonisolated enum DefaultName {
    static var untitled: String { String(localized: "Untitled") }
    static func untitled(_ number: Int) -> String { String(localized: "Untitled \(String(number))") }
    static func layer(_ number: Int) -> String { String(localized: "Layer \(String(number))") }
    static func folder(_ number: Int) -> String { String(localized: "Folder \(String(number))") }
    static func shape(_ kind: ShapeKind, _ number: Int) -> String { "\(kind.rawValue.localized) \(number)" }
    static func page(_ number: Int) -> String { String(localized: "Page \(String(number))") }
    static func snapshot(_ number: Int) -> String { String(localized: "Snapshot \(String(number))") }
    static func copy(of name: String) -> String { String(localized: "\(name) copy") }

    /// The first of the numbered names no layer has.
    static func free(_ name: (Int) -> String, among layers: [ImageLayer]) -> String {
        let taken = Set(layers.map(\.name))
        var number = 1
        while taken.contains(name(number)) { number += 1 }
        return name(number)
    }
}
