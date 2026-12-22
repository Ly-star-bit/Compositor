import AppKit
import Foundation
import SwiftUI
import Testing
@testable import Compositor

/// Every menu command in Keyboard Shortcuts: what is listed against what the menus have, and keys given, refused and kept.
@MainActor
struct MenuShortcutTests {
    private func settings(saving saved: [String: ShortcutChord] = [:]) throws -> ShortcutSettings {
        let defaults = try #require(UserDefaults(suiteName: "MenuShortcutTests-\(UUID().uuidString)"))
        if !saved.isEmpty { defaults.set(try JSONEncoder().encode(saved), forKey: "keyboardShortcuts.v1") }
        return ShortcutSettings(defaults: defaults)
    }
    private var menus: [ShortcutDefinition] { ShortcutDefinition.all.filter(\.isMenu) }

    /// The menu bar's source: every button and toggle in it takes its key from the list. A command added to a menu without
    /// a line in `ShortcutMenu.commands` is named here.
    @Test(.enabled(if: AppSources.canRead)) func everyMenuItemHasALineInTheList() throws {
        let source = try AppSources.text("CompositorApp.swift")
        let start = try #require(source.range(of: "private func filterMenuItem")), end = try #require(source.range(of: "        Settings {"))
        let code = source[start.lowerBound..<end.lowerBound]
        // Each item's text runs to the next item's.
        let starts = code.matches(of: #/\b(?:Button|Toggle)\(/#).map(\.range.lowerBound)
        #expect(starts.count > 100, "the menus are read")
        // The files and profiles on this Mac, which aren't commands.
        let notCommands = ["Button(url.deletingPathExtension()", "Toggle(profile.name"]
        var given: Set<String> = []
        for (index, from) in starts.enumerated() {
            let item = code[from..<(starts.indices.contains(index + 1) ? starts[index + 1] : code.endIndex)]
            let name = item.prefix { $0 != "\n" }
            if notCommands.contains(where: { item.hasPrefix($0) }) { continue }
            #expect(item.contains(#/\.(assignable|configuredKeyboard|keyboard)[Ss]hortcut\(/#), "no key can be given to: \(name)")
            if let title = item.firstMatch(of: #/\.assignableShortcut\("([^"]+)"\)/#) { given.insert(String(title.1)) }
        }
        let listed = Set(menus.map(\.title))
        #expect(given.subtracting(listed).isEmpty, "no line in ShortcutMenu.commands")
        // And none is listed that no menu item asks for.
        let kinds = Set(FilterKind.allCases.map(\.rawValue) + AdjustmentKind.allCases.map(\.shortcutTitle) + LiquifyMode.allCases.map(\.shortcutTitle)
                        + LayerAlignment.allCases.map(\.shortcutTitle) + LayerDistribution.allCases.map(\.shortcutTitle) + ["Keyboard Shortcuts"])
        #expect(Set(menus.filter { $0.original.isNone }.map(\.title)).subtracting(given).subtracting(kinds).isEmpty, "no menu item takes its key")
    }

    @Test func everyCommandIsListedOnceAndNoneGainedAKey() {
        #expect(Set(ShortcutDefinition.all.map(\.id)).count == ShortcutDefinition.all.count)
        #expect(ShortcutDefinition.all.allSatisfy { $0.isMenu == ($0.menu != nil) })
        #expect(ShortcutSettings.problem(in: [:]) == nil)
        for title in [FilterKind.gaussianBlur.rawValue, FilterKind.cameraRaw.rawValue, "Curves Adjustment Layer", "Color Range",
                      "Portrait Retouch Panel", "AI Panel", "Film Simulation", "Liquify Push", "Align Left Edges", "Snap to Layers"] {
            #expect(menus.first { $0.title == title }?.original.isNone == true, "\(title)")
        }
        // Named so that the list, and a conflict, tell each from the others.
        #expect(Set(menus.map(\.path)).count == menus.count)
    }

    /// What a remapped key was stored under in 2.1.1, with the key each command had.
    @Test func shortcutsSavedBeforeKeepWorking() throws {
        let before: [(String, ShortcutChord)] = [
            ("Undo", .init("z", 1)), ("Redo", .init("z", 9)), ("New Canvas", .init("n", 1)), ("Open Project", .init("o", 1)),
            ("Save", .init("s", 1)), ("Save As", .init("s", 9)), ("Export PNG", .init("e", 9)), ("Export As", .init("s", 11)),
            ("Close Project", .init("w", 1)), ("Fit Canvas", .init("0", 1)), ("Search Commands", .init("f", 1)), ("Actual Pixels", .init("1", 1)),
            ("Zoom In", .init("=", 1)), ("Zoom Out", .init("-", 1)), ("Show Transform Controls", .init("h", 1)), ("Hide Others", .init("h", 3)),
            ("Cut", .init("x", 1)), ("Copy", .init("c", 1)), ("Copy Merged", .init("c", 9)), ("Paste", .init("v", 1)),
            ("Fill with Foreground", .init("\u{7f}", 2)), ("Fill with Background", .init("\u{7f}", 1)), ("Content-Aware Fill", .init("\u{7f}", 8)),
            ("Select All", .init("a", 1)), ("Deselect", .init("d", 1)), ("Inverse Selection", .init("i", 9)), ("Select Subject", .init("a", 3)),
            ("Last Filter", .init("f", 5)), ("Curves", .init("m", 1)), ("Levels", .init("l", 1)), ("Hue/Saturation", .init("u", 1)),
            ("Invert Pixels / Mask", .init("i", 1)), ("Canvas Size", .init("c", 3)), ("Image Size", .init("i", 3)),
            ("Transform Layer / Selection", .init("t", 1)), ("Duplicate / Layer via Copy", .init("j", 1)), ("Toggle Clipping Mask", .init("g", 3)),
            ("Group Layers", .init("g", 1)), ("Ungroup Layers", .init("g", 9)), ("New Blank Layer", .init("n", 9)),
            ("Move Layer Up", .init("]", 1)), ("Move Layer Down", .init("[", 1)), ("Merge Layers", .init("e", 1)), ("Stamp Visible", .init("e", 11)),
            ("Show Grid", .init("'", 1)), ("Show Guides", .init(";", 1)), ("Show Rulers", .init("r", 1)), ("Snap", .init(";", 9)),
            ("Lock Guides", .init(";", 3)), ("CMYK Proof Colors", .unassigned), ("CMYK Gamut Warning", .unassigned),
            ("Hide Compositor", .unassigned), ("Histogram", .unassigned)]
        for (title, chord) in before {
            #expect(menus.first { $0.id == "Menus:" + title }?.original == chord, "\(title)")
        }
        #expect(Set(menus.filter { !$0.original.isNone }.map(\.title)) == Set(before.filter { !$0.1.isNone }.map(\.0) + ["Select and Mask"]), "no new default keys but Photoshop's for the command that came with it")
        // A plain letter could be given to Histogram, and still can be used by whoever did.
        let settings = try settings(saving: ["Menus:Histogram": ShortcutChord("k"), "Menus:Save": ShortcutChord("k", 1)])
        #expect(settings.assigned("Histogram") == KeyboardShortcut("k", modifiers: []))
        #expect(settings.menu("s", modifiers: .command) == ShortcutChord("k", 1))
        settings.save(settings.overrides.merging(["Menus:Color Range": ShortcutChord("r", 5)]) { $1 })
        #expect(settings.assigned("Color Range") != nil && settings.assigned("Histogram") != nil)
    }

    @Test func aFilterTakesAKeyAndATakenOneIsRefusedByName() throws {
        let settings = try settings()
        settings.save(["Menus:Gaussian Blur": ShortcutChord("b", 5)])
        #expect(settings.assigned("Gaussian Blur") == KeyboardShortcut("b", modifiers: [.command, .control]))
        let taken = try #require(ShortcutSettings.problem(in: ["Menus:Gaussian Blur": ShortcutChord("e", 1)]))
        let blur = try #require(menus.first { $0.title == "Gaussian Blur" }), merge = try #require(menus.first { $0.title == "Merge Layers" })
        #expect(taken.contains(blur.path) && taken.contains(merge.path) && taken.contains("⌘E"), "\(taken)")
        // The canvas's own keys count too.
        #expect(ShortcutSettings.problem(in: ["Menus:Gaussian Blur": ShortcutChord("\u{f702}", 1)]) != nil)
        // A refused save changes nothing.
        settings.save(["Menus:Gaussian Blur": ShortcutChord("e", 1)])
        #expect(settings.assigned("Gaussian Blur") == KeyboardShortcut("b", modifiers: [.command, .control]))
    }

    /// Every line of the list has its Chinese, menu commands under the "…" their item may have.
    @Test(.enabled(if: AppSources.canRead)) func everyNameInTheListHasItsChinese() throws {
        let table = try AppSources.chinese()
        let missing = ShortcutDefinition.all.map { $0.shown ?? $0.title }.filter { table[$0] == nil && table[$0 + "…"] == nil }
        #expect(missing.isEmpty, "\(missing)")
        #expect(ShortcutMenu.allCases.allSatisfy { table[$0.rawValue] != nil })
    }

    /// The menu bar takes a plain letter before a text field sees it, so a new one can't be given; a function key can.
    @Test func aCommandNeedsAKeyThatIsNotTyped() throws {
        for chord in [ShortcutChord("k"), ShortcutChord("k", 8), ShortcutChord("l", 2)] {
            #expect(ShortcutSettings.problem(in: ["Menus:Trim": chord]) != nil)
        }
        let event = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [.function, .shift], timestamp: 0, windowNumber: 0,
                                                  context: nil, characters: "\u{f708}", charactersIgnoringModifiers: "\u{f708}",
                                                  isARepeat: false, keyCode: 96))
        let chord = ShortcutChord(event)
        #expect(chord.label == "⇧F5")
        #expect(ShortcutSettings.problem(in: ["Menus:Trim": chord]) == nil)
    }
}
