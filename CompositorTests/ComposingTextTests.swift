import AppKit
import Testing
@testable import Compositor

/// Letters an input method is still composing on the canvas, before any is chosen.
@MainActor @Suite(.serialized) struct ComposingTextTests {
    enum Placed: CaseIterable { case plain, mirrored, upsideDown, turned, zoomed }
    private let nowhere = NSRange(location: NSNotFound, length: 0)

    /// Text on a layer placed as `placed` says, opened for editing.
    private func open(_ content: String, vertical: Bool, alignment: Compositor.TextAlignment, placed: Placed, box: CGSize? = nil) throws -> (EditorSession, CanvasView, CanvasWindow) {
        let session = EditorSession()
        session.createDocument(width: 600, height: 600, emptyLayer: true)
        session.selectTool(.type)
        var style = LayerTextStyle()
        style.content = content
        style.fontName = "PingFangSC-Regular"
        style.fontSize = 32
        style.alignment = alignment
        style.boxSize = box
        if vertical { style.isVertical = true }
        style.setColor(PaletteColor(red: 0.9, green: 0, blue: 0), in: NSRange(location: 0, length: 2))
        session.beginText(at: CGPoint(x: 300, y: 200), newLayer: true)
        session.textDraft?.style = style
        try #require(session.finishText())
        let index = try #require(session.document?.layers.firstIndex { $0.id == session.activeLayerID })
        switch placed {
        case .mirrored: session.document?.layers[index].transform.flipX = true
        case .upsideDown: session.document?.layers[index].transform.flipY = true
        case .turned:
            session.document?.layers[index].transform.rotation = 25
            session.document?.layers[index].transform.size.width *= 1.25
            session.document?.layers[index].transform.size.height *= 1.25
        case .plain, .zoomed: break
        }
        session.editActiveText()
        let view = CanvasView(session: session)
        view.frame = CGRect(x: 0, y: 0, width: 600, height: 600)
        let window = CanvasWindow(view)
        session.viewport.resize(to: view.bounds.size, backingScale: 1, documentSize: CGSize(width: 600, height: 600))
        session.zoom(to: placed == .zoomed ? 1.75 : 1)
        view.synchronizeDisplay()
        window.makeFirstResponder(try #require(view.inlineTextEditor).textView)
        return (session, view, window)
    }

    /// The canvas as it is drawn under the text view, whose own caret and markings are left out.
    private func drawn(_ view: CanvasView) throws -> Data {
        let editor = try #require(view.inlineTextEditor)
        editor.alphaValue = 0
        defer { editor.alphaValue = 1 }
        let bitmap = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: bitmap)
        return Data(bytes: try #require(bitmap.bitmapData), count: bitmap.bytesPerRow * bitmap.pixelsHigh)
    }

    /// They show in the text where they are being put, as the same letters typed there do, and leave no trace when they
    /// are given up.
    @Test(arguments: [false, true], Compositor.TextAlignment.allCases) func lettersBeingComposedShowAsTyped(vertical: Bool, alignment: Compositor.TextAlignment) throws {
        for placed in Placed.allCases {
            for (replaced, letters) in [(NSRange(location: 6, length: 0), "chu'chu'wen'ti"), (NSRange(location: 1, length: 0), "mian"), (NSRange(location: 3, length: 2), "bu'jue")] {
                let (session, view, window) = try open("春眠\n不觉晓", vertical: vertical, alignment: alignment, placed: placed)
                let editor = try #require(view.inlineTextEditor), text = editor.textView
                let what = Comment(rawValue: "\(placed) \(letters)")
                let resting = try drawn(view), box = editor.shownTransform, content = session.textDraft?.style.content

                // Composed letter by letter, as an input method sends them.
                text.setSelectedRange(replaced)
                for count in 1...letters.count {
                    text.setMarkedText(String(letters.prefix(count)), selectedRange: NSRange(location: count, length: 0), replacementRange: nowhere)
                }
                #expect(text.hasMarkedText() && session.textDraft?.style.content == content, "nothing is chosen yet")
                let layout = try #require(text.layoutManager), container = try #require(text.textContainer)
                let marked = layout.glyphRange(forCharacterRange: text.markedRange(), actualCharacterRange: nil)
                #expect(marked.length > 0 && NSIntersectionRange(layout.glyphRange(for: container), marked) == marked, what)
                let composing = try drawn(view), grown = editor.shownTransform

                // Chosen as they are, the text is what typing them makes, and nothing moves.
                text.insertText(letters, replacementRange: nowhere)
                view.synchronizeDisplay()
                #expect(!text.hasMarkedText() && editor.shownTransform == grown, what)
                #expect(try drawn(view) == composing, what)
                #expect(composing != resting && grown != box, what)
                let (typed, other, shown) = try open("春眠\n不觉晓", vertical: vertical, alignment: alignment, placed: placed)
                try #require(other.inlineTextEditor).textView.insertText(letters, replacementRange: replaced)
                #expect(session.textDraft?.style == typed.textDraft?.style, what)
                #expect(session.finishText() && typed.finishText())
                #expect(session.activeLayer?.transform == typed.activeLayer?.transform, what)
                #expect(session.activeLayer?.asset?.image.dataProvider?.data == typed.activeLayer?.asset?.image.dataProvider?.data, what)
                withExtendedLifetime((window, shown)) {}
            }
        }
    }

    @Test(arguments: [false, true]) func lettersGivenUpLeaveTheTextAsItWas(vertical: Bool) throws {
        for box in [nil, CGSize(width: 220, height: 220)] as [CGSize?] {
            let (session, view, window) = try open("春眠\n不觉晓", vertical: vertical, alignment: .center, placed: .plain, box: box)
            let editor = try #require(view.inlineTextEditor), text = editor.textView
            let resting = try drawn(view), place = editor.shownTransform, style = session.textDraft?.style
            text.setSelectedRange(NSRange(location: 1, length: 0))
            text.setMarkedText("chun", selectedRange: NSRange(location: 4, length: 0), replacementRange: nowhere)
            #expect(try drawn(view) != resting)
            text.setMarkedText("", selectedRange: NSRange(location: 0, length: 0), replacementRange: nowhere)
            #expect(try drawn(view) == resting)
            #expect(editor.shownTransform == place && session.textDraft?.style == style && text.string == style?.content)
            withExtendedLifetime(window) {}
        }
    }

    /// New text's first letters are composed in a box that was empty.
    @Test(arguments: [false, true]) func theFirstLettersShow(vertical: Bool) throws {
        let session = EditorSession()
        session.createDocument(width: 600, height: 600, emptyLayer: true)
        session.selectTool(.type)
        session.textDefaults.isVertical = vertical
        session.beginText(at: CGPoint(x: 300, y: 200))
        let view = CanvasView(session: session)
        view.frame = CGRect(x: 0, y: 0, width: 600, height: 600)
        let window = CanvasWindow(view)
        view.synchronizeDisplay()
        let editor = try #require(view.inlineTextEditor), empty = try drawn(view)
        window.makeFirstResponder(editor.textView)
        editor.textView.setMarkedText("chun'mian", selectedRange: NSRange(location: 9, length: 0), replacementRange: nowhere)
        let size = try #require(editor.shownTransform?.size), composing = try drawn(view)
        #expect((vertical ? size.height : size.width) > 200 && composing != empty)
        editor.textView.insertText("春眠", replacementRange: nowhere)
        view.synchronizeDisplay()
        #expect(session.textDraft?.style.content == "春眠")
        withExtendedLifetime(window) {}
    }
}
