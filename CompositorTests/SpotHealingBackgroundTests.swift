import AppKit
import CoreImage
import Testing
@testable import Compositor

/// Spot Healing away from the main thread, from all layers or this one alone: the stroke ends at once and goes on showing
/// until the healing lands, as one undo step, in the layer it was laid on and nowhere else; what lies under the layer is
/// made ahead of time.
@MainActor
struct SpotHealingBackgroundTests {
    private static let width = 260, height = 200
    private static let spots = [CGPoint(x: 70, y: 60), CGPoint(x: 180, y: 130), CGPoint(x: 90, y: 150)]

    private func noise(_ seed: Int, width: Int = Self.width, height: Int = Self.height, fades: Bool = false) throws -> CGContext {
        let context = try BrushRaster.context(width: width, height: height, mask: false)
        let bytes = try #require(context.data).assumingMemoryBound(to: UInt8.self)
        for y in 0..<height { for x in 0..<width {
            let share = fades ? min(1, Double(x) / 60) : 1, at = y * context.bytesPerRow + x * 4
            let tone = 130 + 40 * sin(Double(x + seed * 31) / 11) * cos(Double(y) / 9) + Double((x * 7919 + y * 104729 + seed * 977) % 23)
            bytes[at] = UInt8(tone * share); bytes[at + 1] = UInt8(tone * 0.8 * share); bytes[at + 2] = UInt8(tone * 0.6 * share)
            bytes[at + 3] = UInt8(255 * share)
        } }
        return context
    }

    private func asset(_ context: CGContext, _ name: String) throws -> ImportedImage {
        let image = try #require(context.makeImage())
        return ImportedImage(image: image, thumbnail: image, name: name)
    }

    /// A photo, a patch, what `between` adds and an empty layer to heal on, with a layer over them that isn't to be read.
    /// `own`: the layer to heal on holds a picture, and is healed from that alone.
    private func session(_ between: String = "nothing", held: HeldImage? = nil, own: Bool = false) throws -> EditorSession {
        let session = EditorSession()
        session.createDocument(width: Self.width, height: Self.height)
        session.insert(try asset(try noise(1), "Photo"))
        session.insert(try asset(try noise(2, width: 150, height: 120, fades: true), "Patch"))
        if let kind = ["blur": AdjustmentKind.gaussianBlur, "lens": .lensEffects, "vignette": .vignette, "levels": .levels][between] {
            session.addAdjustment(kind, opensEditor: false)
        }
        session.addBlankLayer()
        let empty = try #require(session.activeLayerID)
        session.insert(try asset(try noise(3, width: 80, height: 80, fades: true), "Above"))
        session.selectLayer(empty)
        session.selectTool(.spotHealing)
        session.spotHealingMode = .proximityMatch
        session.spotHealingSamplesAllLayers = true
        session.brushSettings = BrushSettings(diameter: 24, hardness: 0.7)
        if let held {
            let photo = try #require(session.document?.layers.first?.asset)
            session.document?.layers[0].asset = ImportedImage(image: held.image, thumbnail: photo.thumbnail, name: photo.name)
        }
        if own {
            session.spotHealingSamplesAllLayers = false
            let index = try #require(session.document?.layers.firstIndex { $0.id == empty })
            session.document?.layers[index].asset = try asset(try noise(4), "Own")
        }
        return session
    }

    private func lay(_ session: EditorSession, at spot: CGPoint) {
        session.beginBrush(at: spot)
        session.continueBrush(at: CGPoint(x: spot.x + 9, y: spot.y + 2))
        #expect(session.finishBrushImmediately())
    }

    private func bytes(_ image: CGImage) throws -> [UInt8] {
        let context = try BrushRaster.copy(image)
        return Array(UnsafeBufferPointer(start: try #require(context.data).assumingMemoryBound(to: UInt8.self), count: context.bytesPerRow * context.height))
    }

    /// The layer healed on, drawn over nothing.
    private func layer(_ session: EditorSession) throws -> [UInt8] {
        let context = try BrushRaster.context(width: Self.width, height: Self.height, mask: false)
        if let layer = session.activeLayer, let asset = layer.asset {
            LayerRenderer.draw(asset.image, transform: layer.transform, center: layer.transform.center, in: context)
        }
        return try bytes(try #require(context.makeImage()))
    }

    private func shown(_ session: EditorSession) throws -> [UInt8] {
        try bytes(try SnapshotCompositor.composite(try #require(session.projectSnapshot())))
    }

    /// How much darker the canvas's picture is round `spot` than the document: the mark of a stroke.
    private func mark(_ canvas: CanvasView, at spot: CGPoint) throws -> Int {
        #expect((canvas.window as? CanvasWindow)?.isFollowed == true, "the canvas took another screen's scale")
        let renderer = try #require(GPUCanvasRenderer.shared), shot = try #require(canvas.gpuFrame(size: canvas.bounds.size))
        let upright = shot.transformed(by: CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: 0, ty: canvas.bounds.height))
        let frame = try bytes(try #require(renderer.context.createCGImage(upright, from: canvas.bounds, format: .RGBA8, colorSpace: renderer.space)))
        let document = try shown(canvas.session), at = (Int(spot.y) * Self.width + Int(spot.x)) * 4
        return (0..<3).map { Int(document[at + $0]) - Int(frame[at + $0]) }.max() ?? 0
    }

    private func canvas(_ session: EditorSession) -> (CanvasView, NSWindow) {
        let canvas = CanvasView(session: session)
        canvas.frame = CGRect(x: 0, y: 0, width: Self.width, height: Self.height)
        let window = CanvasWindow(canvas)
        session.viewport.resize(to: canvas.bounds.size, backingScale: 1, documentSize: session.document?.size)
        session.zoom(to: 1)
        canvas.synchronizeDisplay()
        return (canvas, window)
    }

    private func mouse(_ type: NSEvent.EventType, _ canvas: CanvasView, at spot: CGPoint) throws -> NSEvent {
        let point = canvas.session.viewport.viewPoint(from: spot, documentSize: CGSize(width: Self.width, height: Self.height))
        return try #require(NSEvent.mouseEvent(with: type, location: canvas.convert(point, to: nil), modifierFlags: [], timestamp: 0,
            windowNumber: canvas.window?.windowNumber ?? 0, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
    }

    /// Lets go of `held` should the main thread be waiting for it, which then shows in `freed`.
    private func watch(_ held: HeldImage) -> (task: Task<Void, Never>, freed: () -> Bool) {
        nonisolated final class Flag: @unchecked Sendable { let lock = NSLock(); var isSet = false }
        let flag = Flag()
        let task = Task.detached {
            guard (try? await Task.sleep(for: .seconds(20))) != nil else { return }
            flag.lock.withLock { flag.isSet = true }
            held.letGo()
        }
        return (task, { flag.lock.withLock { flag.isSet } })
    }

    /// The stroke ends without the main thread having read a pixel of what it is healed from, and goes on showing with the
    /// project busy; then it lands, as one step, with the same pixels as ever.
    @Test(arguments: ["nothing", "levels", "blur", "lens", "vignette"], [false, true])
    func theCanvasIsFreeWhileItHeals(_ between: String, _ prepared: Bool) async throws {
        let free = try session(between)
        let count = free.history.undoCount
        lay(free, at: Self.spots[0])
        await free.healingLanded()
        #expect(free.brushError == nil && free.history.undoCount == count + 1)

        let held = try HeldImage(try noise(1)), session = try session(between, held: held)
        let watch = watch(held)
        defer { watch.task.cancel(); held.letGo() }
        if prepared { session.prepareHealing() }
        lay(session, at: Self.spots[0])
        #expect(!watch.freed(), "the main thread waited for the picture")
        #expect(session.isProjectBusy && session.brushStroke == nil && session.history.undoCount == count)
        let empty = try #require(session.activeLayer)
        #expect(empty.asset == nil && session.strokeShown(on: empty.id)?.patches.isEmpty == false)
        // Any other edit is refused until then, as during a merge.
        #expect(!session.canEditLayers && !session.canStartProjectOperation)
        held.letGo()
        await session.healingLanded()
        #expect(!session.isProjectBusy && session.brushError == nil && session.strokeShown(on: empty.id) == nil)
        #expect(session.history.undoCount == count + 1 && session.history.undoName == "Spot Healing")
        #expect(try layer(session) == layer(free))
        session.undo()
        #expect(session.activeLayer?.asset == nil)
    }

    /// From this layer alone too: the stroke ends with nothing healed yet, goes on showing, and lands as one step where the
    /// brush went and nowhere else.
    @Test(arguments: SpotHealingMode.allCases) func theCanvasIsFreeWhileThisLayerHeals(_ mode: SpotHealingMode) async throws {
        let session = try session(own: true), count = session.history.undoCount, before = try layer(session), spot = Self.spots[0]
        session.spotHealingMode = mode
        let own = try #require(session.activeLayer)
        // Nothing lands before this lets go of the main thread.
        lay(session, at: spot)
        #expect(session.healing != nil && session.isProjectBusy && session.brushStroke == nil && session.history.undoCount == count)
        #expect(session.activeLayer == own && session.strokeShown(on: own.id)?.patches.isEmpty == false)
        #expect(!session.canEditLayers && !session.canStartProjectOperation)
        await session.healingLanded()
        #expect(!session.isProjectBusy && session.brushError == nil && session.strokeShown(on: own.id) == nil)
        #expect(session.history.undoCount == count + 1 && session.history.undoName == "Spot Healing")
        let after = try layer(session), reach = CGRect(x: spot.x - 14, y: spot.y - 14, width: 37, height: 30)
        var changed = 0, strays = 0
        for at in stride(from: 0, to: before.count, by: 4) where before[at..<at + 4] != after[at..<at + 4] {
            if reach.contains(CGPoint(x: at / 4 % Self.width, y: at / 4 / Self.width)) { changed += 1 } else { strays += 1 }
        }
        #expect(changed > 200 && strays == 0, "\(changed) changed, \(strays) away from the brush")
        session.undo()
        #expect(try layer(session) == before)
    }

    /// Strokes laid while one is being healed show at once, over it, and come out as if each had been waited for.
    @Test(arguments: [false, true]) func strokesLaidMeanwhileWaitTheirTurn(_ own: Bool) async throws {
        let slow = try session("levels", own: own), before = slow.history.undoCount, untouched = try layer(slow)
        for spot in Self.spots { lay(slow, at: spot); await slow.healingLanded() }
        #expect(slow.history.undoCount == before + 3 && slow.brushError == nil)
        let session = try session("levels", own: own), (canvas, window) = canvas(session)
        defer { window.contentView = nil }
        func click(_ spot: CGPoint, letsGo: Bool = true) throws {
            canvas.mouseDown(with: try mouse(.leftMouseDown, canvas, at: spot))
            canvas.mouseDragged(with: try mouse(.leftMouseDragged, canvas, at: CGPoint(x: spot.x + 9, y: spot.y + 2)))
            if letsGo { canvas.mouseUp(with: try mouse(.leftMouseUp, canvas, at: CGPoint(x: spot.x + 9, y: spot.y + 2))) }
        }
        // Nothing lands before this lets go of the main thread.
        try click(Self.spots[0]); try click(Self.spots[1])
        #expect(session.healing?.strokes.count == 2 && session.history.undoCount == before)
        try click(Self.spots[2], letsGo: false)
        for spot in Self.spots { #expect(try mark(canvas, at: spot) > 25, "\(spot)") }
        // The first two land under the third.
        await session.healingLanded()
        canvas.synchronizeDisplay()
        #expect(session.history.undoCount == before + 2 && session.brushStroke != nil && session.brushError == nil)
        for (index, spot) in Self.spots.enumerated() { #expect(try (mark(canvas, at: spot) > 25) == (index == 2), "\(spot)") }
        canvas.mouseUp(with: try mouse(.leftMouseUp, canvas, at: CGPoint(x: Self.spots[2].x + 9, y: Self.spots[2].y + 2)))
        await session.healingLanded()
        canvas.synchronizeDisplay()
        #expect(session.history.undoCount == before + 3 && !session.isProjectBusy)
        #expect(try layer(session) == layer(slow))
        for spot in Self.spots { #expect(try mark(canvas, at: spot) < 12, "\(spot)") }
        for _ in Self.spots { session.undo() }
        #expect(try (session.activeLayer?.asset == nil) != own && layer(session) == untouched && session.history.undoCount == before)
    }

    /// As each lands, those still waiting go on showing, over the layer as it is by then.
    @Test(arguments: [false, true]) func waitingStrokesGoOnShowing(_ own: Bool) async throws {
        let session = try session("levels", own: own), before = session.history.undoCount, (canvas, window) = canvas(session)
        defer { window.contentView = nil }
        for spot in Self.spots { lay(session, at: spot) }
        for landed in 1...2 {
            // The next can't have landed yet: that takes the main thread too, after this has had it.
            while session.history.undoCount < before + landed, session.healing != nil { await Task.yield() }
            #expect(session.healing?.strokes.count == 3 - landed && session.isProjectBusy)
            canvas.synchronizeDisplay()
            for (index, spot) in Self.spots.enumerated() { #expect(try (mark(canvas, at: spot) > 25) == (index >= landed), "\(landed) landed, \(spot)") }
        }
        await session.healingLanded()
    }

    /// Crossing one another, the later stroke heals what the earlier one left.
    @Test(arguments: [false, true]) func strokesOverOneAnother(_ own: Bool) async throws {
        let slow = try session(own: own), quick = try session(own: own), over = [Self.spots[0], CGPoint(x: 80, y: 66)]
        for spot in over { lay(slow, at: spot); await slow.healingLanded() }
        for spot in over { lay(quick, at: spot) }
        await quick.healingLanded()
        #expect(try layer(quick) == layer(slow) && quick.brushError == nil)
        // Turned to the other way of sampling in between: back to This Layer, the empty layer has nothing for the second.
        let turned = try session(own: own), count = turned.history.undoCount
        lay(turned, at: over[0])
        turned.spotHealingSamplesAllLayers = own
        lay(turned, at: Self.spots[1])
        await turned.healingLanded()
        #expect(turned.history.undoCount >= count + 1 && !turned.isProjectBusy && turned.healing == nil && turned.brushError == nil)
    }

    /// Undo and Esc take back the last stroke still to be healed, and it doesn't land after all.
    @Test(arguments: [false, true]) func undoTakesBackAStrokeStillBeingHealed(_ own: Bool) async throws {
        let held = try HeldImage(try noise(1)), session = try session(held: held, own: own), count = session.history.undoCount
        let watch = watch(held)
        defer { watch.task.cancel(); held.letGo() }
        lay(session, at: Self.spots[0])
        lay(session, at: Self.spots[1])
        #expect(session.canUndo && !session.canRedo)
        session.undo()
        #expect(session.healing?.strokes.count == 1 && session.isProjectBusy && session.history.undoCount == count)
        session.undo()
        #expect(session.healing == nil && !session.isProjectBusy && session.history.undoCount == count)
        let empty = try #require(session.activeLayerID)
        #expect(session.strokeShown(on: empty) == nil)
        #expect(!watch.freed())
        held.letGo()
        // Laid again right away, only the new one lands.
        lay(session, at: Self.spots[2])
        await session.healingLanded()
        try await Task.sleep(for: .milliseconds(200))
        #expect(session.history.undoCount == count + 1 && session.brushError == nil)
        let only = try self.session(own: own)
        lay(only, at: Self.spots[2])
        await only.healingLanded()
        #expect(try layer(session) == layer(only))
        // Esc, on the canvas.
        let (canvas, window) = canvas(session)
        defer { window.contentView = nil }
        lay(session, at: Self.spots[0])
        canvas.keyDown(with: try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0,
            context: nil, characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53)))
        #expect(session.healing == nil && !session.isProjectBusy && session.history.undoCount == count + 1)
    }

    /// An open Layer Effects panel goes on working while its layer is healed: a slider, OK and Cancel there lose neither the
    /// stroke nor what the panel does.
    @Test(arguments: ["changed", "ok", "cancel", "cancelAfter"], [false, true])
    func theEffectsPanelIsUsedMeanwhile(_ how: String, _ own: Bool) async throws {
        let session = try session(own: true), before = try layer(session)
        session.spotHealingSamplesAllLayers = !own
        session.addEffect(.stroke)
        session.changeEffects { $0.stroke?.size = 3 }
        session.finishEffectsEditing(commit: true)
        session.addEffect(.stroke)
        let count = session.history.undoCount
        lay(session, at: Self.spots[0])
        #expect(session.isProjectBusy && session.healing != nil)
        session.changeEffects { $0.stroke?.size = 9 }
        if how == "ok" || how == "cancel" { session.finishEffectsEditing(commit: how == "ok") }
        await session.healingLanded()
        #expect(session.brushError == nil && session.history.undoCount == count + (how == "ok" ? 2 : 1))
        let healed = try layer(session)
        #expect(healed != before)
        #expect(session.activeLayer?.effects?.stroke?.size == (how == "cancel" ? 3 : 9))
        if how == "cancelAfter" { session.finishEffectsEditing(commit: false) }
        if how.hasPrefix("cancel") { #expect(session.activeLayer?.effects?.stroke?.size == 3 && session.history.undoCount == count + 1) }
        #expect(try layer(session) == healed)
        session.undo()
        #expect(try layer(session) == before)
        #expect(session.activeLayer?.effects?.stroke?.size == (how == "changed" || how == "ok" ? 9 : 3))
    }

    /// Whatever became of the document meanwhile, nothing is healed that has changed, and the project is free again.
    @Test(arguments: ["moved", "under", "deleted", "closed", "replaced", "canvas"], [false, true])
    func theDocumentChangesMeanwhile(_ how: String, _ own: Bool) async throws {
        let held = try HeldImage(try noise(1)), session = try session("levels", held: held, own: own)
        let watch = watch(held)
        defer { watch.task.cancel(); held.letGo() }
        lay(session, at: Self.spots[0])
        lay(session, at: Self.spots[1])
        let index = try #require(session.document?.layers.firstIndex { $0.id == session.activeLayerID })
        switch how {
        case "moved": session.document?.layers[index].transform.origin.x += 40
        case "under": session.document?.layers[1].opacity = 0.3
        case "deleted": session.document?.layers.remove(at: index)
        case "closed": session.clearProject()
        case "canvas": session.document = session.document.map { CanvasDocument(id: $0.id, width: $0.width + 40, height: $0.height, layers: $0.layers) }
        default: session.clearProject(); session.createDocument(width: 90, height: 80, emptyLayer: true)
        }
        let document = session.document, count = session.history.undoCount
        #expect(!watch.freed())
        held.letGo()
        await session.healingLanded()
        #expect(session.healing == nil && !session.isProjectBusy && session.brushStroke == nil)
        if own, how == "under" {
            // Healed from this layer alone, what lies under it makes no difference.
            #expect(session.brushError == nil && session.history.undoCount == count + 2)
            return
        }
        #expect(session.document == document && session.history.undoCount == count)
        #expect((session.brushError == nil) == (how == "closed" || how == "replaced"))
    }

    /// A picture that can't be made says so, and the next stroke, once it can, heals.
    @Test func aFailureLeavesTheProjectFree() async throws {
        let session = try session(), count = session.history.undoCount
        session.document?.layers[0].maskSourceID = UUID()
        lay(session, at: Self.spots[0])
        lay(session, at: Self.spots[1])
        await session.healingLanded()
        #expect(session.brushError != nil && session.history.undoCount == count && !session.isProjectBusy && session.healing == nil)
        #expect(session.activeLayer?.asset == nil)
        session.brushError = nil
        session.document?.layers[0].maskSourceID = nil
        lay(session, at: Self.spots[0])
        await session.healingLanded()
        #expect(session.brushError == nil && session.history.undoCount == count + 1)
    }

    /// The pointer over the canvas has what lies under the layer made, once: it stays right as strokes land and as the
    /// layers above change, and is made anew for a layer under it, or for another layer to heal on.
    @Test func whatLiesUnderIsMadeAheadAndKept() async throws {
        let session = try session("levels"), (canvas, window) = canvas(session)
        defer { window.contentView = nil; NSCursor.setHiddenUntilMouseMoves(false); NSCursor.arrow.set() }
        func hover() throws { for x in 0..<4 { canvas.mouseMoved(with: try mouse(.mouseMoved, canvas, at: CGPoint(x: 40 + x * 9, y: 50))) } }
        func under() throws -> ShownComposite.Work {
            let id = try #require(session.activeLayerID), parts = try #require(session.document?.layersToHeal(on: id))
            return session.underHealing.work(of: try #require(session.shownSnapshot(of: parts.under)))
        }
        #expect(session.underHealing.state == 0)
        try hover()
        #expect(session.underHealing.state == 1)
        let work = try under()
        await Task.detached { work.finish() }.value
        let whole = try #require(work.image)
        var below = try #require(session.document)
        below.layers.removeLast(2)
        let expected = try #require(session.shownSnapshot(of: below.layers))
        #expect(try bytes(whole) == bytes(try SnapshotCompositor.composite(expected)))
        // Strokes landing, and a layer above changing, leave it as it is.
        for spot in Self.spots { lay(session, at: spot); await session.healingLanded() }
        session.document?.layers[4].opacity = 0.5
        try hover()
        #expect(try session.underHealing.state == 1 && under() === work)
        session.document?.layers[1].opacity = 0.5
        try hover()
        #expect(session.underHealing.state == 2)
        session.selectLayer(session.document?.layers[1].id)
        try hover()
        #expect(session.underHealing.state == 3)
        // This Layer, or another tool, doesn't need it.
        session.spotHealingSamplesAllLayers = false
        try hover()
        #expect(!session.underHealing.isKept)
    }

    /// Parted anywhere `layersToHeal` parts them, the layers drawn in two goes are the picture drawn in one.
    @Test(arguments: ["plain", "clipped", "blur clipped", "linked", "folder", "blur", "lens", "nothing under"], [false, true])
    func theLayersComeOutTheSameInTwoGoes(_ how: String, _ sixteenBit: Bool) async throws {
        let session = try session(how == "blur" || how == "lens" ? how : "levels")
        let ids = try #require(session.document?.layers.map(\.id)), own = try #require(session.activeLayerID)
        func set(_ id: UUID, _ change: (inout ImageLayer) -> Void) throws {
            var layer = try #require(session.document?.layers.first { $0.id == id })
            change(&layer)
            let index = try #require(session.document?.layers.firstIndex { $0.id == id })
            session.document?.layers[index] = layer
        }
        let filled = try asset(try noise(4, fades: true), "Filled")
        try set(own) { $0.asset = filled; $0.opacity = 0.7 }
        try set(ids[1]) { $0.transform = LayerTransform(origin: CGPoint(x: 31.3, y: 22.7), size: CGSize(width: 201.4, height: 140.2), rotation: 9) }
        switch how {
        case "clipped", "blur clipped":
            if how == "blur clipped" { try set(ids[2]) { $0.adjustment = LayerAdjustment(kind: .gaussianBlur) } }
            for id in ids[2...3] { try set(id) { $0.maskSourceID = ids[1] } }
        case "linked": try set(ids[1]) { $0.maskSourceID = own }
        case "folder":
            session.groupSelectedLayers()
            let folder = try #require(session.document?.layers.first { $0.isGroup }), mask = try BrushRaster.context(width: 50, height: 40, mask: true)
            mask.setFillColor(gray: 0.6, alpha: 1); mask.fill(CGRect(x: 0, y: 0, width: 50, height: 25))
            let made = LayerMask(asset: try LayerMask.asset(from: try #require(mask.makeImage())))
            try set(folder.id) { $0.opacity = 0.8; $0.mask = made; $0.transform = LayerTransform(origin: .zero, size: CGSize(width: 260, height: 200)) }
        case "nothing under": session.selectLayer(ids[0])
        default: break
        }
        let active = try #require(session.activeLayer?.isGroup == true ? own : session.activeLayerID)
        let document = try #require(session.document), parts = try #require(document.layersToHeal(on: active))
        // Clipped to the patch, or the patch drawn through it, the layer is parted under the patch.
        let kept = ["clipped": 1, "blur clipped": 1, "linked": 1, "nothing under": 0, "blur": 2, "lens": 3][how] ?? 3
        #expect(parts.under.filter { !$0.isGroup }.count == kept)
        #expect((parts.margin == nil) == (how == "lens"))
        #expect(!parts.under.contains { $0.adjustment?.kind == .gaussianBlur })
        let through = try #require(document.layers(through: [active])), all = try #require(session.shownSnapshot(of: through))
        let over = try #require(session.shownSnapshot(of: parts.over)), under = try #require(session.shownSnapshot(of: parts.under))
        let below = parts.under.isEmpty ? nil : try SnapshotCompositor.composite(under, sixteenBit: sixteenBit)
        let region = CGRect(x: 23, y: 17, width: 190, height: 151)
        for part in [nil, parts.margin == 0 ? region : nil] {
            let whole = try SnapshotCompositor.composite(all, region: part, sixteenBit: sixteenBit)
            let two = try SnapshotCompositor.composite(over, region: part, sixteenBit: sixteenBit, over: part.map { below?.cropping(to: $0) } ?? below)
            let a = try sixteenBit ? DeepLayer.canonical(whole) : BrushRaster.copy(whole), b = try sixteenBit ? DeepLayer.canonical(two) : BrushRaster.copy(two)
            #expect(memcmp(try #require(a.data), try #require(b.data), a.bytesPerRow * a.height) == 0, "\(how)")
        }
    }

    /// Under a Vignette, the picture healed from is as dark as the canvas shows it there, not as a picture framed by the
    /// stroke's surroundings would be.
    @Test func aVignetteFramesTheCanvas() async throws {
        // Wide enough for a stroke's surroundings to be a small part of it.
        let width = 900, height = 700, session = EditorSession()
        session.createDocument(width: width, height: height)
        session.insert(try asset(try noise(1, width: width, height: height), "Photo"))
        session.addAdjustment(.vignette, opensEditor: false)
        session.addBlankLayer()
        let index = try #require(session.document?.layers.firstIndex { $0.adjustment?.kind == .vignette })
        session.document?.layers[index].adjustment?.filterLayer.vignette = { var strong = VignetteLayerSettings(); strong.amount = 90; return strong }()
        // The same picture in one layer, with nothing to frame.
        let flat = EditorSession(), image = try SnapshotCompositor.composite(try #require(session.projectSnapshot()))
        flat.createDocument(width: width, height: height)
        flat.insert(ImportedImage(image: image, thumbnail: image, name: "Flat"))
        for one in [session, flat] {
            one.selectTool(.spotHealing)
            one.spotHealingMode = .proximityMatch
            one.spotHealingSamplesAllLayers = true
            one.brushSettings = BrushSettings(diameter: 24, hardness: 0.7)
        }
        for corner in [CGPoint(x: 34, y: 32), CGPoint(x: 852, y: 652), CGPoint(x: 450, y: 60)] {
            for one in [session, flat] { lay(one, at: corner); await one.healingLanded(); #expect(one.brushError == nil) }
            let off = zip(try shown(session), try shown(flat)).map { abs(Int($0) - Int($1)) }.max() ?? 999
            #expect(off <= 2, "\(corner): \(off)")
        }
    }

    /// Closing the window, and a save, wait for the stroke rather than leave it out.
    @Test(arguments: [false, true]) func closingAndSavingWaitForIt(_ own: Bool) async throws {
        let ready = try session("levels", own: own), workspace = ProjectWorkspace(), session = workspace.current.session
        session.document = ready.document
        session.activeLayerID = ready.activeLayerID
        session.selectTool(.spotHealing)
        session.spotHealingSamplesAllLayers = !own
        session.brushSettings = ready.brushSettings
        let count = session.history.undoCount
        lay(session, at: Self.spots[0])
        #expect(session.healing != nil && session.history.undoCount == count)
        await workspace.settlePendingEdits()
        #expect(session.healing == nil && session.history.undoCount == count + 1 && workspace.canSwitch)

        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("healing-\(UUID())")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("a.comp")
        try await ProjectStore.shared.save(try #require(session.projectSnapshot()), to: url, quickLook: nil)
        session.projectURL = url
        lay(session, at: Self.spots[1])
        #expect(await workspace.current.controller.save())
        let saved = try await ProjectStore.shared.load(from: url), id = try #require(session.activeLayerID)
        let written = try #require(saved.images[id]?.image)
        #expect(try bytes(written) == bytes(try #require(session.activeLayer?.asset?.image)) && session.history.undoCount == count + 2)
        await workspace.current.controller.finishWriting()
    }
}
