import AppKit
import Testing
@testable import Compositor

/// Documents put together at random, the same ones each time: photos, Camera Raw and Liquify layers in folders, clipped,
/// behind masks, in blend modes. Settled, the canvas shows each as it's exported, on either kind of screen.
@Suite(.enabled(if: GPUCanvasRenderer.shared != nil))
@MainActor struct CameraRawRandomTests {
    private typealias Made = CameraRawLayerRenderingTests

    private struct Dice: RandomNumberGenerator {
        var state: UInt64
        mutating func next() -> UInt64 {
            state &+= 0x9E37_79B9_7F4A_7C15
            var value = state
            value = (value ^ (value >> 30)) &* 0xBF58_476D_1CE4_E5B9
            value = (value ^ (value >> 27)) &* 0x94D0_49BB_1331_11EB
            return value ^ (value >> 31)
        }
    }

    /// The document of `seed`, and what is in it.
    private func made(_ seed: UInt64, _ depth: Made.Depth) throws -> (session: EditorSession, says: String) {
        var dice = Dice(state: seed), says: [String] = []
        // In an HDR document only a photo that covers the page: compared at 8 bits, light brighter than white would be cut
        // to its coverage where it's see-through.
        let isSoft = Bool.random(using: &dice) && depth != .hdr
        let session = try Made.session(depth, isSoft ? try Made.picture(soft: true) : nil)
        for _ in 0..<Int.random(in: 2...4, using: &dice) {
            // An HDR document's export blends an adjustment at 8 bits, with nothing brighter than white: there only Normal.
            let picked = [LayerBlendMode.normal, .normal, .multiply, .screen, .softLight].randomElement(using: &dice)!
            let mode = depth == .hdr ? .normal : picked
            let opacity = [1, 1, 0.6].randomElement(using: &dice)!, isMasked = Int.random(in: 0..<3, using: &dice) == 0
            let isClipped = Bool.random(using: &dice), grade = Int.random(in: 0..<Made.grades.count, using: &dice)
            switch Int.random(in: 0..<4, using: &dice) {
            case 0:
                session.insert(Made.imported(try Made.picture(260, 200, soft: Bool.random(using: &dice)), "Patch"))
                let place = CGPoint(x: Int.random(in: -90...300, using: &dice), y: Int.random(in: -60...200, using: &dice))
                try Made.change(session) { $0.transform.origin = place }
                says.append("patch at \(place)")
            case 1:
                session.addAdjustment(.liquify, opensEditor: false)
                let size = try #require(session.document?.size), push = Float.random(in: -25...25, using: &dice)
                let middle = CGPoint(x: CGFloat.random(in: 0...size.width, using: &dice), y: CGFloat.random(in: 0...size.height, using: &dice))
                try Made.change(session) { layer in
                    var settings = LiquifyLayerSettings(canvas: size)
                    let across = size.width / CGFloat(settings.columns)
                    var moves = [Float](repeating: 0, count: settings.columns * settings.rows * 2)
                    for index in 0..<settings.columns * settings.rows {
                        let x = CGFloat(index % settings.columns) * across, y = CGFloat(index / settings.columns) * across
                        let far = Float(hypot(x - middle.x, y - middle.y) / 80)
                        guard far < 1 else { continue }
                        moves[index * 2] = push * (1 - far * far) * (1 - far * far)
                    }
                    settings.setBrush(LiquifyField(columns: settings.columns, rows: settings.rows, values: moves))
                    layer.adjustment?.liquifySettings = settings
                }
                if isClipped, let id = session.activeLayerID { session.toggleClippingMask(id) }
                says.append("liquify by \(push)")
            default:
                let id = try Made.addRaw(Made.grades[grade].raw, to: session, seed: UInt32(grade + 3))
                if isClipped { session.toggleClippingMask(id) }
                says.append(Made.grades[grade].name)
            }
            try Made.change(session) {
                $0.blendMode = mode
                $0.opacity = opacity
                if isMasked { $0.mask = try Made.mask(Made.width, Made.height) }
            }
            says[says.count - 1] += " \(mode.rawValue) \(opacity)\(isMasked ? " masked" : "")\(session.activeLayer?.maskSourceID == nil ? "" : " clipped")"
            if session.activeLayer?.maskSourceID == nil, Int.random(in: 0..<4, using: &dice) == 0 {
                session.groupSelectedLayers()
                says[says.count - 1] += " in a folder"
            }
        }
        return (session, says.joined(separator: ", "))
    }

    private func shot(_ session: EditorSession, scale: CGFloat) async throws -> CGImage {
        session.selectLayer(nil)
        let canvas = CanvasView(session: session)
        canvas.frame = CGRect(x: 0, y: 0, width: Made.width, height: Made.height)
        let window = CanvasWindow(canvas, scale: scale)
        defer { withExtendedLifetime(window) {} }
        session.viewport.resize(to: canvas.bounds.size, backingScale: scale, documentSize: session.document?.size)
        session.zoom(to: 1)
        canvas.synchronizeDisplay()
        let renderer = try #require(GPUCanvasRenderer.shared)
        let size = CGSize(width: canvas.bounds.width * scale, height: canvas.bounds.height * scale)
        var frame = try #require(canvas.gpuFrame(size: size))
        for _ in 0..<600 where !canvas.adjustmentsSettled {
            renderer.endFrame()
            try await Task.sleep(for: .milliseconds(10))
            frame = try #require(canvas.gpuFrame(size: size))
        }
        #expect(canvas.adjustmentsSettled)
        // The page's very edge is drawn half over what's round it.
        let inside = try session.viewport.documentRect(#require(session.document?.size)).applying(CGAffineTransform(scaleX: scale, y: scale))
            .intersection(CGRect(origin: .zero, size: size)).insetBy(dx: 2 * scale, dy: 2 * scale)
        let image = try #require(renderer.context.createCGImage(frame, from: inside, format: .RGBA8, colorSpace: renderer.space))
        renderer.endFrame()
        return image
    }

    @Test(arguments: UInt64(1)...9) func aRandomDocumentIsShownAsItIsExported(seed: UInt64) async throws {
        let depth = CameraRawLayerRenderingTests.Depth.allCases[Int(seed) % 3]
        let (session, says) = try made(seed, depth)
        let merged = EditorSession()
        merged.createDocument(width: Made.width, height: Made.height)
        merged.insert(Made.imported(try #require(try BrushRaster.copy(try Made.composite(session, depth)).makeImage()), "Merged"))
        for scale in [CGFloat(1), 2] {
            let apart = try Made.apart(try await shot(session, scale: scale), try await shot(merged, scale: scale))
            #expect(apart.worst <= 4, "seed \(seed), \(depth), at \(scale): worst \(apart.worst), mean \(apart.mean); \(says)")
        }
    }
}
