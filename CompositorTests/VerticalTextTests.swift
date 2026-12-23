import AppKit
import CoreText
import Testing
@testable import Compositor

/// Text in columns from right to left: how it's laid out and drawn, the editor on the canvas, the switch between the two
/// directions, what is saved, and Photoshop's.
@MainActor
struct VerticalTextTests {
    private func style(_ content: String, font: String = "PingFangSC-Regular", size: CGFloat = 40) -> LayerTextStyle {
        var style = LayerTextStyle()
        style.content = content
        style.fontName = font
        style.fontSize = size
        style.isVertical = true
        return style
    }

    /// A picture's alpha, upper-left first, and red where it isn't clear.
    private struct Pixels {
        let width: Int, height: Int, alpha: [UInt8], red: [Bool]
        @MainActor init(_ image: CGImage) throws {
            width = image.width; height = image.height
            let context = try BrushRaster.context(width: width, height: height, mask: false)
            BrushRaster.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height), mask: false, context: context)
            let bytes = try #require(context.data).assumingMemoryBound(to: UInt8.self)
            var alpha: [UInt8] = [], red: [Bool] = []
            for y in 0..<height { for x in 0..<width {
                let pixel = bytes + y * context.bytesPerRow + x * 4
                alpha.append(pixel[3]); red.append(pixel[3] > 60 && pixel[0] > pixel[3] / 2)
            } }
            self.alpha = alpha; self.red = red
        }
        /// The rectangle of the ink inside `area`, or of the red ink.
        func ink(in area: CGRect? = nil, onlyRed: Bool = false) -> CGRect {
            let area = area ?? CGRect(x: 0, y: 0, width: width, height: height)
            var rect = CGRect.null
            for y in max(0, Int(area.minY))..<min(height, Int(area.maxY)) {
                for x in max(0, Int(area.minX))..<min(width, Int(area.maxX)) where onlyRed ? red[y * width + x] : alpha[y * width + x] > 60 {
                    rect = rect.union(CGRect(x: x, y: y, width: 1, height: 1))
                }
            }
            return rect
        }
    }

    /// The part of the picture the column `index`, from the right, is in.
    private func column(_ index: Int, _ style: LayerTextStyle, in size: CGSize) -> CGRect {
        CGRect(x: size.width - LayerTextStyle.padding - CGFloat(index + 1) * style.lineHeight, y: 0, width: style.lineHeight, height: size.height)
    }

    private func makeSession(_ change: (inout LayerTextStyle) -> Void = { _ in }) -> EditorSession {
        let session = EditorSession()
        session.createDocument(width: 800, height: 600, emptyLayer: true)
        session.selectTool(.type)
        session.textDefaults.isVertical = true
        session.textDefaults.fontName = "PingFangSC-Regular"
        session.textDefaults.fontSize = 40
        change(&session.textDefaults)
        return session
    }

    private func layer(_ session: EditorSession, _ style: LayerTextStyle, at point: CGPoint = CGPoint(x: 400, y: 100)) throws -> UUID {
        session.beginText(at: point, newLayer: true)
        session.textDraft?.style = style
        #expect(session.finishText())
        return try #require(session.activeLayerID)
    }

    private func change(_ id: UUID, in session: EditorSession, _ change: (inout LayerTransform) -> Void) throws {
        let index = try #require(session.document?.layers.firstIndex { $0.id == id })
        change(&session.document!.layers[index].transform)
    }

    // MARK: Drawing

    @Test func columnsRunFromRightToLeftAndLettersDown() throws {
        let style = style("春眠不觉\n晓\n处处")
        let image = try EditorSession.textImage(style), size = CGSize(width: image.width, height: image.height), pixels = try Pixels(image)
        #expect(size.width == ceil(3 * style.lineHeight + 24) && size.height == 4 * 40 + 24 + 4)
        let heights = (0..<3).map { pixels.ink(in: column($0, style, in: size)).height }
        #expect(abs(heights[0] - 160) < 8 && abs(heights[1] - 40) < 8 && abs(heights[2] - 80) < 8, "\(heights)")
        for index in 0..<3 {
            let slot = column(index, style, in: size), ink = pixels.ink(in: slot)
            #expect(ink.minY >= 12 && ink.minY < 18, "every column starts at the top")
            #expect(abs(ink.midX - slot.midX) < 2.5, "column \(index) stands \(ink.midX - slot.midX) off the middle of its place")
        }
    }

    /// Helvetica has no Chinese, so another font stands in for it: the text system alone put such columns at uneven
    /// distances, some on top of each other.
    @Test(arguments: ["Helvetica", "STSongti-SC-Regular", "PingFangSC-Regular"])
    func columnsStandEvenlyWhateverTheirFirstLetter(font: String) throws {
        let style = style("春眠Text\nText春眠\n12春眠\n眠、眠", font: font)
        let image = try EditorSession.textImage(style), size = CGSize(width: image.width, height: image.height), pixels = try Pixels(image)
        for index in 0..<4 {
            let slot = column(index, style, in: size), ink = pixels.ink(in: slot)
            #expect(abs(ink.midX - slot.midX) < 4 && ink.width < slot.width - 2, "column \(index): \(ink) in \(slot)")
        }
    }

    @Test func latinAndDigitsLieOnTheirSides() throws {
        // Songti has upright Latin of its own, a whole letter's square each.
        for font in ["STSongti-SC-Regular", "PingFangSC-Regular", "Helvetica"] {
            let digits = try Pixels(EditorSession.textImage(style("1234", font: font))).ink()
            #expect(digits.height < 100 && digits.height > 60, "\(font): four digits are \(digits.height) long in a 40-pixel font")
            let wide = try Pixels(EditorSession.textImage(style("l", font: font))).ink()
            #expect(wide.width > wide.height * 2, "\(font): a lying l is \(wide.size)")
        }
        for (letter, turns) in [("a", true), ("7", true), ("é", true), ("Ω", true), ("й", true), (" ", true), ("(", true), ("中", false),
                                ("か", false), ("한", false), ("ᄒ", false), ("。", false), ("（", false), ("—", false), ("©", false), ("1️⃣", false), ("👍🏽", false)] as [(Character, Bool)] {
            #expect(VerticalText.turns(letter) == turns, "\(letter)")
        }
        #expect(VerticalText.turnedRanges(in: "春ab👨‍👩‍👧1é。c") == [NSRange(location: 1, length: 2), NSRange(location: 11, length: 2), NSRange(location: 14, length: 1)])
    }

    /// Chinese and its punctuation come out as Core Text's own vertical frame draws them, letter for letter.
    @Test(arguments: ["PingFangSC-Regular", "STSongti-SC-Regular"])
    func punctuationHasItsVerticalForms(font: String) throws {
        for content in ["春眠，（处处）。", "「闻」——啼……！？", "《光》、：；"] {
            let style = style(content, font: font)
            let ours = try Pixels(EditorSession.textImage(style)), ink = ours.ink()
            let size = CGSize(width: 200, height: CGFloat(ours.height))
            let context = try BrushRaster.context(width: 200, height: ours.height, mask: false)
            let string = NSAttributedString(string: content, attributes: [
                NSAttributedString.Key(kCTFontAttributeName as String): CTFontCreateWithName(font as CFString, 40, nil),
                NSAttributedString.Key(kCTVerticalFormsAttributeName as String): true])
            let frame = CTFramesetterCreateFrame(CTFramesetterCreateWithAttributedString(string), CFRange(),
                                                 CGPath(rect: CGRect(x: 0, y: 12, width: 180, height: size.height - 24), transform: nil),
                                                 [kCTFrameProgressionAttributeName: CTFrameProgression.rightToLeft.rawValue] as CFDictionary)
            context.translateBy(x: 0, y: size.height)
            context.scaleBy(x: 1, y: -1)
            context.textMatrix = .identity
            CTFrameDraw(frame, context)
            let theirs = try Pixels(try #require(context.makeImage())), other = theirs.ink()
            try #require(abs(ink.width - other.width) <= 1 && abs(ink.height - other.height) <= 1, "\(font) \(content): \(ink) and \(other)")
            var off = 0, all = 0
            for y in 0..<Int(ink.height) { for x in 0..<Int(ink.width) {
                func value(_ pixels: Pixels, _ rect: CGRect) -> Int {
                    let row = Int(rect.minY) + y, column = Int(rect.minX) + x
                    return row < pixels.height && column < pixels.width ? Int(pixels.alpha[row * pixels.width + column]) : 0
                }
                let a = value(ours, ink), b = value(theirs, other)
                off += abs(a - b); all += max(a, b)
            } }
            #expect(Double(off) < Double(all) * 0.25, "\(font) \(content): \(Double(off) / Double(all)) of the ink differs")
        }
    }

    @Test func alignmentTrackingLeadingAndTheBox() throws {
        var boxed = style("春眠\n不觉晓处")
        boxed.boxSize = CGSize(width: 300, height: 260)
        var tops: [CGFloat] = [], ends: [CGFloat] = []
        for alignment in TextAlignment.allCases {
            boxed.alignment = alignment
            let ink = try Pixels(EditorSession.textImage(boxed)).ink(in: column(0, boxed, in: boxed.boxSize!))
            tops.append(ink.minY); ends.append(ink.maxY)
        }
        #expect(tops[0] < 18 && abs((tops[1] + ends[1]) / 2 - 130) < 4 && ends[2] > 242, "top, middle and bottom: \(tops) to \(ends)")

        // The box's height is where a column ends and the next begins; what doesn't fit its width isn't drawn.
        var wrapping = style(String(repeating: "春", count: 40))
        wrapping.boxSize = CGSize(width: 3 * wrapping.lineHeight + 24, height: 5 * 40 + 24)
        let pixels = try Pixels(EditorSession.textImage(wrapping))
        #expect(pixels.ink().width > 2.5 * wrapping.lineHeight && pixels.ink().height <= 200)
        for index in 0..<3 { #expect(pixels.ink(in: column(index, wrapping, in: wrapping.boxSize!)).height > 190) }

        var spaced = style("春眠不")
        let plain = try Pixels(EditorSession.textImage(spaced)).ink().height
        spaced.tracking = 10
        #expect(try abs(Pixels(EditorSession.textImage(spaced)).ink().height - plain - 20) <= 1)
        var wide = style("春\n眠")
        wide.leading = 90
        let apart = try Pixels(EditorSession.textImage(wide)), size = EditorSession.textBoxSize(wide)
        #expect(abs(apart.ink(in: column(0, wide, in: size)).midX - apart.ink(in: column(1, wide, in: size)).midX - 90) < 4)
    }

    @Test func emptyColumnsAndEndsMeasure() {
        #expect(EditorSession.textBoxSize(style("")) == CGSize(width: 72, height: 28))
        // Lined up at the middle or the bottom, an empty column isn't taken for one as long as the page.
        for alignment in TextAlignment.allCases {
            var style = style("春\n\n眠\n")
            style.alignment = alignment
            #expect(EditorSession.textBoxSize(style) == CGSize(width: 4 * 48 + 24, height: 40 + 24 + 4))
        }
    }

    @Test func fontsAndColorsOfSingleLettersAreKept() throws {
        var style = style("春眠不觉")
        style.setFont("STSongti-SC-Bold", in: NSRange(location: 1, length: 1))
        style.setColor(PaletteColor(red: 1, green: 0, blue: 0), in: NSRange(location: 2, length: 1))
        #expect(style.isValid)
        let red = try Pixels(EditorSession.textImage(style)).ink(onlyRed: true)
        #expect(red.minY >= 12 + 78 && red.maxY <= 12 + 122, "the third letter down is red: \(red)")
    }

    // MARK: On the canvas

    @Test func aClickPutsTheFirstColumnUnderThePointerAndItGrowsToTheLeft() throws {
        let session = makeSession()
        session.beginText(at: CGPoint(x: 400, y: 100))
        let view = CanvasView(session: session)
        view.frame = CGRect(x: 0, y: 0, width: 800, height: 600)
        view.synchronizeDisplay()
        let editor = try #require(view.inlineTextEditor)
        #expect(editor.textView.layoutOrientation == .vertical)
        for content in ["", "春", "春眠\n", "春眠\n不觉晓\n处处闻"] {
            session.textDraft?.style.content = content
            view.synchronizeDisplay()
            let shown = try #require(editor.shownTransform)
            #expect(abs(shown.origin.x + shown.size.width - 12 - 24 - 400) < 0.01 && shown.origin.y == 88, "\(content.debugDescription): \(shown)")
        }
        let shown = try #require(editor.shownTransform)
        #expect(session.finishText())
        let layer = try #require(session.activeLayer)
        #expect(layer.transform.origin == shown.origin && layer.transform.size == shown.size && layer.liveText?.style.isVertical == true)
        let ink = try Pixels(try #require(layer.asset?.image)).ink(in: column(0, layer.liveText!.style, in: layer.size))
        #expect(abs(ink.midX + layer.origin.x - 400) < 2.5, "the first column's middle is on the pointer")

        session.beginText(in: CGRect(x: 50, y: 60, width: 200, height: 150))
        session.textDraft?.style.content = "春"
        view.synchronizeDisplay()
        #expect(view.inlineTextEditor?.shownTransform?.origin == CGPoint(x: 50, y: 60))
        #expect(session.finishText())
        #expect(session.activeLayer?.origin == CGPoint(x: 50, y: 60) && session.activeLayer?.size == CGSize(width: 200, height: 150))
    }

    /// The editor's letters, which are clear, lie where the canvas draws them: the caret and the selection are on them.
    @Test(arguments: ["STSongti-SC-Regular", "Helvetica"], [TextAlignment.left, .right])
    func theCaretIsOnTheLetters(font: String, alignment: TextAlignment) throws {
        let session = makeSession { $0.fontName = font; $0.alignment = alignment; $0.tracking = 2 }
        let content = "春眠ab\n1不觉。晓"
        session.beginText(at: CGPoint(x: 400, y: 100))
        session.textDraft?.style.content = content
        let view = CanvasView(session: session)
        view.frame = CGRect(x: 0, y: 0, width: 800, height: 600)
        view.synchronizeDisplay()
        let editor = try #require(view.inlineTextEditor), text = editor.textView
        let layout = try #require(text.layoutManager), container = try #require(text.textContainer)
        for index in 0..<content.utf16.count where index != 4 {
            var one = try #require(session.textDraft?.style)
            one.setColor(PaletteColor(red: 1, green: 0, blue: 0), in: NSRange(location: index, length: 1))
            let ink = try Pixels(EditorSession.textImage(one)).ink(onlyRed: true)
            let glyphs = layout.glyphRange(forCharacterRange: NSRange(location: index, length: 1), actualCharacterRange: nil)
            let place = text.convert(layout.boundingRect(forGlyphRange: glyphs, in: container), to: editor)
            #expect(place.insetBy(dx: -2, dy: -3).contains(ink), "\(font) letter \(index): drawn at \(ink), typed at \(place)")
            let line = layout.lineFragmentRect(forGlyphAt: glyphs.location, effectiveRange: nil), start = line.minX + layout.location(forGlyphAt: glyphs.location).x
            #expect(text.characterIndexForInsertion(at: CGPoint(x: start + 2, y: line.midY)) == index, "a click at the letter's top puts the caret before it")
        }
    }

    /// The text surface is a layer turned a quarter; a flipped layer mirrors it, a turned one turns it further.
    @Test(arguments: [(false, false), (true, false), (false, true), (true, true)])
    func theSurfaceFollowsTheLayer(flipX: Bool, flipY: Bool) throws {
        let session = makeSession()
        let id = try layer(session, style("春眠\n不觉晓"))
        try change(id, in: session) { $0.flipX = flipX; $0.flipY = flipY; $0.rotation = 25; $0.size.width *= 2; $0.size.height *= 2 }
        session.editActiveText()
        let view = CanvasView(session: session)
        view.frame = CGRect(x: 0, y: 0, width: 800, height: 600)
        view.synchronizeDisplay()
        let editor = try #require(view.inlineTextEditor), size = EditorSession.textBoxSize(style("春眠\n不觉晓"))
        let shown = try #require(editor.shownTransform)
        for corner in [CGPoint.zero, CGPoint(x: 1, y: 0), CGPoint(x: 0, y: 1)] {
            let point = view.convert(editor.convert(CGPoint(x: corner.x * size.width, y: corner.y * size.height), to: view), to: view)
            let expected = session.viewport.viewPoint(from: shown.point(corner), documentSize: CGSize(width: 800, height: 600))
            #expect(hypot(point.x - expected.x, point.y - expected.y) < 0.01, "the box's corner \(corner)")
        }
        // Where a line's start and a step along it and across it show inside the box.
        for pass in 0..<2 {
            if pass == 1 { editor.layoutSubtreeIfNeeded(); editor.viewWillDraw() }
            let surface = try #require(editor.textView.layer)
            func shows(_ point: CGPoint) -> CGPoint {
                let moved = point.applying(surface.affineTransform())
                return CGPoint(x: surface.position.x + moved.x, y: surface.position.y + moved.y)
            }
            func expected(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: flipX ? size.width - x : x, y: flipY ? size.height - y : y) }
            #expect(shows(.zero) == expected(size.width - 12, 12))
            #expect(shows(CGPoint(x: 30, y: 0)) == expected(size.width - 12, 42), "along a column")
            #expect(shows(CGPoint(x: 0, y: 48)) == expected(size.width - 60, 12), "to the next column")
            #expect(surface.bounds.size == CGSize(width: size.height - 24, height: size.width - 24))
        }
        // More text keeps the first column where it is, and what is committed is what was shown.
        session.textDraft?.style.content = "春眠\n不觉晓\n处处闻啼鸟"
        view.synchronizeDisplay()
        let grown = try #require(editor.shownTransform), first = CGPoint(x: flipX ? 0 : 1, y: flipY ? 1 : 0)
        #expect(hypot(grown.point(first).x - shown.point(first).x, grown.point(first).y - shown.point(first).y) < 0.001)
        #expect(session.finishText())
        let done = try #require(session.activeLayer?.transform)
        #expect(hypot(done.origin.x - grown.origin.x, done.origin.y - grown.origin.y) < 0.001 && abs(done.size.width - grown.size.width) < 0.001)
    }

    private func key(_ code: UInt16, _ character: Int, _ flags: NSEvent.ModifierFlags = []) throws -> NSEvent {
        let characters = String(try #require(UnicodeScalar(character)))
        return try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags.union([.function, .numericPad]), timestamp: 0, windowNumber: 0,
                                             context: nil, characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code))
    }

    @Test func typingComposingAndTheArrowKeys() throws {
        let session = makeSession { $0.fontName = "STSongti-SC-Regular" }
        session.beginText(at: CGPoint(x: 400, y: 100))
        let view = CanvasView(session: session)
        view.frame = CGRect(x: 0, y: 0, width: 800, height: 600)
        let window = CanvasWindow(view)
        view.synchronizeDisplay()
        let text = try #require(view.inlineTextEditor).textView, end = NSRange(location: NSNotFound, length: 0)
        window.makeFirstResponder(text)
        func turned() -> [NSRange] {
            var ranges: [NSRange] = []
            text.textStorage?.enumerateAttribute(.verticalGlyphForm, in: NSRange(location: 0, length: text.string.utf16.count)) { value, range, _ in if value != nil { ranges.append(range) } }
            return ranges
        }
        for piece in ["春", "a", "b", "眠", "\n", "不", "觉", "晓"] { text.insertText(piece, replacementRange: end); view.synchronizeDisplay() }
        #expect(session.textDraft?.style.content == "春ab眠\n不觉晓")
        #expect(turned() == VerticalText.turnedRanges(in: "春ab眠\n不觉晓"), "a letter typed after Latin doesn't lie down with it")

        // An input method's letters lie on their sides while it composes them, and what is chosen is the text.
        text.setMarkedText("chu'chu", selectedRange: NSRange(location: 7, length: 0), replacementRange: end)
        #expect(text.hasMarkedText() && turned().last == NSRange(location: 8, length: 7))
        view.synchronizeDisplay()
        #expect(text.hasMarkedText(), "a redraw leaves it composing")
        text.insertText("处处", replacementRange: end)
        view.synchronizeDisplay()
        #expect(!text.hasMarkedText() && session.textDraft?.style.content == "春ab眠\n不觉晓处处" && turned() == [NSRange(location: 1, length: 2), NSRange(location: 4, length: 1)])

        // The arrows go where they point: down the column, and left to the next one.
        text.setSelectedRange(NSRange(location: 1, length: 0))
        text.keyDown(with: try key(125, NSDownArrowFunctionKey))
        #expect(text.selectedRange().location == 2)
        text.setSelectedRange(NSRange(location: 0, length: 0))
        text.keyDown(with: try key(123, NSLeftArrowFunctionKey))
        #expect(text.selectedRange().location == 5)
        text.keyDown(with: try key(124, NSRightArrowFunctionKey))
        #expect(text.selectedRange().location == 0)
        // With Option they set the spacing the same way round: down opens the letters, left the columns.
        text.keyDown(with: try key(125, NSDownArrowFunctionKey, .option))
        #expect(session.textDraft?.style.tracking == 1 && session.textDraft?.style.leading == 0)
        text.keyDown(with: try key(126, NSUpArrowFunctionKey, .option))
        text.keyDown(with: try key(123, NSLeftArrowFunctionKey, .option))
        #expect(session.textDraft?.style.tracking == 0 && session.textDraft?.style.leading == 49)
        text.keyDown(with: try key(124, NSRightArrowFunctionKey, [.option, .shift]))
        #expect(session.textDraft?.style.leading == 39)

        let layers = session.document?.layers.count
        session.cancelText()
        view.synchronizeDisplay()
        #expect(session.document?.layers.count == layers && view.inlineTextEditor == nil)
    }

    /// Dragging the box's left edge makes a paragraph of what was typed: its first column stays, and it is committed where it
    /// was shown.
    @Test func aHandleTurnsTypedTextIntoABoxThatStays() throws {
        let session = makeSession()
        session.beginText(at: CGPoint(x: 400, y: 100))
        session.textDraft?.style.content = "春眠不觉晓处处"
        let view = CanvasView(session: session)
        view.frame = CGRect(x: 0, y: 0, width: 800, height: 600)
        let window = CanvasWindow(view)
        session.viewport.resize(to: view.bounds.size, backingScale: 1, documentSize: CGSize(width: 800, height: 600))
        session.zoom(to: 1)
        view.synchronizeDisplay()
        let editor = try #require(view.inlineTextEditor), typed = try #require(editor.shownTransform)
        func mouse(_ type: NSEvent.EventType, _ point: CGPoint) throws -> NSEvent {
            let place = view.convert(session.viewport.viewPoint(from: point, documentSize: CGSize(width: 800, height: 600)), to: nil)
            return try #require(NSEvent.mouseEvent(with: type, location: place, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
                                                   context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
        }
        let corner = CGPoint(x: typed.origin.x, y: typed.origin.y + typed.size.height)
        editor.mouseDown(with: try mouse(.leftMouseDown, corner))
        #expect(session.textDraft?.style.boxSize == typed.size && editor.shownTransform == typed)
        editor.mouseDragged(with: try mouse(.leftMouseDragged, CGPoint(x: corner.x - 100, y: corner.y - 120)))
        editor.mouseUp(with: try mouse(.leftMouseUp, CGPoint(x: corner.x - 100, y: corner.y - 120)))
        view.synchronizeDisplay()
        let boxed = LayerTransform(origin: CGPoint(x: typed.origin.x - 100, y: typed.origin.y), size: CGSize(width: typed.size.width + 100, height: typed.size.height - 120))
        #expect(editor.shownTransform == boxed && session.textDraft?.style.isVertical == true)
        #expect(session.finishText())
        #expect(session.activeLayer?.transform == boxed)
        let style = try #require(session.activeLayer?.liveText?.style), pixels = try Pixels(try #require(session.activeLayer?.asset?.image))
        #expect(!pixels.ink(in: column(1, style, in: boxed.size)).isNull, "what no longer fits the first column is in the second")
        withExtendedLifetime(window) {}
    }

    /// What is typed is drawn as it will be committed, vertical too.
    @Test func textLooksTheSameWhileEditingAndOnceCommitted() throws {
        let session = makeSession()
        let view = CanvasView(session: session)
        view.frame = CGRect(x: 0, y: 0, width: 800, height: 600)
        let window = CanvasWindow(view)
        session.viewport.resize(to: view.bounds.size, backingScale: 1, documentSize: CGSize(width: 800, height: 600))
        session.zoom(to: 1.5)
        func snapshot() throws -> [UInt8] {
            view.synchronizeDisplay()
            view.subviews.forEach { $0.isHidden = true }
            defer { view.subviews.forEach { $0.isHidden = false } }
            let rep = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
            view.cacheDisplay(in: view.bounds, to: rep)
            return Array(UnsafeBufferPointer(start: try #require(rep.bitmapData), count: rep.bytesPerRow * rep.pixelsHigh))
        }
        let blank = try snapshot()
        session.beginText(at: CGPoint(x: 400, y: 250))
        session.textDraft?.style.content = "春眠 ab\n不觉晓"
        let editing = try snapshot()
        #expect(editing != blank)
        #expect(session.finishText())
        let committed = try snapshot()
        #expect(editing.count == committed.count && zip(editing, committed).allSatisfy { abs(Int($0) - Int($1)) <= 2 })
        withExtendedLifetime(window) {}
    }

    // MARK: The switch

    @Test func newTextTurnsAboutTheClickAndBack() throws {
        let click = CGPoint(x: 400, y: 200)
        func begun(_ vertical: Bool) -> EditorSession {
            let session = makeSession { $0.isVertical = vertical }
            session.beginText(at: click)
            session.textDraft?.style.content = "春眠不觉晓\n处处"
            return session
        }
        // Switched while typing, it is where it would be had it been set so before the click.
        for vertical in [true, false] {
            let session = begun(!vertical), before = session.textDraft?.origin
            session.setTextVertical(vertical)
            let other = begun(vertical), draft = try #require(session.textDraft), expected = try #require(other.textDraft)
            #expect(draft.style == expected.style)
            #expect(hypot(draft.origin.x - expected.origin.x, draft.origin.y - expected.origin.y) < 0.001, "\(draft.origin) and \(expected.origin)")
            session.setTextVertical(!vertical)
            #expect(hypot(session.textDraft!.origin.x - before!.x, session.textDraft!.origin.y - before!.y) < 0.001)
        }
    }

    @Test(arguments: [(false, 0), (true, 30)] as [(Bool, CGFloat)], TextAlignment.allCases)
    func aLayerTurnsAboutItsPointInOneUndoStep(changed: (flipX: Bool, rotation: CGFloat), alignment: TextAlignment) throws {
        let session = makeSession()
        var lines = style("春眠不觉晓\nabc")
        lines.isVertical = false
        lines.alignment = alignment
        let id = try layer(session, lines)
        try change(id, in: session) { $0.flipX = changed.flipX; $0.rotation = changed.rotation; $0.size.width *= 1.5; $0.size.height *= 1.5 }
        let old = try #require(session.activeLayer), steps = session.history.undoCount
        /// The point the layer's text is set from, on the document.
        func set(_ layer: ImageLayer) throws -> CGPoint {
            let size = CGSize(width: try #require(layer.asset?.image.width), height: try #require(layer.asset?.image.height))
            let anchor = try #require(layer.liveText?.style).anchor(in: size), x = anchor.x / size.width
            return layer.transform.point(CGPoint(x: layer.transform.flipX ? 1 - x : x, y: anchor.y / size.height))
        }
        session.setTextVertical(true)
        #expect(session.textDraft?.layerID == id, "it opens for editing, as for any setting of the Type bar")
        #expect(session.finishText())
        let new = try #require(session.activeLayer)
        #expect(new.liveText?.style.isVertical == true && new.liveText?.style.content == lines.content && session.history.undoCount == steps + 1)
        #expect(new.transform.rotation == changed.rotation && new.transform.flipX == changed.flipX)
        #expect(abs(new.transform.size.width - CGFloat(new.asset!.image.width) * 1.5) < 0.001 && abs(new.transform.size.height - CGFloat(new.asset!.image.height) * 1.5) < 0.001)
        let from = try set(old), to = try set(new)
        #expect(hypot(from.x - to.x, from.y - to.y) < 0.001, "\(from) to \(to)")
        session.setTextVertical(false)
        #expect(session.finishText())
        let back = try #require(session.activeLayer)
        #expect(hypot(back.transform.origin.x - old.transform.origin.x, back.transform.origin.y - old.transform.origin.y) < 0.001 && back.liveText?.style == lines)
        session.undo()
        session.undo()
        #expect(session.activeLayer?.liveText?.style == lines && session.activeLayer?.transform == old.transform && session.activeLayer?.asset?.image === old.asset?.image)
    }

    @Test func aParagraphKeepsItsBox() throws {
        let session = makeSession { $0.isVertical = false }
        session.beginText(in: CGRect(x: 100, y: 120, width: 240, height: 180))
        session.textDraft?.style.content = "春眠不觉晓处处闻啼鸟"
        let view = CanvasView(session: session)
        view.frame = CGRect(x: 0, y: 0, width: 800, height: 600)
        for vertical in [true, false, true] {
            session.setTextVertical(vertical)
            view.synchronizeDisplay()
            #expect(view.inlineTextEditor?.shownTransform == LayerTransform(origin: CGPoint(x: 100, y: 120), size: CGSize(width: 240, height: 180)))
        }
        #expect(session.finishText())
        #expect(session.activeLayer?.transform.origin == CGPoint(x: 100, y: 120) && session.activeLayer?.size == CGSize(width: 240, height: 180))
        session.setTextVertical(false)
        #expect(session.finishText())
        #expect(session.activeLayer?.transform.origin == CGPoint(x: 100, y: 120) && session.activeLayer?.liveText?.style.vertical == nil)
    }

    @Test func withNoTextTheSwitchSetsWhatTheNextWillBe() {
        let session = makeSession { $0.isVertical = false }
        session.setTextVertical(true)
        #expect(session.textDraft == nil && session.textDefaults.isVertical)
        session.beginText(at: CGPoint(x: 100, y: 100))
        #expect(session.textDraft?.style.isVertical == true)
        session.cancelText()
        session.setTextVertical(false)
        #expect(session.textDefaults.vertical == nil)
    }

    @Test func colorMaskAndEffectsWorkOnVerticalText() async throws {
        let session = makeSession()
        let id = try layer(session, style("春眠\n不觉晓"))
        let size = try #require(session.activeLayer?.size), steps = session.history.undoCount
        #expect(session.recolorText(id, to: PaletteColor(red: 1, green: 0, blue: 0)))
        #expect(session.activeLayer?.liveText?.style.isVertical == true && session.activeLayer?.size == size && session.history.undoCount == steps + 1)
        let index = try #require(session.document?.layers.firstIndex { $0.id == id })
        var effects = LayerEffects()
        effects.stroke = StrokeEffect()
        session.document?.layers[index].effects = effects
        let exported = try await ImageExporter.shared.render(try #require(session.projectSnapshot())).image
        let pixels = try Pixels(exported), origin = try #require(session.activeLayer?.origin)
        let ink = pixels.ink()
        #expect(ink.minX >= origin.x && ink.maxX <= origin.x + size.width && ink.minY >= origin.y && ink.height > 100)
        #expect(!pixels.ink(onlyRed: true).isNull)

        // A mask hides the ends of the columns, and stays where it is when the text is edited and set in lines.
        let provider = try #require(CGDataProvider(data: Data([255, 255, 0, 0]) as CFData))
        let halves = try #require(CGImage(width: 1, height: 4, bitsPerComponent: 8, bitsPerPixel: 8, bytesPerRow: 1, space: CGColorSpaceCreateDeviceGray(),
                                          bitmapInfo: CGBitmapInfo(rawValue: 0), provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent))
        session.document?.layers[index].effects = nil
        session.document?.layers[index].mask = LayerMask(asset: try LayerMask.asset(from: halves))
        let masked = try Pixels(try await ImageExporter.shared.render(try #require(session.projectSnapshot())).image).ink()
        #expect(!masked.isNull && masked.minY < origin.y + size.height * 0.25 && masked.maxY <= origin.y + size.height * 0.75)
        let covered = try #require(session.document?.layers[index]).maskTransform
        session.selectLayer(id)
        session.setTextVertical(false)
        #expect(session.finishText())
        let lines = try #require(session.document?.layers[index])
        #expect(lines.liveText?.style.isVertical == false && lines.mask != nil && lines.maskTransform == covered)
    }

    // MARK: Files

    @Test func onlyAProjectWithVerticalTextNeedsVersion29() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("VerticalText-\(UUID())")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let session = makeSession()
        var lines = style("春眠 ab")
        lines.isVertical = false
        let id = try layer(session, lines)
        let plain = folder.appendingPathComponent("plain.comp"), vertical = folder.appendingPathComponent("vertical.comp")
        try await ProjectStore.shared.save(try #require(session.projectSnapshot()), to: plain)
        let saved = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: plain.appendingPathComponent("manifest.json"))) as? [String: Any])
        #expect(saved["version"] as? Int == 24)
        let text = try #require((saved["layers"] as? [[String: Any]])?.last?["text"] as? [String: Any])
        #expect(text["content"] as? String == "春眠 ab" && text["vertical"] == nil, "nothing new in a project without vertical text")

        // A Camera Raw layer goes on being saved at 28, and only vertical text brings 29.
        var raw = LayerAdjustment(kind: .cameraRaw)
        raw.cameraRaw.exposure = 0.5
        session.document?.layers.insert(ImageLayer(id: UUID(), asset: nil, name: "Camera Raw", isVisible: true, transform: LayerTransform(origin: .zero, size: CGSize(width: 800, height: 600)),
                                                   adjustment: raw), at: 0)
        let graded = folder.appendingPathComponent("graded.comp")
        try await ProjectStore.shared.save(try #require(session.projectSnapshot()), to: graded)
        #expect(try await ProjectStore.shared.load(from: graded).manifest.version == 28)

        session.selectLayer(id)
        session.setTextVertical(true)
        #expect(session.finishText())
        try await ProjectStore.shared.save(try #require(session.projectSnapshot()), to: vertical)
        let loaded = try await ProjectStore.shared.load(from: vertical)
        #expect(loaded.manifest.version == 29)
        let reopened = EditorSession()
        reopened.installProject(loaded, from: vertical)
        let live = try #require(reopened.document?.layers.last?.liveText)
        #expect(live.style == session.activeLayer?.liveText?.style && live.style.vertical == true)

        // The same said by an older file isn't one a release wrote.
        var older = loaded.manifest
        older.version = 28
        try JSONEncoder().encode(older).write(to: vertical.appendingPathComponent("manifest.json"))
        await #expect(throws: ProjectError.self) { _ = try await ProjectStore.shared.load(from: vertical) }
    }

    /// The example in docs/writing-comp-files.md, with a box written the way it says.
    @Test func theTextInTheDocsIsRead() throws {
        let json = #"""
        { "content": "春眠不觉晓，\n处处闻啼鸟。", "fontName": "PingFangSC-Regular", "fontSize": 72, "red": 0.1, "green": 0.1, "blue": 0.1,
          "alignment": "Left", "tracking": 0, "leading": 0, "vertical": true, "boxSize": [300, 500] }
        """#
        let style = try JSONDecoder().decode(LayerTextStyle.self, from: Data(json.utf8))
        #expect(style.isValid && style.isVertical && style.boxSize == CGSize(width: 300, height: 500) && style.content.contains("\n"))
        #expect(try EditorSession.textImage(style).width == 300)
    }

    @Test func aiAppsPlaceVerticalTextByItsUpperLeftCorner() throws {
        let session = makeSession { $0.isVertical = false }
        let id = try #require(session.document?.id), corner = CGPoint(x: 130, y: 70)
        var lines = style("春眠\n不觉晓")
        lines.isVertical = false
        for direction in [nil, "horizontal", "vertical"] as [String?] {
            #expect(session.applyText(try EditorAutomation.textDraft(lines, corner: corner, direction: direction, documentID: id)))
            #expect(session.activeLayer?.origin == corner && session.activeLayer?.liveText?.style.isVertical == (direction == "vertical"))
        }
        #expect(throws: (any Error).self) { try EditorAutomation.textDraft(lines, corner: corner, direction: "sideways", documentID: id) }
        #expect(throws: (any Error).self) { try EditorAutomation.textDraft(lines, corner: corner, direction: 1, documentID: id) }
    }

    /// A Photoshop file with a vertical type layer, whose pixels are `drawn`.
    private func photoshop(_ content: String, _ style: LayerTextStyle, drawn: CGImage, at origin: CGPoint,
                           bounds: (CGFloat, CGFloat, CGFloat, CGFloat)? = nil) throws -> PSDImport {
        var record = PSDRecord(id: UUID(), parentID: nil, name: "Vertical")
        record.image = drawn
        record.bounds = CGRect(origin: origin, size: CGSize(width: drawn.width, height: drawn.height))
        let block = PSDFixture.tySh(text: content.replacingOccurrences(of: "\n", with: "\r"), font: style.fontName, fontSize: style.fontSize,
                                    justification: [.left: 0, .right: 1, .center: 2][style.alignment]!, vertical: true, bounds: bounds,
                                    glyphBounds: bounds.map { ($0.0 + 20, $0.1 + 20, $0.2 - 20, $0.3 - 20) })
        let file = try PSDFixture.data(PSDDocument(width: 500, height: 500, resolution: 72, layers: [record]),
                                       composite: try EditorSession.shapeImage(.rectangle, size: CGSize(width: 500, height: 500), color: .black),
                                       extras: [record.id: ["TySh": block]])
        return try PSDDocumentBuilder.makeImport(try PSDReader.read(file))
    }

    @Test func photoshopVerticalTextIsTextWhereItCoversItsPixels() throws {
        let content = "Vertical 12\nText 2026", style = style(content, font: "Helvetica", size: 32)
        let image = try EditorSession.textImage(style), ink = try Pixels(image).ink()
        let drawn = try #require(image.cropping(to: ink))
        let imported = try photoshop(content, style, drawn: drawn, at: CGPoint(x: 90, y: 40)), layer = try #require(imported.layers.first)
        let live = try #require(layer.liveText)
        #expect(live.style.isVertical && live.style.content == content && live.style.fontSize == 32)
        #expect(layer.origin == CGPoint(x: 90 - ink.minX, y: 40 - ink.minY), "its letters are on Photoshop's")
        #expect(!imported.conversions.contains { $0.message == PSDText.rasterizedNote })

        // A paragraph in its box, lined up at the bottom.
        var boxed = style
        boxed.alignment = .right
        boxed.boxSize = CGSize(width: 174, height: 224)
        let paragraph = try EditorSession.textImage(boxed), rect = try Pixels(paragraph).ink()
        let second = try photoshop(content, boxed, drawn: try #require(paragraph.cropping(to: rect)), at: CGPoint(x: 60, y: 50), bounds: (0, 0, 150, 200))
        #expect(second.layers.first?.liveText?.style.boxSize == boxed.boxSize && second.layers.first?.origin == CGPoint(x: 60 - rect.minX, y: 50 - rect.minY))
    }

    /// Set otherwise than Compositor would, or with something in it that the text doesn't say, it stays the pixels it was.
    @Test func photoshopVerticalTextThatWouldChangeStaysPixels() throws {
        let content = "Vertical 12\nText 2026", style = style(content, font: "Helvetica", size: 32)
        func kept(_ change: (inout LayerTextStyle) -> Void) throws -> Bool {
            var other = style
            change(&other)
            let image = try EditorSession.textImage(other), ink = try Pixels(image).ink()
            let imported = try photoshop(content, style, drawn: try #require(image.cropping(to: ink)), at: CGPoint(x: 90, y: 40))
            guard let layer = imported.layers.first, layer.liveText == nil else { return false }
            return layer.origin == CGPoint(x: 90, y: 40) && layer.size == ink.size && imported.conversions.contains { $0.message == PSDText.rasterizedNote }
        }
        #expect(try !kept { _ in })
        #expect(try kept { $0.content = "Vertical 21\nText 2026" })
        #expect(try kept { $0.fontName = "Helvetica-Bold" })
        #expect(try kept { $0.fontSize = 34 })
        #expect(try kept { $0.tracking = 2 })
        #expect(try kept { $0.leading = 44 })
        #expect(try kept { $0.isVertical = false })
        // Stacked upright, as Photoshop does with Standard Vertical Roman Alignment.
        #expect(try kept { $0.content = "V\ne\nr\nt\ni\nc\na\nl"; $0.isVertical = false })
    }
}
