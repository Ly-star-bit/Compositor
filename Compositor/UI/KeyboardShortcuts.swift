import AppKit
import SwiftUI

struct ShortcutChord: Codable, Equatable, Hashable {
    var key: String
    var modifiers: Int
    init(_ key: String, _ modifiers: Int = 0) { self.key = key; self.modifiers = modifiers }
    /// No key: one the person cleared, or a menu command that ships without one until the person gives it one.
    static let unassigned = ShortcutChord("")
    var isNone: Bool { key.isEmpty }
    // Stable stored bits: Command, Option, Control, Shift.
    init(_ event: NSEvent) {
        let flags = event.modifierFlags
        modifiers = (flags.contains(.command) ? 1 : 0) | (flags.contains(.option) ? 2 : 0)
            | (flags.contains(.control) ? 4 : 0) | (flags.contains(.shift) ? 8 : 0)
        switch event.keyCode {
        case 51, 117: key = "\u{7f}"
        case 36, 76: key = "\r"
        case 53: key = "\u{1b}"
        case 48: key = "\t"
        case 49: key = " "
        case 123: key = "\u{f702}"
        case 124: key = "\u{f703}"
        case 125: key = "\u{f701}"
        case 126: key = "\u{f700}"
        default:
            let typed = event.charactersIgnoringModifiers?.lowercased() ?? ""
            key = ["{": "[", "}": "]", "+": "=", "_": "-" ][typed] ?? typed
        }
    }
    var eventModifiers: EventModifiers {
        var flags: EventModifiers = []
        if modifiers & 1 != 0 { flags.insert(.command) }
        if modifiers & 2 != 0 { flags.insert(.option) }
        if modifiers & 4 != 0 { flags.insert(.control) }
        if modifiers & 8 != 0 { flags.insert(.shift) }
        return flags
    }
    /// What SwiftUI applies to a menu item or button. The list records Delete as U+007F, as NSEvent reports it;
    /// SwiftUI's Delete key equivalent is U+0008.
    var keyboardShortcut: KeyboardShortcut? {
        key.first.map { KeyboardShortcut($0 == "\u{7f}" ? .delete : KeyEquivalent($0), modifiers: eventModifiers) }
    }
    /// A key equivalent as the list records it: SwiftUI's `.delete` (U+0008) is the Delete key, recorded as U+007F.
    static func recorded(_ key: KeyEquivalent) -> String {
        key == .delete ? "\u{7f}" : String(key.character)
    }
    var cocoaModifiers: NSEvent.ModifierFlags {
        var flags: NSEvent.ModifierFlags = []
        if modifiers & 1 != 0 { flags.insert(.command) }
        if modifiers & 2 != 0 { flags.insert(.option) }
        if modifiers & 4 != 0 { flags.insert(.control) }
        if modifiers & 8 != 0 { flags.insert(.shift) }
        return flags
    }
    var label: String {
        if isNone { return String(localized: "None") }
        if let key = key.unicodeScalars.first?.value, (0xf704...0xf726).contains(key) {
            return modifierLabel + "F\(key - 0xf703)"
        }
        let special = ["\u{7f}": String(localized: "Delete"), "\r": String(localized: "Return"), "\u{1b}": String(localized: "Esc"),
                       "\t": String(localized: "Tab"), " ": String(localized: "Space"),
                       "\u{f702}": "←", "\u{f703}": "→", "\u{f701}": "↓", "\u{f700}": "↑"]
        return modifierLabel + (special[key] ?? key.uppercased())
    }
    private var modifierLabel: String {
        (modifiers & 4 != 0 ? "⌃" : "") + (modifiers & 2 != 0 ? "⌥" : "")
            + (modifiers & 8 != 0 ? "⇧" : "") + (modifiers & 1 != 0 ? "⌘" : "")
    }
    /// Held with Command or Control, or a function key: nothing that could be typed.
    var isClearOfTyping: Bool { modifiers & 5 != 0 || key.unicodeScalars.first.map { (0xf704...0xf726).contains($0.value) } == true }
    func event(like event: NSEvent) -> NSEvent? {
        let codes: [String: UInt16] = ["\u{7f}": 51, "\r": 36, "\u{1b}": 53, "\t": 48, " ": 49,
                                       "\u{f702}": 123, "\u{f703}": 124, "\u{f701}": 125, "\u{f700}": 126,
                                       "=": 24, "-": 27]
        let shifted = modifiers & 8 != 0 ? (["[": "{", "]": "}", "=": "+", "-": "_"][key] ?? key) : key
        return NSEvent.keyEvent(with: event.type, location: event.locationInWindow, modifierFlags: cocoaModifiers,
            timestamp: event.timestamp, windowNumber: event.windowNumber, context: nil,
            characters: shifted, charactersIgnoringModifiers: shifted, isARepeat: event.isARepeat,
            keyCode: codes[key] ?? 0xffff)
    }
}

struct ShortcutDefinition: Identifiable {
    let title: String
    let group: String
    let original: ShortcutChord
    /// For a menu command: the menu it's in, and its name there when `title` isn't it.
    var menu: ShortcutMenu?
    var shown: String?
    /// The filter or adjustment it opens, which can be hidden from the menus (`FilterMenuSettings`).
    var filter: FilterKind?
    /// What a changed key is stored under, so it stays as it is.
    var id: String { "\(group):\(title)" }
    var isMenu: Bool { group == "Menus" }
    /// Its name in the list, in the language of the menus.
    var name: String {
        let key = shown ?? title
        let name = key.localized
        guard name == key else { return name }
        // Many a menu item is only in the table with its "…".
        let item = (key + "…").localized
        return item.hasSuffix("…") ? String(item.dropLast()) : item
    }
    /// Its name with the menu to find it in.
    var path: String { menu.map { $0.title + " › " + name } ?? name }

    static let all: [ShortcutDefinition] = {
        func entry(_ title: String, _ key: String, _ modifiers: Int = 0) -> ShortcutDefinition {
            .init(title: title, group: "Canvas & Layers", original: ShortcutChord(key, modifiers))
        }
        var result = ShortcutMenu.allCases.flatMap(\.commands)
        for (title, key) in [("Toggle Fullscreen: the canvas alone on black (Esc also leaves)", "f"), ("Select tool", "a"), ("Move / Transform tool", "v"), ("Hand tool", "h"),
            ("Zoom tool", "z"), ("Brush tool", "b"), ("Eraser", "e"), ("Spot Healing", "j"),
            ("Clone Stamp", "s"), ("Type tool", "t"), ("Gradient tool", "g"), ("Shape tool", "u"),
            ("Eyedropper tool", "i"), ("Marquee / cycle shape", "m"), ("Magic", "w"),
            ("Lasso / cycle mode", "l"), ("Blur / Smudge / Liquify", "r"), ("Crop tool", "c"),
            ("Swap foreground/background", "x"), ("Reset colors", "d"), ("Cycle tool mode", "\t"),
            ("Temporary Hand tool (hold)", " "), ("Delete selection / layer / effect / lasso point", "\u{7f}"),
            ("Apply current canvas operation", "\r"), ("Cancel current canvas operation", "\u{1b}"),
            ("Decrease brush size", "["), ("Increase brush size", "]")] {
            result.append(entry(title, key))
        }
        result += [entry("Decrease brush hardness", "[", 8), entry("Increase brush hardness", "]", 8),
                   entry("Previous blend mode", "-", 8), entry("Next blend mode", "=", 8),
                   entry("Cycle shape kind", "u", 8)]
        for digit in 0...9 { result.append(entry("Opacity digit \(digit) (type two for exact %)", String(digit))) }
        for (direction, key) in [("Left", "\u{f702}"), ("Right", "\u{f703}"), ("Up", "\u{f700}"), ("Down", "\u{f701}")] {
            result += [entry("Nudge \(direction) 1 px", key), entry("Nudge \(direction) 10 px", key, 8),
                       entry("Move selected pixels \(direction) 1 px", key, 1), entry("Move selected pixels \(direction) 10 px", key, 9)]
        }
        result.append(.init(title: "Finish editing text", group: "Text Editing", original: ShortcutChord("\r", 1)))
        for (title, key) in [("Decrease tracking", "\u{f702}"), ("Increase tracking", "\u{f703}"),
                             ("Decrease leading", "\u{f700}"), ("Increase leading", "\u{f701}")] {
            result.append(.init(title: title, group: "Text Editing", original: ShortcutChord(key, 2)))
            result.append(.init(title: title + " by 10", group: "Text Editing", original: ShortcutChord(key, 10)))
        }
        result.append(entry("Toggle Levels preview", "p", 2))
        return result
    }()
    /// The menu commands by the keys they ship with: the menus look theirs up each time they are drawn.
    static let menuCommands = Dictionary(uniqueKeysWithValues: all.filter { $0.isMenu && !$0.original.isNone }.map { ($0.original, $0) })
}

@MainActor @Observable
final class ShortcutSettings {
    static let shared = ShortcutSettings()
    private(set) var overrides: [String: ShortcutChord] = [:]
    private static let storageKey = "keyboardShortcuts.v1"
    private static let hideOthersMovedKey = "keyboardShortcuts.hideOthersMoved"
    private let defaults: UserDefaults
    /// `defaults` is the app's own everywhere but tests, which use a throwaway suite.
    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        guard let data = defaults.data(forKey: Self.storageKey),
              var saved = try? JSONDecoder().decode([String: ShortcutChord].self, from: data) else { return }
        // Before 1.8.4 the list called ⌥⌘H's command Hide Compositor, though it was Hide Others: a key saved under that
        // name was given to Hide Others, so it moves there once.
        if !defaults.bool(forKey: Self.hideOthersMovedKey) {
            defaults.set(true, forKey: Self.hideOthersMovedKey)
            if let chord = saved.removeValue(forKey: "Menus:Hide Compositor") {
                saved["Menus:Hide Others"] = chord
                if let moved = try? JSONEncoder().encode(saved) { defaults.set(moved, forKey: Self.storageKey) }
            }
        }
        // Saved shortcuts are taken one at a time, keeping each that still fits: one for a command that has since gone,
        // or one a new default now takes, drops alone rather than taking every other saved shortcut with it.
        let known = Set(ShortcutDefinition.all.map(\.id))
        var accepted: [String: ShortcutChord] = [:]
        for (id, chord) in saved.sorted(by: { $0.key < $1.key }) where known.contains(id) {
            var trial = accepted
            trial[id] = chord
            if Self.problem(in: trial, keeping: saved) == nil { accepted = trial }
        }
        overrides = accepted
    }
    func chord(_ definition: ShortcutDefinition) -> ShortcutChord { overrides[definition.id] ?? definition.original }
    func menu(_ key: KeyEquivalent, modifiers: EventModifiers) -> ShortcutChord {
        let bits = (modifiers.contains(.command) ? 1 : 0) | (modifiers.contains(.option) ? 2 : 0)
            | (modifiers.contains(.control) ? 4 : 0) | (modifiers.contains(.shift) ? 8 : 0)
        let original = ShortcutChord(ShortcutChord.recorded(key), bits)
        guard let definition = ShortcutDefinition.menuCommands[original] else { return original }
        return chord(definition)
    }
    /// The key the person gave a menu command that ships without one, by its title in the list; nil until they do.
    func assigned(_ title: String) -> KeyboardShortcut? { overrides["Menus:" + title]?.keyboardShortcut }
    func native(_ key: KeyEquivalent, modifiers: EventModifiers = []) -> ShortcutChord {
        let bits = (modifiers.contains(.command) ? 1 : 0) | (modifiers.contains(.option) ? 2 : 0)
            | (modifiers.contains(.control) ? 4 : 0) | (modifiers.contains(.shift) ? 8 : 0)
        let original = ShortcutChord(ShortcutChord.recorded(key), bits)
        guard let definition = ShortcutDefinition.all.first(where: { !$0.isMenu && $0.original == original }) else { return original }
        return chord(definition)
    }
    func save(_ values: [String: ShortcutChord]) {
        guard Self.problem(in: values, keeping: overrides) == nil, let data = try? JSONEncoder().encode(values) else { return }
        overrides = values
        defaults.set(data, forKey: Self.storageKey)
    }
    /// Why these keys can't be used, if they can't. A key in `saved` was accepted before, and stays.
    static func problem(in values: [String: ShortcutChord], keeping saved: [String: ShortcutChord] = [:]) -> String? {
        var assigned: [ShortcutChord: ShortcutDefinition] = [:]
        for definition in ShortcutDefinition.all {
            let chord = values[definition.id] ?? definition.original
            if chord.isNone { continue }
            guard chord.key.count == 1, (0...15).contains(chord.modifiers) else { return String(localized: "Choose a single key with optional modifiers.") }
            if definition.group == "Text Editing", chord.modifiers & 7 == 0 {
                return String(localized: "Text-editing shortcuts need Command, Option, or Control so they do not replace normal typing.")
            }
            // The menu bar takes a key before a text field does, so one of these can't be a letter.
            if definition.isMenu, definition.original.isNone, !chord.isClearOfTyping, saved[definition.id] != chord {
                return String(localized: "\(definition.path) needs a key with Command or Control, or a function key, so that it does not replace normal typing.")
            }
            if [ShortcutChord("q", 1), ShortcutChord(",", 1), ShortcutChord("m", 3)].contains(chord) {
                return String(localized: "\(chord.label) is reserved by macOS.")
            }
            if let other = assigned[chord] {
                return String(localized: "\(chord.label) is assigned to both \(other.path) and \(definition.path).")
            }
            assigned[chord] = definition
        }
        return nil
    }

    /// Translate only at the existing canvas/layer responder boundary. Native text
    /// fields and dialog controls retain their normal typing and navigation behavior.
    func canvasEvent(_ event: NSEvent) -> NSEvent? {
        let event = LatinKeys.event(event)
        let input = ShortcutChord(event)
        // A key that types nothing (a dead key on some layouts) reads as no key, as an unassigned command's does.
        guard !overrides.isEmpty, !input.isNone else { return event }
        if let definition = ShortcutDefinition.all.first(where: { $0.group == "Canvas & Layers" && chord($0) == input }) {
            return definition.original == input ? event : definition.original.event(like: event)
        }
        if ShortcutDefinition.all.contains(where: { $0.group != "Text Editing" && $0.original == input && chord($0) != input }) { return nil }
        // Letter tool shortcuts traditionally also accept Shift. Follow the base
        // assignment unless Shift has its own explicit command (e.g. cycle shape).
        if input.modifiers == 8 {
            let plain = ShortcutChord(input.key)
            if let definition = ShortcutDefinition.all.first(where: { !$0.isMenu && $0.original.modifiers == 0 && chord($0) == plain }) {
                return ShortcutChord(definition.original.key, 8).event(like: event)
            }
            if ShortcutDefinition.all.contains(where: { !$0.isMenu && $0.original == plain && chord($0) != plain }) { return nil }
        }
        return event
    }

    func textEvent(_ event: NSEvent) -> NSEvent? {
        let input = ShortcutChord(event)
        guard !overrides.isEmpty, !input.isNone else { return event }
        let definitions = ShortcutDefinition.all.filter { $0.group == "Text Editing" || $0.original == ShortcutChord("\u{1b}") }
        if let definition = definitions.first(where: { chord($0) == input }) {
            return definition.original == input ? event : definition.original.event(like: event)
        }
        if definitions.contains(where: { $0.original == input && chord($0) != input }) { return nil }
        return event
    }
}

extension View {
    func configuredNativeShortcut(_ key: KeyEquivalent, modifiers: EventModifiers = []) -> some View {
        // nil when the person cleared it: no key at all.
        keyboardShortcut(ShortcutSettings.shared.native(key, modifiers: modifiers).keyboardShortcut)
    }
    func configuredKeyboardShortcut(_ key: KeyEquivalent, modifiers: EventModifiers = .command) -> some View {
        keyboardShortcut(ShortcutSettings.shared.menu(key, modifiers: modifiers).keyboardShortcut)
    }
    /// For a menu item that ships without a key: the one the person gave it in Keyboard Shortcuts, if any.
    func assignableShortcut(_ title: String) -> some View {
        keyboardShortcut(ShortcutSettings.shared.assigned(title))
    }
}

/// Edit › Keyboard Shortcuts…: Settings, on the page with the list.
struct KeyboardShortcutsMenuItem: View {
    @Environment(\.openSettings) private var openSettings
    var body: some View {
        Button("Keyboard Shortcuts…") {
            UserDefaults.standard.set(CompositorSettingsView.shortcutsPage, forKey: CompositorSettingsView.pageKey)
            openSettings()
        }
            .assignableShortcut("Keyboard Shortcuts")
    }
}

struct KeyboardShortcutsSettings: View {
    let settings: ShortcutSettings
    @State private var draft: [String: ShortcutChord]
    @State private var search = ""
    @State private var recording: String?
    /// The menus shown with their commands; a search shows what it finds in all of them.
    @State private var opened: Set<ShortcutMenu>
    init(settings: ShortcutSettings, opened: Set<ShortcutMenu> = []) {
        self.settings = settings
        _draft = State(initialValue: settings.overrides)
        _opened = State(initialValue: opened)
    }
    private var problem: String? { ShortcutSettings.problem(in: draft, keeping: settings.overrides) }
    private func matches(in group: String, _ menu: ShortcutMenu? = nil) -> [ShortcutDefinition] {
        ShortcutDefinition.all.filter {
            guard $0.group == group, menu == nil || $0.menu == menu else { return false }
            // A filter hidden from the menus has no menu item for a key to choose. One given a key before is still listed,
            // as its key is taken.
            if let filter = $0.filter, FilterMenuSettings.shared.hidden.contains(filter), draft[$0.id]?.isNone != false { return false }
            return search.isEmpty || $0.title.localizedCaseInsensitiveContains(search) || $0.path.localizedCaseInsensitiveContains(search)
        }
    }
    /// A menu's heading, which opens and closes its commands.
    private func heading(_ menu: ShortcutMenu, isOpen: Bool) -> some View {
        Button {
            if isOpen { opened.remove(menu) } else { opened.insert(menu) }
        } label: {
            HStack(spacing: 7) {
                Image(systemName: "chevron.right").font(.system(size: 9, weight: .bold)).foregroundStyle(.secondary)
                    .rotationEffect(.degrees(isOpen ? 90 : 0)).frame(width: 10)
                Text(menu.title).font(SettingsText.title)
                Spacer(minLength: 0)
            }
            .frame(height: Self.rowHeight).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityValue(isOpen ? "Expanded" : "Collapsed")
    }
    /// A menu's name and a command under it, which a button for its key fills.
    private static let rowHeight: CGFloat = 26
    private func row(_ definition: ShortcutDefinition) -> some View {
        HStack {
            Text(definition.name).font(SettingsText.name)
            Spacer()
            ShortcutRecorder(chord: draft[definition.id] ?? definition.original,
                recording: recording == definition.id,
                start: { recording = definition.id },
                finish: { chord in
                    if let chord { draft[definition.id] = chord }
                    recording = nil
                })
                .frame(width: 150, height: Self.rowHeight)
                // Only on the shortcut being recorded, so the list isn't a column of them.
                .overlay(alignment: .trailing) {
                    if recording == definition.id, !(draft[definition.id] ?? definition.original).isNone {
                        Button {
                            draft[definition.id] = .unassigned
                            recording = nil
                        } label: { Image(systemName: "xmark.circle.fill") }
                            .buttonStyle(.borderless).foregroundStyle(.secondary)
                            .help("Remove this shortcut").padding(.trailing, 7)
                    }
                }
        }
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 6) {
                SettingsPageTitle(title: "Shortcuts")
                Text("Click a shortcut, then press its new key combination, or ⊗ to remove it. Changes apply when you save.")
                    .noteStyle()
            }
            .padding(.bottom, 6)
            TextField("Search shortcuts", text: $search).textFieldStyle(.compositor)
            PanelScrollView(margin: 12) {
                LazyVStack(alignment: .leading, spacing: 4) {
                    // Menu by menu, closed until asked for: there are over a hundred commands. A search shows only what it
                    // finds, and the menus and groups that is in.
                    ForEach(ShortcutMenu.allCases.filter { !matches(in: "Menus", $0).isEmpty }, id: \.self) { menu in
                        let isOpen = opened.contains(menu) || !search.isEmpty
                        heading(menu, isOpen: isOpen)
                        if isOpen { ForEach(matches(in: "Menus", menu)) { row($0).padding(.leading, 17) } }
                    }
                    ForEach(["Canvas & Layers", "Text Editing"].filter { !matches(in: $0).isEmpty }, id: \.self) { group in
                        Text(group.localized).font(SettingsText.title).frame(height: Self.rowHeight).padding(.top, 8)
                        ForEach(matches(in: group)) { row($0) }
                    }
                    // The fixed keys and gestures are the end of the full list, not a search result.
                    if search.isEmpty {
                        Divider().padding(.vertical, 8)
                        Text("Contextual keys & mouse gestures").font(SettingsText.title)
                        Text("Text fields keep standard macOS editing keys. Dialogs share the Apply/Cancel assignments above. Numeric fields use Up/Down, with Shift for larger steps. Standard macOS commands include ⌘Q to quit and ⌃⌘F for full screen.").noteStyle()
                        Text("Option temporarily selects the eyedropper in painting tools. Shift constrains shapes/movement or adds to a selection; Option subtracts from selections or draws from center. Command-drag moves selected pixels; Command-Option-drag copies them. Option-drag duplicates layers/folders/effects; Option-click at a layer boundary toggles clipping. Command-click a thumbnail loads its selection. Control bypasses snapping. Control-Option-drag or right-drag resizes a brush, with Shift its hardness. Modifier-and-mouse gestures are fixed.").noteStyle()
                    }
                }
            }
            // Only a conflict takes room here; an empty line left a wide gap above the buttons.
            if let problem {
                Text(problem)
                    .foregroundStyle(CompositorAppearance.warning).font(.callout).lineLimit(2)
                    .frame(height: 22, alignment: .topLeading)
            }
            Divider()
            HStack {
                Button("Restore Defaults") { recording = nil; draft = [:] }
                Spacer()
                Button("Revert Changes") { recording = nil; draft = settings.overrides }
                    .disabled(recording == nil && draft == settings.overrides)
                Button("Save") { settings.save(draft) }.keyboardShortcut(.defaultAction)
                    .buttonStyle(.studioPrimary)
                    .disabled(recording != nil || draft == settings.overrides || problem != nil)
            }
        }.padding(24)
    }
}

struct ShortcutRecorder: NSViewRepresentable {
    let chord: ShortcutChord
    let recording: Bool
    let start: () -> Void
    let finish: (ShortcutChord?) -> Void
    func makeNSView(context: Context) -> RecorderButton { RecorderButton() }
    func updateNSView(_ button: RecorderButton, context: Context) {
        button.start = start; button.finish = finish
        button.recording = recording && context.environment.isEnabled
        button.title = recording ? String(localized: "Press keys…") : chord.label
        button.setAccessibilityLabel(recording ? String(localized: "Press a shortcut") : chord.label)
        if button.recording, button.window?.firstResponder !== button { button.window?.makeFirstResponder(button) }
    }
    final class RecorderButton: NSButton {
        var start: (() -> Void)?
        var finish: ((ShortcutChord?) -> Void)?
        var recording = false
        override var acceptsFirstResponder: Bool { true }
        init() {
            super.init(frame: .zero)
            bezelStyle = .rounded; target = self; action = #selector(beginRecording)
        }
        required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
        @objc private func beginRecording() { window?.makeFirstResponder(self); recording = true; start?() }
        override func performKeyEquivalent(with event: NSEvent) -> Bool {
            guard recording, window?.firstResponder === self else { return super.performKeyEquivalent(with: event) }
            keyDown(with: event); return true
        }
        override func keyDown(with event: NSEvent) {
            guard recording else { super.keyDown(with: event); return }
            let chord = ShortcutChord(event)
            guard chord.key.count == 1 else { NSSound.beep(); return }
            recording = false
            finish?(chord)
            window?.makeFirstResponder(nil)
        }
    }
}
