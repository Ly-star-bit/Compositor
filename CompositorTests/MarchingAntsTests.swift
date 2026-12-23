import AppKit
import Testing
@testable import Compositor

/// The ants along a detailed outline are drawn from a picture of its lines, made away from the main thread; those along a
/// simple one are stroked as ever.
@MainActor @Suite(.serialized)
struct MarchingAntsTests {
    private static let page = CGSize(width: 900, height: 600)
    /// A field of dots, islands and ragged edges with well over the 20,000 corners an outline is stroked at.
    private static func detailed() throws -> CGPath {
        let width = Int(page.width), height = Int(page.height)
        var state: UInt64 = 11
        var mask = [UInt8](repeating: 0, count: width * height)
        for y in 40..<height - 60 { for x in 90..<width - 30 {
            state = state &* 6364136223846793005 &+ 1442695040888963407
            let noise = Double((state ^ (state >> 29)) >> 40) / Double(1 << 24)
            if sin(Double(x) / 40) + cos(Double(y) / 30) + noise * 1.2 > 1.1 { mask[y * width + x] = 255 }
        } }
        return try #require(try MagicWand.outline(of: mask, width: width, height: height))
    }

    private struct Stage {
        let session: EditorSession, canvas: CanvasView, overlay: TransformOverlay, window: NSWindow, scale: CGFloat
        /// What the overlay draws over mid gray, as one channel's values, `scale` pixels per point.
        @MainActor func draw() throws -> (pixels: [UInt8], seconds: Double) {
            let context = try MarchingAntsTests.ground(overlay.bounds.size, scale: scale)
            let graphics = NSGraphicsContext(cgContext: context, flipped: true)
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = graphics
            defer { NSGraphicsContext.restoreGraphicsState() }
            let start = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
            overlay.draw(overlay.bounds)
            let taken = Double(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) - start) / 1e9
            return (MarchingAntsTests.bytes(context), taken)
        }
        /// Draws until the lines are those of the view as it is. A picture that doesn't come ends the test: waiting for it
        /// case after case takes minutes. Rounds count as well as time: other suites can hold the main thread for seconds.
        @MainActor func settled() async throws -> [UInt8] {
            let start = ContinuousClock.now
            var last = try draw().pixels, rounds = 0
            while rounds < 100 || start.duration(to: .now) < .seconds(2) {
                rounds += 1
                try await Task.sleep(for: .milliseconds(20))
                let phase = overlay.antsPhase, next = try draw().pixels
                if next == last, next.contains(where: { $0 != 128 }) { return next }
                last = phase == overlay.antsPhase ? next : last
            }
            struct NoPicture: Error {}
            throw NoPicture()
        }
        var toView: CGAffineTransform {
            let origin = session.viewport.documentRect(session.document!.size).origin, zoom = session.viewport.pointsPerPixel
            return CGAffineTransform(translationX: origin.x, y: origin.y).scaledBy(x: zoom, y: zoom)
        }
    }
    private static func ground(_ size: CGSize, scale: CGFloat) throws -> CGContext {
        let width = Int(size.width * scale), height = Int(size.height * scale)
        let context = try #require(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(CGColor(srgbRed: 128 / 255, green: 128 / 255, blue: 128 / 255, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.translateBy(x: 0, y: CGFloat(height))
        context.scaleBy(x: scale, y: -scale)
        return context
    }
    private static func bytes(_ context: CGContext) -> [UInt8] {
        let pixels = context.data!.assumingMemoryBound(to: UInt8.self)
        return (0..<context.width * context.height).map { pixels[$0 * 4] }
    }
    private func stage(_ path: CGPath, zoom: CGFloat, scale: CGFloat) throws -> Stage {
        let session = EditorSession()
        session.createDocument(width: Int(Self.page.width), height: Int(Self.page.height), emptyLayer: true)
        session.selectTool(.hand)
        session.document?.selection = DocumentSelection(path: path)
        let canvas = CanvasView(session: session)
        canvas.frame = CGRect(x: 0, y: 0, width: 420, height: 300)
        let window = CanvasWindow(canvas, scale: scale)
        session.viewport.resize(to: canvas.bounds.size, backingScale: scale, documentSize: session.document?.size)
        session.viewport.fit(documentSize: Self.page)
        session.zoom(to: zoom * scale)
        canvas.synchronizeDisplay()
        let overlay = try #require(canvas.subviews.lazy.compactMap { $0 as? TransformOverlay }.first)
        overlay.frame = canvas.bounds
        return Stage(session: session, canvas: canvas, overlay: overlay, window: window, scale: scale)
    }
    /// The outline as strokes: where any line is.
    private func lines(_ path: CGPath, _ stage: Stage) throws -> [UInt8] {
        let context = try Self.ground(stage.overlay.bounds.size, scale: stage.scale)
        context.setFillColor(gray: 0, alpha: 1)
        context.fill(stage.overlay.bounds)
        var transform = stage.toView
        context.addPath(try #require(path.copy(using: &transform)))
        context.setLineWidth(1)
        context.setStrokeColor(gray: 1, alpha: 1)
        context.strokePath()
        return Self.bytes(context)
    }

    /// One redraw at rest is a small part of the time one stroke of the outline takes, let alone the two it was.
    @Test func aRedrawDoesNotStrokeADetailedOutline() async throws {
        let path = try Self.detailed(), stage = try stage(path, zoom: 1, scale: 2)
        _ = try await stage.settled()
        let start = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
        _ = try lines(path, stage)
        let stroke = Double(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) - start) / 1e9
        let redraws = try (0..<5).map { _ in try stage.draw().seconds }.sorted()
        #expect(redraws[2] < stroke / 2, "a redraw takes \(redraws[2] * 1000) ms, a stroke \(stroke * 1000)")
        // Nor the first one after the view has moved or zoomed.
        stage.session.viewport.pan = CGSize(width: stage.session.viewport.pan.width + 31, height: stage.session.viewport.pan.height - 12)
        #expect(try stage.draw().seconds < stroke / 2)
        stage.session.zoom(to: 3)
        #expect(try stage.draw().seconds < stroke / 2)
    }

    /// The lines lie where the outline's strokes would, black on one half of each stripe and white on the other.
    @Test(arguments: [0.5, 1, 2], [1, 2]) func theLinesLieAlongTheOutline(zoom: Double, scale: Int) async throws {
        let path = try Self.detailed(), stage = try stage(path, zoom: zoom, scale: CGFloat(scale))
        #expect(stage.session.viewport.pointsPerPixel == CGFloat(zoom))
        let drawn = try await stage.settled(), stroked = try lines(path, stage)
        guard zoom * Double(scale) >= 1 else { return }   // zoomed out further, a simplified outline's: below
        // At one pixel a point a line lies half on each of two, which Core Graphics rounds its own way.
        let width = Int(stage.overlay.bounds.width) * scale, faint = scale == 1
        var missing = 0, stray = 0, marked = 0, dark = 0, light = 0
        for index in drawn.indices {
            let apart = abs(Int(drawn[index]) - 128)
            if stroked[index] > 250 { marked += 1; if apart < (faint ? 25 : 100) { missing += 1 } }
            if apart > 5, stroked[index] == 0 {
                let near = [-width - 1, -width, -width + 1, -1, 1, width - 1, width, width + 1].contains { stroked.indices.contains(index + $0) && stroked[index + $0] > 0 }
                if !faint || !near { stray += 1 }
            }
            if drawn[index] < 70 { dark += 1 } else if drawn[index] > 185 { light += 1 }
        }
        #expect(marked > 5_000 && missing * 200 < marked && stray * 200 < marked, "\(marked) marked, \(missing) missing, \(stray) stray")
        #expect(dark * 3 > light && light * 3 > dark, "\(dark) black, \(light) white")
    }

    /// Zoomed out, the outline is one traced at screen resolution, its lines still along it.
    @Test(arguments: [1, 2]) func zoomedOutTheLinesFollowTheShape(scale: Int) async throws {
        let path = try Self.detailed(), stage = try stage(path, zoom: 0.25, scale: CGFloat(scale))
        let drawn = try await stage.settled(), box = path.boundingBoxOfPath.applying(stage.toView)
        let width = Int(stage.overlay.bounds.width) * scale
        var outside = 0, inside = 0
        for (index, value) in drawn.enumerated() where value != 128 {
            let point = CGPoint(x: (Double(index % width) + 0.5) / Double(scale), y: (Double(index / width) + 0.5) / Double(scale))
            if box.insetBy(dx: -2, dy: -2).contains(point) { inside += 1 } else { outside += 1 }
        }
        #expect(inside > 1_000 && outside == 0, "\(inside) inside, \(outside) outside")
    }

    /// While the next picture is being made the last one goes along with the view.
    @Test func aPanSlidesTheLinesAtOnce() async throws {
        let path = try Self.detailed(), stage = try stage(path, zoom: 1, scale: 2)
        _ = try await stage.settled()
        for step in [CGSize(width: 30, height: -20), CGSize(width: 170, height: 60)] {
            stage.session.viewport.pan = CGSize(width: stage.session.viewport.pan.width + step.width, height: stage.session.viewport.pan.height + step.height)
            let drawn = try stage.draw().pixels, stroked = try lines(path, stage)
            var missing = 0, marked = 0
            for (ants, line) in zip(drawn, stroked) where line > 250 { marked += 1; if abs(Int(ants) - 128) < 100 { missing += 1 } }
            #expect(marked > 5_000 && missing * 200 < marked, "\(missing) of \(marked) missing after \(step)")
        }
    }

    /// Marquees, lassos and ellipses are drawn as they always were: white, with black dashes over it.
    @Test(arguments: [0.25, 0.5, 1, 2], [1, 2]) func simpleOutlinesAreStrokedAsBefore(zoom: Double, scale: Int) throws {
        let lasso = CGMutablePath()
        lasso.addLines(between: (0..<90).map { let a = Double($0) / 90 * 2 * .pi; return CGPoint(x: 400 + (180 + 40 * sin(a * 7)) * cos(a), y: 300 + 150 * sin(a)) })
        lasso.closeSubpath()
        for path in [CGPath(rect: CGRect(x: 200, y: 150, width: 401, height: 233), transform: nil), lasso,
                     CGPath(ellipseIn: CGRect(x: 210.5, y: 120, width: 444, height: 300), transform: nil)] {
            let stage = try stage(path, zoom: zoom, scale: CGFloat(scale))
            for phase in [0, 3] as [CGFloat] {
                stage.overlay.antsPhase = phase
                let context = try Self.ground(stage.overlay.bounds.size, scale: stage.scale)
                var transform = stage.toView
                let line = try #require(path.copy(using: &transform))
                context.setLineWidth(1)
                context.addPath(line)
                context.setStrokeColor(NSColor.white.cgColor)
                context.strokePath()
                context.addPath(line)
                context.setLineDash(phase: phase, lengths: [4, 4])
                context.setStrokeColor(NSColor.black.cgColor)
                context.strokePath()
                #expect(try stage.draw().pixels == Self.bytes(context))
            }
        }
    }

    /// With nothing selected, or a simple outline, a detailed one's picture is let go.
    @Test func thePictureGoesWithTheSelection() async throws {
        let stage = try stage(try Self.detailed(), zoom: 1, scale: 1)
        _ = try await stage.settled()
        #expect(stage.overlay.antsPicture != nil)
        stage.session.deselect()
        #expect(try stage.draw().pixels.allSatisfy { $0 == 128 })
        #expect(stage.overlay.antsPicture == nil)
    }
}
