import AppKit
import Testing
@testable import Compositor

/// The Levels and Hue/Saturation panels' previews of a large layer: in their texture before a frame draws them, and let go
/// once another is up or the panel closes.
@MainActor @Suite(.serialized)
struct PanelPreviewTests {
    enum Panel: CaseIterable { case levels, hueSaturation }
    private struct Late: Error {}

    /// Just large enough for a preview to be sent ahead.
    private func session() throws -> EditorSession {
        let width = 2000, height = 1300, context = try BrushRaster.context(width: width, height: height, mask: false)
        for x in stride(from: 0, to: width, by: 50) {
            context.setFillColor(CGColor(srgbRed: CGFloat(x) / CGFloat(width), green: x % 100 == 0 ? 0.7 : 0.25, blue: 0.4, alpha: 1))
            context.fill(CGRect(x: x, y: 0, width: 50, height: height))
        }
        let image = try #require(context.makeImage()), session = EditorSession()
        session.createDocument(width: width, height: height)
        session.insert(ImportedImage(image: image, thumbnail: try PixelAdjust.thumbnail(of: image), name: "Photo"))
        return session
    }
    private func canvas(_ session: EditorSession) throws -> (CanvasView, NSWindow) {
        let canvas = CanvasView(session: session), size = try #require(session.document?.size)
        canvas.frame = CGRect(x: 0, y: 0, width: 800, height: 520)
        let window = CanvasWindow(canvas)
        session.viewport.resize(to: canvas.bounds.size, backingScale: 1, documentSize: size)
        canvas.synchronizeDisplay()
        return (canvas, window)
    }
    private func draw(_ canvas: CanvasView) throws -> Data {
        let renderer = try #require(GPUCanvasRenderer.shared), frame = try #require(canvas.gpuFrame(size: canvas.bounds.size))
        let image = try #require(renderer.context.createCGImage(frame, from: canvas.bounds, format: .RGBA8, colorSpace: renderer.space))
        return try #require(image.dataProvider?.data) as Data
    }

    private func open(_ panel: Panel, in session: EditorSession) throws {
        switch panel {
        case .levels: session.beginLevels(); _ = try #require(session.levels)
        case .hueSaturation: session.beginHueSaturation(); _ = try #require(session.hueSaturation)
        }
    }
    /// `amount` 0 is a panel that does nothing.
    private func set(_ panel: Panel, _ amount: Double, preview: Bool = true, in session: EditorSession) {
        switch panel {
        case .levels:
            var settings = LevelsSettings()
            settings.ranges[0].gamma = 1 + amount
            session.updateLevels(settings, preview: preview)
        case .hueSaturation:
            var settings = HueSaturationSettings()
            settings.adjustments[.master, default: RangeAdjustment()].saturation = amount * 100
            session.updateHueSaturation(settings, preview: preview)
        }
    }
    private func shown(_ panel: Panel, in session: EditorSession) -> CGImage? {
        panel == .levels ? session.levels?.preparedPreview : session.hueSaturation?.preparedPreview
    }
    private func working(_ panel: Panel, in session: EditorSession) -> Bool {
        panel == .levels ? session.levels?.previewTask != nil || session.levels?.pending != nil
            : session.hueSaturationTask != nil || session.hueSaturationPending != nil
    }
    /// Gives up after a while, so that nothing coming fails the test rather than holding it.
    /// Long enough for a busy run: beside suites that fill every core a preview has taken most of a minute to come.
    private func settle(_ panel: Panel, in session: EditorSession) async throws {
        let start = ContinuousClock.now
        while working(panel, in: session) {
            guard start.duration(to: .now) < .seconds(120) else { Issue.record("the preview never came"); throw Late() }
            try await Task.sleep(for: .milliseconds(2))
        }
    }

    @Test(arguments: Panel.allCases) func aPreviewIsSentBeforeItShows(_ panel: Panel) async throws {
        let session = try session(), renderer = try #require(GPUCanvasRenderer.shared), (canvas, window) = try canvas(session)
        defer { _ = window }
        let before = try draw(canvas)
        try open(panel, in: session)
        var past: [CGImage] = []
        for amount in [0.3, 0.6, -0.4] {
            set(panel, amount, in: session)
            try await settle(panel, in: session)
            let image = try #require(shown(panel, in: session)), sent = renderer.cachedLevels(of: image)
            #expect(!sent.isEmpty, "sent before any frame drew it")
            let frame = try draw(canvas)
            #expect(frame != before && renderer.cachedLevels(of: image) == sent, "drawn from the texture it was sent to")
            renderer.release(image)
            #expect(try draw(canvas) == frame, "as from one made for the frame")
            #expect(past.allSatisfy { renderer.cachedLevels(of: $0).isEmpty }, "the ones before are let go")
            past.append(image)
        }
        // Back at settings that do nothing, and with Preview off.
        set(panel, 0, in: session)
        #expect(shown(panel, in: session) == nil && past.allSatisfy { renderer.cachedLevels(of: $0).isEmpty })
        #expect(try draw(canvas) == before)
        set(panel, 0.5, in: session)
        try await settle(panel, in: session)
        past.append(try #require(shown(panel, in: session)))
        set(panel, 0.5, preview: false, in: session)
        #expect(shown(panel, in: session) == nil && past.allSatisfy { renderer.cachedLevels(of: $0).isEmpty })
        #expect(try draw(canvas) == before)
    }

    /// Closed with OK or Cancel, and with a render still under way.
    @Test(arguments: Panel.allCases) func closingLetsThePreviewGo(_ panel: Panel) async throws {
        let session = try session(), renderer = try #require(GPUCanvasRenderer.shared), (canvas, window) = try canvas(session)
        defer { _ = window }
        let before = try draw(canvas)
        for commits in [false, true] {
            try open(panel, in: session)
            set(panel, 0.5, in: session)
            try await settle(panel, in: session)
            let image = try #require(shown(panel, in: session)), frame = try draw(canvas)
            #expect(!renderer.cachedLevels(of: image).isEmpty)
            set(panel, commits ? 0.5 : 0.2, in: session)
            switch (panel, commits) {
            case (.levels, false): session.cancelLevels()
            case (.levels, true): await session.commitLevels()
            case (.hueSaturation, false): session.cancelHueSaturation()
            case (.hueSaturation, true): await session.commitHueSaturation()
            }
            #expect(session.levels == nil && session.hueSaturation == nil && renderer.cachedLevels(of: image).isEmpty)
            #expect(try draw(canvas) == (commits ? frame : before))
        }
    }
}
