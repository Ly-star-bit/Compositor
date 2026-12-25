import Foundation
import Testing
@testable import Compositor

/// The Edit menu says "Undo Brush Stroke" in the person's language, from the name each edit is recorded under. These go
/// through every name the app records and look it up in the Chinese table: one added without its Chinese is named here.
@MainActor
struct UndoNameTests {
    /// Names put together from a kind, by the expression that makes them: what it can come out as.
    private static let made: [String: [String]] = [
        #"kind == "pixel" ? "New Blank Layer" : "New Group""#: ["New Blank Layer", "New Group"],
        #"(visible ? "Show " : "Hide ") + (selectedLayerIDs.count > 1 ? "Layers" : "Layer")"#:
            ["Show Layers", "Show Layer", "Hide Layers", "Hide Layer"],
        #""Align " + alignment.rawValue"#: LayerAlignment.allCases.map { "Align " + $0.rawValue },
        #""Distribute " + distribution.rawValue"#: LayerDistribution.allCases.map { "Distribute " + $0.rawValue },
        #""New \(kind.rawValue) Adjustment""#: AdjustmentKind.allCases.map { "New \($0.rawValue) Adjustment" },
        #""Edit \(original.kind.rawValue) Adjustment""#: AdjustmentKind.allCases.map { "Edit \($0.rawValue) Adjustment" },
        #""Edit \(old.kind.rawValue) Adjustment""#: AdjustmentKind.allCases.map { "Edit \($0.rawValue) Adjustment" },
        #"(isAdded ? "Add " : "Edit ") + editing.kind.rawValue"#:
            LayerEffectKind.allCases.flatMap { ["Edit " + $0.rawValue, "Add " + $0.rawValue] },
        #""Copy " + kind.rawValue"#: LayerEffectKind.allCases.map { "Copy " + $0.rawValue },
        #"(enabled ? "Hide " : "Show ") + kind.rawValue"#: LayerEffectKind.allCases.flatMap { ["Hide " + $0.rawValue, "Show " + $0.rawValue] },
        #""Remove " + selectedEffect.kind.rawValue"#: LayerEffectKind.allCases.map { "Remove " + $0.rawValue },
        "edit.kind.rawValue": FilterKind.allCases.map(\.rawValue),
        "edit.name": ["Match Color", "Select and Mask", "Remove Stray Hairs"],
        "draft.kind.rawValue": ShapeKind.allCases.map(\.rawValue),
        "warp.mode == .liquify && warp.liquify != .push ? warp.liquify.rawValue : warp.mode.rawValue":
            LiquifyMode.allCases.map(\.rawValue) + BlurToolMode.allCases.map(\.rawValue),
        "plan.action": ["Merge Layers", "Merge Group", "Merge Down"],
        // The parts of people the Select menu has.
        #""Select \(part.rawValue)""#: ["Select Skin", "Select Hair", "Select Lips"],
        // Made in the person's language already.
        "title": [],
        // Handed on: the caller's name, looked up where it is given.
        "name": [], "actionName": [], "editName": [], "stroke.editName": [], "String": [], "String?": [],
    ]
    /// The functions that take an edit's name as `name:`, apart from `beginEdit`.
    private static let named = ["applySelection", "setSelection", "setEffects", "commitRasterEdit", "applyPixelEdit", "move"]

    @Test(.enabled(if: AppSources.canRead)) func everyUndoNameHasItsChinese() throws {
        let table = try AppSources.chinese()
        var found: [String: String] = [:], unknown: [String] = []
        for file in try AppSources.all() {
            for expression in Self.names(in: file.text) {
                if let names = Self.made[expression] {
                    for name in names { found[name] = file.path }
                } else if Self.isPlain(expression) {
                    for name in Self.literals(expression) { found[name] = file.path }
                } else { unknown.append("\(file.path): \(expression)") }
            }
        }
        #expect(unknown.isEmpty, "a name made in a new way: say in `made` what it can come out as")
        #expect(found.count > 150, "the names are read: \(found.count)")
        for known in ["Brush Stroke", "Paint Mask", "Fill Mask", "Move Pixels", "Duplicate Layers", "New Group", "Lasso", "Gaussian Blur"] {
            #expect(found[known] != nil, "\(known) is among them")
        }
        let missing = found.filter { table[$0.key] == nil }.map { "\($0.key) (\($0.value))" }.sorted()
        #expect(missing.isEmpty, "no Chinese for \(missing.count): \(missing.joined(separator: ", "))")
    }

    /// Every expression an edit's name is given by, on one line.
    static func names(in source: String) -> [String] {
        var result: [String] = []
        let code = source.replacing(#/(?m)^\s*//.*$/#, with: "")
        for call in code.matches(of: #/(\w+)\(/#) {
            let function = String(call.1)
            // The declarations of those functions are read for their defaults only.
            let arguments = Self.arguments(code[call.range.upperBound...])
            if function == "beginEdit", let first = arguments.first, !first.hasPrefix("_ ") { result.append(first) }
            for argument in arguments {
                for label in ["editName:", "actionName:"] + (Self.named.contains(function) ? ["name:"] : []) where argument.hasPrefix(label) {
                    var value = argument.dropFirst(label.count).trimmingCharacters(in: .whitespaces)
                    if value.hasPrefix("String = ") { value = String(value.dropFirst(9)) }
                    result.append(value)
                }
            }
        }
        for assignment in code.matches(of: #/\.editName = (.+)/#) { result.append(String(assignment.1)) }
        return result.map { $0.replacing(#/\s+/#, with: " ").trimmingCharacters(in: .whitespaces) }
    }

    /// The arguments of a call, from just after its parenthesis.
    private static func arguments(_ text: Substring) -> [String] {
        var depth = 0, quoted = false, escaped = false, current = "", result: [String] = []
        for character in text {
            if quoted {
                current.append(character)
                if escaped { escaped = false } else if character == "\\" { escaped = true } else if character == "\"" { quoted = false }
                continue
            }
            switch character {
            case "\"": quoted = true
            case "(", "[", "{": depth += 1
            case ")", "]", "}":
                if depth == 0 { return result + [current.trimmingCharacters(in: .whitespacesAndNewlines)] }
                depth -= 1
            case "," where depth == 0:
                result.append(current.trimmingCharacters(in: .whitespacesAndNewlines)); current = ""
                continue
            default: break
            }
            current.append(character)
        }
        return result
    }

    /// Whole names chosen between, or one: not put together from parts.
    private static func isPlain(_ expression: String) -> Bool {
        let outside = expression.replacing(#/"(?:[^"\\]|\\.)*"/#, with: "")
        return expression.contains("\"") && !outside.contains("+") && !outside.contains("rawValue")
            && (!expression.contains("\\(") || expression.hasPrefix("String(localized: "))
    }
    /// The names in it, an interpolation as the table has it.
    private static func literals(_ expression: String) -> [String] {
        expression.matches(of: #/"((?:[^"\\]|\\.)*)"/#).map { String($0.1).replacing(#/\\\([^)]*\)/#, with: "%@") }
    }
}
