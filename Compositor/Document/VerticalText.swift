import AppKit

/// Text whose columns run from right to left, read from top to bottom. The text system the canvas editor types with lays
/// it out for the layer's pixels too, so the caret and the selection fall on the letters: a line runs down the page, and
/// the lines follow one another to the left.
nonisolated enum VerticalText {
    /// Whether a letter lies on its side in a column, as Unicode has it (UAX #50): Latin, Greek, Cyrillic and other
    /// letters of the kind, digits and their punctuation. Left to the font, one that has upright Latin (Songti) stacks it.
    /// From U+2000 on the font decides, whose own vertical forms turn 「」（）—— and move ，。 to their corner.
    static func turns(_ letter: Character) -> Bool {
        guard let first = letter.unicodeScalars.first?.value, first < 0x2000 else { return false }
        switch first {
        case 0xA7, 0xA9, 0xAE, 0xB1, 0xBC...0xBE, 0xD7, 0xF7, 0x2EA...0x2EB, 0x1100...0x11FF, 0x1401...0x167F, 0x18B0...0x18FF: return false
        // A digit or sign drawn as an emoji stands up, as other emoji do.
        default: return !letter.unicodeScalars.contains { $0.value == 0xFE0F || $0.value == 0x20E3 }
        }
    }

    static func turnedRanges(in text: String) -> [NSRange] {
        var ranges: [NSRange] = [], location = 0
        for letter in text {
            let length = letter.utf16.count
            if turns(letter) {
                if let last = ranges.last, NSMaxRange(last) == location { ranges[ranges.count - 1].length += length }
                else { ranges.append(NSRange(location: location, length: length)) }
            }
            location += length
        }
        return ranges
    }

    /// Marks the letters that lie on their side, and only those: letters typed after one take its attributes. Not one edit of
    /// its own, so a text storage's delegate can use it while the storage is putting an edit through.
    static func turnLetters(in string: NSMutableAttributedString) {
        let whole = NSRange(location: 0, length: string.length), turned = turnedRanges(in: string.string)
        var marked: [NSRange] = []
        string.enumerateAttribute(.verticalGlyphForm, in: whole) { value, range, _ in if value != nil { marked.append(range) } }
        guard marked != turned else { return }
        string.removeAttribute(.verticalGlyphForm, range: whole)
        for range in turned { string.addAttribute(.verticalGlyphForm, value: 0, range: range) }
    }

    /// A line as long as `length` runs down the page.
    private final class Container: NSTextContainer {
        override var layoutOrientation: NSLayoutManager.TextLayoutOrientation { .vertical }
    }

    /// Puts the middle of the letters in the middle of their column. The text system places a column by its first letters'
    /// font, so with a second font in the text, or one standing in for letters the font lacks, columns stood unevenly and
    /// ran into each other.
    final class Columns: NSObject, NSLayoutManagerDelegate {
        func layoutManager(_ layoutManager: NSLayoutManager, shouldSetLineFragmentRect lineFragmentRect: UnsafeMutablePointer<NSRect>,
                           lineFragmentUsedRect: UnsafeMutablePointer<NSRect>, baselineOffset: UnsafeMutablePointer<CGFloat>,
                           in textContainer: NSTextContainer, forGlyphRange glyphRange: NSRange) -> Bool {
            guard textContainer.layoutOrientation == .vertical else { return false }
            baselineOffset.pointee = lineFragmentRect.pointee.height / 2
            return true
        }
    }
    @MainActor static let columns = Columns()

    @MainActor private static func layout(_ string: NSAttributedString, length: CGFloat, across: CGFloat) -> (storage: NSTextStorage, manager: NSLayoutManager, container: NSTextContainer) {
        let storage = NSTextStorage(attributedString: string)
        let manager = NSLayoutManager()
        manager.delegate = columns
        let container = Container(size: CGSize(width: max(1, length), height: max(1, across)))
        container.lineFragmentPadding = 0
        storage.addLayoutManager(manager)
        manager.addTextContainer(container)
        return (storage, manager, container)
    }

    /// How big point text is: its columns side by side, as tall as the longest, plus the padding.
    @MainActor static func pointSize(_ style: LayerTextStyle) -> CGSize {
        // How the columns line up doesn't change how long they are.
        var top = style
        top.alignment = .left
        let laid = layout(EditorSession.attributedText(top), length: 100_000, across: 100_000)
        laid.manager.ensureLayout(for: laid.container)
        var longest: CGFloat = 0, across: CGFloat = 0, glyph = 0
        while glyph < laid.manager.numberOfGlyphs {
            var line = NSRange()
            across = laid.manager.lineFragmentRect(forGlyphAt: glyph, effectiveRange: &line).maxY
            longest = max(longest, laid.manager.lineFragmentUsedRect(forGlyphAt: glyph, effectiveRange: nil).width)
            glyph = max(glyph + 1, NSMaxRange(line))
        }
        // After a line break at the end, the next column is there to type in.
        if laid.manager.extraLineFragmentTextContainer != nil { across = max(across, laid.manager.extraLineFragmentRect.maxY) }
        let padding = LayerTextStyle.padding
        return CGSize(width: max(16, ceil(max(across, style.lineHeight) + padding * 2)),
                      height: max(16, ceil(longest + padding * 2 + style.fontSize * 0.1)))
    }

    /// Draws the text into a picture of `size` whose rows run down, inside the padding, from its upper-right corner.
    @MainActor static func draw(_ style: LayerTextStyle, size: CGSize, in context: CGContext) {
        let padding = LayerTextStyle.padding
        let laid = layout(EditorSession.attributedText(style), length: size.height - 2 * padding, across: size.width - 2 * padding)
        context.translateBy(x: size.width - padding, y: padding)
        context.rotate(by: .pi / 2)
        laid.manager.drawGlyphs(forGlyphRange: laid.manager.glyphRange(for: laid.container), at: .zero)
    }
}

nonisolated extension LayerTextStyle {
    var isVertical: Bool {
        get { vertical == true }
        set { vertical = newValue ? true : nil }
    }

    /// The corner of its box that point text keeps as it is typed, on a layer placed by `transform`: the upper left, or for
    /// vertical text the upper right, as its columns are added to the left. (Unit point; a flipped layer has it across.)
    func fixedCorner(on transform: LayerTransform) -> CGPoint {
        isVertical ? CGPoint(x: transform.flipX ? 0 : 1, y: transform.flipY ? 1 : 0) : .zero
    }

    /// Where in its picture, `size` large, the text is set from, as Photoshop has it: the first baseline at the side the
    /// lines line up on, or the first column's middle at the end the columns do. (In layer pixels.)
    @MainActor func anchor(in size: CGSize) -> CGPoint {
        func along(_ length: CGFloat) -> CGFloat {
            switch alignment {
            case .left: Self.padding
            case .center: length / 2
            case .right: length - Self.padding
            }
        }
        if isVertical { return CGPoint(x: size.width - Self.padding - lineHeight / 2, y: along(size.height)) }
        let descent = abs((EditorSession.textAttributes(self)[.font] as? NSFont)?.descender ?? 0)
        return CGPoint(x: along(size.width), y: Self.padding + lineHeight - descent)
    }
}

extension TextDraft {
    /// Where new text goes at `size`: `origin` is the corner that stays as it grows.
    func box(_ size: CGSize) -> LayerTransform {
        LayerTransform(origin: style.isVertical ? CGPoint(x: origin.x - size.width, y: origin.y) : origin, size: size)
    }
    /// Puts the text's box at `transform`.
    mutating func place(_ transform: LayerTransform) {
        self.transform = transform
        origin = CGPoint(x: transform.origin.x + (style.isVertical ? transform.size.width : 0), y: transform.origin.y)
    }
}

extension EditorSession {
    /// Sets the text being edited, or the selected text layer, which opens for it as for any other setting, in columns or in
    /// lines. Point text turns about the point it is set from, which a click put on the pointer; a paragraph keeps its box.
    func setTextVertical(_ vertical: Bool) {
        guard currentTextStyle.isVertical != vertical else { return }
        if textDraft == nil, activeLayer?.liveText != nil { editActiveText() }
        guard var draft = textDraft else { changeTextStyle { $0.isVertical = vertical }; return }
        let old = draft.style
        var new = old
        new.isVertical = vertical
        if let boxSize = old.boxSize {
            let box = draft.transform ?? draft.box(boxSize)
            draft.style = new
            draft.place(box)
        } else {
            let was = Self.textBoxSize(old), now = Self.textBoxSize(new)
            var scale = CGSize(width: 1, height: 1)
            if let transform = draft.transform, let image = document?.layers.first(where: { $0.id == draft.layerID })?.asset?.image {
                scale = CGSize(width: transform.size.width / CGFloat(image.width), height: transform.size.height / CGFloat(image.height))
            }
            func unit(_ point: CGPoint, in size: CGSize, on transform: LayerTransform) -> CGPoint {
                let x = point.x / size.width, y = point.y / size.height
                return CGPoint(x: transform.flipX ? 1 - x : x, y: transform.flipY ? 1 - y : y)
            }
            let shown = draft.transform.map {
                $0.sized(CGSize(width: was.width * scale.width, height: was.height * scale.height), keeping: old.fixedCorner(on: $0))
            } ?? draft.box(was)
            var turned = shown
            turned.size = CGSize(width: now.width * scale.width, height: now.height * scale.height)
            turned.move(unit(new.anchor(in: now), in: now, on: turned), to: shown.point(unit(old.anchor(in: was), in: was, on: shown)))
            let corner = new.fixedCorner(on: turned)
            draft.style = new
            if var transform = draft.transform {
                // Still the size of the layer's pixels, which the text's own is worked out from, now from its other corner.
                transform.move(corner, to: turned.point(corner))
                draft.transform = transform
            } else {
                draft.origin = turned.point(corner)
            }
        }
        textDraft = draft
    }
}

nonisolated extension LayerTransform {
    /// Moved so its unit point `unit` falls on `point` of the document.
    mutating func move(_ unit: CGPoint, to point: CGPoint) {
        let current = self.point(unit)
        origin.x += point.x - current.x
        origin.y += point.y - current.y
    }
    /// At another size, its unit point `corner` staying where it is on the document.
    func sized(_ size: CGSize, keeping corner: CGPoint) -> LayerTransform {
        var result = self
        result.size = size
        result.move(corner, to: point(corner))
        return result
    }
}
