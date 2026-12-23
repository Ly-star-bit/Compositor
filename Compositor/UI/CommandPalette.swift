import AppKit

/// One thing the command palette can run: a menu command or a tool.
struct CommandPaletteEntry: Identifiable {
    /// Unique among the entries: the title, with its position added when an earlier entry has the same title (the
    /// View menu has two items called "Snap").
    let id: String
    /// Its full path, as the palette shows it and searches it: "Filter › Gaussian Blur…".
    let title: String
    /// Its current key, "⌥⌘P", or nil.
    let shortcut: String?
    /// False when its menu item is disabled right now: listed, greyed, and never run.
    let isEnabled: Bool
    /// A toggle that's on now (Snap To › Layers, Show Grid), checked as its menu item is, so it's clear choosing it
    /// turns it off.
    let isOn: Bool
    let perform: @MainActor () -> Void
    /// What else a title in Chinese answers to, its English name and its pinyin a syllable at a time, worked out once as
    /// the palette opens (see `CommandPaletteSearch.withOtherNames`).
    var english = ""
    var pinyin: [String] = []
    /// Where the item's own name starts in `pinyin`, after the menus on the way to it.
    var pinyinName = 0

    init(id: String, title: String? = nil, shortcut: String?, isEnabled: Bool, isOn: Bool = false,
         perform: @escaping @MainActor () -> Void) {
        self.id = id
        self.title = title ?? id
        self.shortcut = shortcut
        self.isEnabled = isEnabled
        self.isOn = isOn
        self.perform = perform
    }
}

/// Fuzzy matching as launchers do it: the query's letters must appear in order; each one scores, more at the start
/// of a word and more again right after the previous match, so "gb" finds Gaussian Blur before Debug.
enum CommandPaletteSearch {
    static func score(_ query: String, in text: String) -> Int? {
        let wanted = Array(query.lowercased().filter { !$0.isWhitespace })
        guard !wanted.isEmpty else { return 0 }
        let letters = Array(text.lowercased())
        var total = 0, from = 0, previous = -2
        for character in wanted {
            guard let found = letters[from...].firstIndex(of: character) else { return nil }
            let wordStart = found == 0 || !(letters[found - 1].isLetter || letters[found - 1].isNumber)
            total += 1 + (wordStart ? 8 : 0) + (found == previous + 1 ? 5 : 0)
            previous = found
            from = found + 1
        }
        // How the typed text was found, best first: whole at the start of a word ("lasso" in Lasso); each typed word
        // starting a word, in order ("new layer" in New Blank Layer); whole inside a word; spaces aside; and last the
        // letters scattered, as an abbreviation ("gb" in Gaussian Blur). "lasso" is the Lasso, not "Layer › … Hue/
        // Saturation" with an l, a, s, s and o spread through it.
        let title = String(letters), phrase = query.lowercased().trimmingCharacters(in: .whitespaces)
        let words = phrase.split(separator: " ").map(String.init)
        let tier: Int
        if wordsStartWords([phrase], in: title) {
            tier = 5
        } else if words.count > 1, wordsStartWords(words, in: title) {
            tier = 4
        } else if title.contains(phrase) {
            tier = 3
        } else if title.replacingOccurrences(of: " ", with: "").contains(String(wanted)) {
            tier = 2
        } else {
            tier = 1
        }
        // Found the same way, a clearly shorter title is the likelier one; titles within a few letters of each other
        // keep their order, so a tool's modes (Rectangular, then Elliptical Marquee) come as its tabs show them.
        // Scattered letters are ranked by how well they fall instead.
        return tier * 1_000_000 + (tier == 1 ? total * 100 : 0) - letters.count / 4
    }

    /// Each word starts a word of `title`, in order.
    private static func wordsStartWords(_ words: [String], in title: String) -> Bool {
        var from = title.startIndex
        for word in words {
            var found: String.Index?
            var search = from
            while let range = title.range(of: word, range: search..<title.endIndex) {
                if range.lowerBound == title.startIndex || !title[title.index(before: range.lowerBound)].isLetter {
                    found = range.upperBound; break
                }
                search = title.index(after: range.lowerBound)
            }
            guard let next = found else { return false }
            from = next
        }
        return true
    }

    /// The entries that match, best first, with enabled ones ahead of disabled, and among them those found by the title
    /// shown ahead of those found by another name; with no query, all of them in menu order, enabled first.
    static func rank(_ entries: [CommandPaletteEntry], query: String) -> [CommandPaletteEntry] {
        let scored = entries.enumerated().compactMap { index, entry -> (entry: CommandPaletteEntry, shown: Bool, score: Int, index: Int)? in
            if let score = score(query, in: entry.title) { return (entry, true, score, index) }
            let english = entry.english.isEmpty ? nil : score(query, in: entry.english)
            let other = [english, pinyinScore(query, of: entry)].compactMap { $0 }.max()
            return other.map { (entry, false, $0, index) }
        }
        return scored.sorted { a, b in
            if a.entry.isEnabled != b.entry.isEnabled { return a.entry.isEnabled }
            if a.shown != b.shown { return a.shown }
            if query.isEmpty || a.score == b.score { return a.index < b.index }
            return a.score > b.score
        }.map(\.entry)
    }

    // MARK: Other names

    /// A Chinese title typed in pinyin, in full or by first letters: "quxian" or "qx" for 曲线. What's typed has to run
    /// on from the start of a syllable: picked out of a long run of them, almost anything would match. A match in the
    /// item's own name counts as a word of a title does, one only in the menus on the way to it for less.
    private static func pinyinScore(_ query: String, of entry: CommandPaletteEntry) -> Int? {
        let wanted = query.lowercased().filter { !$0.isWhitespace }, syllables = entry.pinyin
        guard !wanted.isEmpty, !syllables.isEmpty else { return nil }
        let full = syllables.indices.last { syllables[$0...].joined().hasPrefix(wanted) }
        let initials = String(syllables.compactMap(\.first))
        let letters = initials.range(of: wanted, options: .backwards)
            .map { initials.distance(from: initials.startIndex, to: $0.lowerBound) }
        guard let start = [full, letters].compactMap({ $0 }).max() else { return nil }
        return (start >= entry.pinyinName ? 5 : 3) * 1_000_000 - entry.title.count / 4
    }

    /// `entry` answering to its English name and its pinyin too, when its title is in Chinese.
    static func withOtherNames(_ entry: CommandPaletteEntry, english table: [String: [String]]) -> CommandPaletteEntry {
        var entry = entry
        guard isChinese(entry.title) else { return entry }
        let parts = entry.title.components(separatedBy: " › ")
        // Tools and the panels' buttons are identified by their English names already; menu items by their titles.
        entry.english = isChinese(entry.id) ? parts.map { english($0, table) }.joined(separator: " › ") : entry.id
        let sounds = parts.map { syllables($0) }
        entry.pinyin = sounds.flatMap { $0 }
        entry.pinyinName = sounds.dropLast().reduce(0) { $0 + $1.count }
        return entry
    }

    private static func isChinese(_ text: String) -> Bool { text.unicodeScalars.contains { $0.properties.isIdeographic } }

    private static func english(_ name: String, _ table: [String: [String]]) -> String {
        if let found = table[name] { return found.joined(separator: " ") }
        if name.hasSuffix("…"), let found = table[String(name.dropLast())] { return found.map { $0 + "…" }.joined(separator: " ") }
        return name
    }

    /// The app's Chinese strings turned round, each Chinese one to the English it stands for.
    static let englishNames: [String: [String]] = {
        guard let url = Bundle.main.url(forResource: "Localizable", withExtension: "strings", subdirectory: nil,
                                        localization: "zh-Hans"),
              let strings = NSDictionary(contentsOf: url) as? [String: String] else { return [:] }
        return Dictionary(grouping: strings.keys.sorted()) { strings[$0] ?? "" }
    }()

    /// The pinyin of names read before: the same menus head command after command, and the palette is opened again.
    private static var read: [String: [String]] = [:]

    /// The pinyin of `text`, a syllable at a time, with words in other letters whole. Read word by word, which tells
    /// 调整 (tiaozheng) from 调色 (tiaose) where a character at a time can't.
    static func syllables(_ text: String) -> [String] {
        if let known = read[text] { return known }
        let string = text as NSString
        let tokenizer = CFStringTokenizerCreate(nil, string, CFRange(location: 0, length: string.length), kCFStringTokenizerUnitWord,
                                                Locale(identifier: "zh_Hans") as CFLocale)
        var result: [String] = []
        while !CFStringTokenizerAdvanceToNextToken(tokenizer).isEmpty {
            let range = CFStringTokenizerGetCurrentTokenRange(tokenizer)
            let word = string.substring(with: NSRange(location: range.location, length: range.length))
            guard isChinese(word),
                  let latin = CFStringTokenizerCopyCurrentTokenAttribute(tokenizer, kCFStringTokenizerAttributeLatinTranscription) as? String
            else { result.append(word.lowercased()); continue }
            // Typed without tone marks, and ü as v, which the transcription writes already.
            var rest = Substring(latin.folding(options: .diacriticInsensitive, locale: nil).lowercased().filter(\.isLetter))
            while !rest.isEmpty, let found = rest.range(of: syllable, options: [.regularExpression, .anchored]) {
                result.append(String(rest[found]))
                rest = rest[found.upperBound...]
            }
            if !rest.isEmpty { result.append(String(rest)) }
        }
        // Names made at run time, such as what Undo would take back, come and go.
        if read.count > 2000 { read.removeAll() }
        read[text] = result
        return result
    }

    /// One syllable: its consonant, if it has one, and its vowels. A final n, g or r belongs to the next syllable when a
    /// vowel follows it ("fangan" is fan gan).
    private static let syllable = "(zh|ch|sh|[bpmfdtnlgkhjqxrzcsyw])?"
        + "((iang|iong|uang|ueng|ang|eng|ing|ong|ian|uan|van|an|en|er|in|un|vn)(?![aeiouv])|iao|uai|ai|ei|ao|ou|ia|ie|iu|ua|uo|ui|ue|ve|[aoeiuv])"
}

/// The menu bar as palette entries: every item that does something, with its path ("Layer › Rename Layer…"), its
/// key and whether it's enabled now. Read afresh each time the palette opens, so titles that change with state
/// ("Undo Brush Stroke") are current.
enum CommandPaletteMenu {
    /// `skipping` holds titles left out: top-level menus (Window, Help) and single items (the palette's own).
    /// The app menu, the first in the bar, is always left out.
    static func entries(in menu: NSMenu, skipping: Set<String>, for session: EditorSession,
                        filters: FilterMenuSettings) -> [CommandPaletteEntry] {
        var seen: [String: Int] = [:]
        var result = collect(menu, root: menu, path: [], skipping: skipping, seen: &seen)
        // Hidden filters have no menu item to dispatch to. Keep both ways of running them in search.
        let hidden = filters.hidden
        guard !hidden.isEmpty else { return result }
        func skips(_ title: String) -> Bool { skipping.contains(title) || skipping.contains(title.localized) }
        // Named as the menus would name them: `seen` holds what the menu bar shows, in the language it's in.
        if !skips("Filter") {
            for kind in FilterMenuSettings.layerFilters + FilterMenuSettings.otherFilters where hidden.contains(kind) {
                let title = "\("Filter".localized) › \(kind.title)…"
                guard seen[title] == nil, !skips(kind.rawValue + "…"), !skipping.contains(kind.title + "…") else { continue }
                result.append(CommandPaletteEntry(id: title, title: title, shortcut: nil, isEnabled: session.canBeginFilter(kind)) {
                    [weak session] in session?.beginFilter(kind)
                })
            }
        }
        if !skips("Layer"), !skips("New Adjustment Layer") {
            for kind in AdjustmentKind.filters {
                guard let filter = kind.filterKind, hidden.contains(filter) else { continue }
                let title = "\("Layer".localized) › \("New Adjustment Layer".localized) › \(kind.title)…"
                guard seen[title] == nil, !skips(kind.rawValue + "…"), !skipping.contains(kind.title + "…") else { continue }
                result.append(CommandPaletteEntry(id: title, title: title, shortcut: nil, isEnabled: session.canEditLayers) {
                    [weak session] in session?.addAdjustment(kind)
                })
            }
        }
        return result
    }

    private static func collect(_ menu: NSMenu, root: NSMenu, path: [String], skipping: Set<String>,
                                seen: inout [String: Int]) -> [CommandPaletteEntry] {
        // SwiftUI brings a menu's titles, checkmarks and enabled states up to date only when it's about to open, through
        // its delegate; ask for that, then let AppKit validate, so what's read is what the menu would show now.
        menu.delegate?.menuNeedsUpdate?(menu)
        menu.update()
        var result: [CommandPaletteEntry] = []
        var sameTitle: [String: Int] = [:]
        for (index, item) in menu.items.enumerated() {
            guard !item.isSeparatorItem, !item.isHidden, !skipping.contains(item.title), !item.title.isEmpty else { continue }
            if let submenu = item.submenu {
                if path.isEmpty, index == 0 { continue } // The app menu: About, Hide, Quit.
                result += collect(submenu, root: root, path: path + [item.title], skipping: skipping, seen: &seen)
                continue
            }
            // SwiftUI takes the action off a disabled item, so an item without one is listed greyed rather than dropped.
            let titles = path + [item.title]
            let title = titles.joined(separator: " › ")
            let occurrence = sameTitle[item.title, default: 0]
            sameTitle[item.title] = occurrence + 1
            let count = seen[title, default: 0]
            seen[title] = count + 1
            result.append(CommandPaletteEntry(
                id: count == 0 ? title : "\(title) (\(count + 1))", title: title,
                shortcut: shortcut(of: item), isEnabled: item.isEnabled, isOn: item.state == .on,
                // Found again by its path when run, so a menu SwiftUI has rebuilt since the palette opened still works.
                perform: { [weak root] in
                    guard let root, let (menu, position) = locate(titles, occurrence: occurrence, in: root) else { NSSound.beep(); return }
                    menu.performActionForItem(at: position)
                }))
        }
        return result
    }

    /// The menu holding the item at `titles` (menu titles, then the item's), and its position there; `occurrence`
    /// picks among items with the same title.
    private static func locate(_ titles: [String], occurrence: Int, in root: NSMenu) -> (NSMenu, Int)? {
        var menu = root
        for title in titles.dropLast() {
            guard let submenu = menu.items.first(where: { $0.title == title && $0.submenu != nil })?.submenu else { return nil }
            menu = submenu
        }
        let matches = menu.items.indices.filter { menu.items[$0].title == titles.last && menu.items[$0].submenu == nil }
        return matches.indices.contains(occurrence) ? (menu, matches[occurrence]) : nil
    }

    /// The key as the menu shows it, "⌥⌘P". An uppercase key equivalent implies Shift, as it does in AppKit.
    static func shortcut(of item: NSMenuItem) -> String? {
        guard let character = item.keyEquivalent.first else { return nil }
        let flags = item.keyEquivalentModifierMask
        let shifted = flags.contains(.shift) || (character.isLetter && character.isUppercase)
        let bits = (flags.contains(.command) ? 1 : 0) | (flags.contains(.option) ? 2 : 0)
            | (flags.contains(.control) ? 4 : 0) | (shifted ? 8 : 0)
        // AppKit's Delete key equivalent is U+0008; Keyboard Shortcuts records and labels Delete as U+007F.
        let key = character == "\u{8}" ? "\u{7f}" : String(character).lowercased()
        return ShortcutChord(key, bits).label
    }
}

extension CommandPaletteEntry {
    /// The tools, run by choosing them. With no document open there is nothing to use them on, so they're disabled.
    /// Commands that live on buttons rather than in the menu bar, so the palette finds them too: adding a layer mask,
    /// as the Layers panel's mask button does (Option for the black one).
    static func layerCommands(for session: EditorSession) -> [CommandPaletteEntry] {
        let canAdd = session.canEditMask && session.activeLayer?.mask == nil
        let selected = session.selection != nil
        return [
            CommandPaletteEntry(id: selected ? "Layer › Add Layer Mask from Selection" : "Layer › Add Layer Mask",
                                title: selected ? String(localized: "Layer › Add Layer Mask from Selection") : String(localized: "Layer › Add Layer Mask"),
                                shortcut: nil, isEnabled: canAdd,
                                perform: { [weak session] in session?.addMask(revealing: true) }),
            CommandPaletteEntry(id: selected ? "Layer › Add Layer Mask Hiding Selection" : "Layer › Add Layer Mask (Hide All)",
                                title: selected ? String(localized: "Layer › Add Layer Mask Hiding Selection")
                                    : String(localized: "Layer › Add Layer Mask (Hide All)"),
                                shortcut: nil, isEnabled: canAdd,
                                perform: { [weak session] in session?.addMask(revealing: false) }),
        ]
    }

    /// The History panel's button.
    static func historyCommands(for session: EditorSession) -> [CommandPaletteEntry] {
        [CommandPaletteEntry(id: "History › New Snapshot", title: String(localized: "History › New Snapshot"), shortcut: nil,
                             isEnabled: session.hasDocument, perform: { [weak session] in session?.makeSnapshot() })]
    }

    /// Every tool, and each of a tool's modes on its own, by the name someone would search for: Liquify is a mode of
    /// the Smear tool, Polygonal Lasso a mode of the Lasso, and neither is in a menu. The tool's key shows where a
    /// command's shortcut would.
    static func tools(for session: EditorSession) -> [CommandPaletteEntry] {
        typealias Setup = (EditorSession) -> Void
        let tools: [(LocalizedStringResource, String, NavigationTool, Setup?)] = [
            ("Move / Transform", "V", .move, nil),
            ("Rectangular Marquee", "M", .marquee, { $0.marqueeKind = .rectangle }),
            ("Elliptical Marquee", "M", .marquee, { $0.marqueeKind = .ellipse }),
            ("Lasso", "L", .lasso, { $0.lassoKind = .freehand }),
            ("Polygonal Lasso", "L", .lasso, { $0.lassoKind = .polygonal }),
            ("Magic Wand", "W", .wand, { $0.wandMode = .wand }),
            ("Object Selection", "W", .wand, { $0.wandMode = .object }),
            ("Crop", "C", .crop, nil),
            ("Brush", "B", .brush, { $0.brushMode = .paint }),
            ("Eraser", "E", .brush, { $0.brushMode = .erase }),
            ("Spot Healing Brush", "J", .spotHealing, nil),
            ("Clone Stamp", "S", .cloneStamp, nil),
            ("Liquify", "R", .blur, { $0.blurMode = .liquify; $0.brushSettings.liquify = .push }),
            ("Liquify Bloat", "R", .blur, { $0.blurMode = .liquify; $0.brushSettings.liquify = .bloat }),
            ("Liquify Pucker", "R", .blur, { $0.blurMode = .liquify; $0.brushSettings.liquify = .pucker }),
            ("Liquify Push Left", "R", .blur, { $0.blurMode = .liquify; $0.brushSettings.liquify = .pushLeft }),
            ("Liquify Reconstruct", "R", .blur, { $0.blurMode = .liquify; $0.brushSettings.liquify = .reconstruct }),
            ("Liquify Smooth", "R", .blur, { $0.blurMode = .liquify; $0.brushSettings.liquify = .smooth }),
            ("Liquify Freeze Mask", "R", .blur, { $0.blurMode = .liquify; $0.brushSettings.liquify = .freezeMask }),
            ("Liquify Thaw Mask", "R", .blur, { $0.blurMode = .liquify; $0.brushSettings.liquify = .thawMask }),
            ("Liquify Twirl Clockwise", "R", .blur, { $0.blurMode = .liquify; $0.brushSettings.liquify = .twirlClockwise }),
            ("Liquify Twirl Counterclockwise", "R", .blur, { $0.blurMode = .liquify; $0.brushSettings.liquify = .twirlCounterclockwise }),
            ("Blur", "R", .blur, { $0.blurMode = .blur }),
            ("Smudge", "R", .blur, { $0.blurMode = .smudge }),
            ("Gradient", "G", .gradient, nil),
            ("Rectangle", "U", .shape, { $0.shapeKind = .rectangle }),
            ("Ellipse", "U", .shape, { $0.shapeKind = .ellipse }),
            ("Line", "U", .shape, { $0.shapeKind = .line }),
            ("Type", "T", .type, nil),
            ("Eyedropper", "I", .eyedropper, nil),
            ("Hand", "H", .hand, nil),
            ("Zoom", "Z", .zoom, nil),
        ]
        return tools.map { name, key, tool, setup in
            CommandPaletteEntry(id: "Tool › \(name.key)", title: String(localized: "Tool › \(String(localized: name))"),
                                shortcut: key, isEnabled: session.document != nil,
                                perform: { [weak session] in
                                    guard let session else { return }
                                    session.selectTool(tool)
                                    // Only once the tool is in hand, as its own Tab or key would switch it.
                                    if session.tool == tool { setup?(session) }
                                })
        }
    }
}

/// What the palette shows: the query, the ranked results and which one is chosen.
@MainActor @Observable
final class CommandPaletteModel {
    let entries: [CommandPaletteEntry]
    // Only a real change goes back to the top: pressing Return writes the same text back, which used to move the
    // choice to the first row just before it ran.
    var query = "" { didSet { if query != oldValue { selection = 0 } } }
    var selection = 0

    init(entries: [CommandPaletteEntry]) {
        self.entries = entries.map { CommandPaletteSearch.withOtherNames($0, english: CommandPaletteSearch.englishNames) }
    }

    var results: [CommandPaletteEntry] { CommandPaletteSearch.rank(entries, query: query) }
    var selected: CommandPaletteEntry? {
        let results = results
        return results.indices.contains(selection) ? results[selection] : nil
    }

    /// ↑ and ↓, wrapping at either end.
    func move(by step: Int) {
        let count = results.count
        guard count > 0 else { selection = 0; return }
        selection = ((selection + step) % count + count) % count
    }
}
