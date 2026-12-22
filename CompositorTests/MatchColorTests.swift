import AppKit
import Testing
@testable import Compositor

/// Image › Match Color: the measure, the table it makes, and the Color Lookup layer it leaves.
@MainActor struct MatchColorTests {
    typealias Color = SIMD3<Double>

    /// A picture of blocks of `colors` (sRGB, 0–1), each shaded from a third of its light to all of it.
    private func picture(_ colors: [Color], side: Int = 96, alpha: (Int, Int) -> Double = { _, _ in 1 }) throws -> CGImage {
        let context = try BrushRaster.context(width: side, height: side, mask: false)
        let data = try #require(context.data).assumingMemoryBound(to: UInt8.self)
        for y in 0..<side {
            for x in 0..<side {
                let color = colors[x * colors.count / side], light = 0.33 + 0.67 * Double(y) / Double(side - 1), a = alpha(x, y)
                let o = y * context.bytesPerRow + x * 4
                for c in 0..<3 { data[o + c] = UInt8((min(1, color[c] * light) * a * 255).rounded()) }
                data[o + 3] = UInt8((a * 255).rounded())
            }
        }
        return try #require(context.makeImage())
    }

    /// Grays, a skin tone, a leaf and a sky, in daylight.
    private let daylight: [Color] = [Color(0.5, 0.5, 0.5), Color(0.92, 0.92, 0.92), Color(0.88, 0.67, 0.55), Color(0.35, 0.55, 0.27), Color(0.45, 0.62, 0.85)]
    private static let warm = Color(1, 0.78, 0.5), cold = Color(0.6, 0.8, 1)
    private func lit(_ colors: [Color], by light: Color) -> [Color] { colors.map { $0 * light } }

    private func references() throws -> [(name: String, image: CGImage)] {
        [("warm", try picture(lit(daylight, by: Self.warm))), ("cold", try picture(lit(daylight, by: Self.cold))),
         ("dark", try picture(lit(daylight, by: Color(0.2, 0.22, 0.3)))),
         ("colorful", try picture([Color(0.9, 0.05, 0.1), Color(0.95, 0.1, 0.7), Color(0.1, 0.2, 0.95), Color(0.02, 0.02, 0.03)]))]
    }

    private func lab(_ color: Color) -> Color {
        ColorLook.oklab(Color(ColorLook.linear(color.x), ColorLook.linear(color.y), ColorLook.linear(color.z)))
    }
    private func chroma(_ lab: Color) -> Double { (lab.y * lab.y + lab.z * lab.z).squareRoot() }

    @Test func everyMatchIsGentle() throws {
        let own = try #require(try MatchColor.measure(picture(daylight)))
        for (name, image) in try references() {
            for skin in [0.0, 60, 100] {
                let theirs = try #require(try MatchColor.measure(image))
                let table = try #require(MatchColor.table(from: own, to: theirs, tuning: MatchColor.Tuning(skinProtection: skin)))
                let n = ColorLook.dimension
                // Grays only get lighter from black to white, and no two neighbors fall together (posterizing).
                var last = lab(ColorLook.sample(table, Color(0, 0, 0))).x
                #expect(last < 0.09, "\(name): black at \(last)")
                for i in 1..<n {
                    let gray = Double(i) / Double(n - 1), light = lab(ColorLook.sample(table, Color(gray, gray, gray))).x
                    #expect(light - last > 0.003, "\(name): gray \(i) of \(n)")
                    last = light
                }
                // Hair stays apart from black: a dark gray isn't crushed into it.
                #expect(lab(ColorLook.sample(table, Color(0.2, 0.2, 0.2))).x > 0.12, "\(name)")
                var steepest: Float = 0
                for b in 0..<n { for g in 0..<n { for r in 0..<(n - 1) {
                    let o = ((b * n + g) * n + r) * 3
                    for c in 0..<3 { steepest = max(steepest, abs(table.values[o + 3 + c] - table.values[o + c])) }
                } } }
                #expect(steepest < 0.2, "\(name): \(steepest)")
            }
        }
    }

    /// Something vivid in the reference isn't the light on it: with gray beside it to tell by, grays stay gray.
    @Test func oneStrongColorLeavesGraysAlone() throws {
        let own = try #require(try MatchColor.measure(picture(daylight)))
        let wall = try picture([Color(0.85, 0.08, 0.08), Color(0.85, 0.08, 0.08), Color(0.85, 0.08, 0.08), Color(0.7, 0.7, 0.7)])
        let theirs = try #require(try MatchColor.measure(wall))
        let table = try #require(MatchColor.table(from: own, to: theirs))
        for gray in [0.2, 0.4, 0.6, 0.8] {
            #expect(chroma(lab(ColorLook.sample(table, Color(gray, gray, gray)))) < 0.012, "gray \(gray)")
        }
    }

    @Test func aPictureMatchedToItselfStaysAsItIs() throws {
        let own = try #require(try MatchColor.measure(picture(daylight)))
        let table = try #require(MatchColor.table(from: own, to: own))
        for color in daylight + [Color(0, 0, 0), Color(1, 1, 1)] {
            let out = ColorLook.sample(table, color)
            for c in 0..<3 { #expect(abs(out[c] - color[c]) < 0.012, "\(color): \(out)") }
        }
    }

    /// The same things in another light, as in a set of photos: the match takes most of the difference away.
    @Test func aSetOfPhotosComesTogether() throws {
        for light in [Self.warm, Self.cold] {
            let mine = lit(daylight, by: light)
            let own = try #require(try MatchColor.measure(picture(mine))), theirs = try #require(try MatchColor.measure(picture(daylight)))
            let table = try #require(MatchColor.table(from: own, to: theirs, tuning: MatchColor.Tuning(skinProtection: 0)))
            func difference(_ a: Color, _ b: Color) -> Double { let d = lab(a) - lab(b); return (d * d).sum().squareRoot() }
            var before = 0.0, after = 0.0
            for (color, wanted) in zip(mine, daylight) {
                before += difference(color, wanted)
                after += difference(ColorLook.sample(table, color), wanted)
            }
            #expect(after < before * 0.6, "\(before) → \(after)")
        }
    }

    /// Skin stays skin at the default, whatever the reference: its hue between red and yellow, and no gray.
    @Test func skinStaysSkin() throws {
        let own = try #require(try MatchColor.measure(picture(daylight), hasPerson: true))
        for (name, image) in try references() {
            let theirs = try #require(try MatchColor.measure(image))
            let kept = try #require(MatchColor.table(from: own, to: theirs))
            for skin in [Color(0.88, 0.67, 0.55), Color(0.95, 0.82, 0.76), Color(0.5, 0.33, 0.25)] {
                let out = lab(ColorLook.sample(kept, skin)), hue = atan2(out.z, out.y) * 180 / .pi
                #expect(hue > 5 && hue < 85, "\(name) \(skin): \(hue)°")
                #expect(chroma(out) > chroma(lab(skin)) * 0.35, "\(name) \(skin)")
            }
        }
    }

    @Test func onlyWhatShowsIsMeasured() throws {
        let red = Color(0.8, 0.1, 0.1), gray = Color(0.5, 0.5, 0.5)
        let whole = try #require(try MatchColor.measure(picture([gray])))
        // The red half transparent, or behind a mask.
        let cut = try #require(try MatchColor.measure(picture([gray, red]) { x, _ in x < 47 ? 1 : 0 }))
        let mask = try BrushRaster.context(width: 96, height: 96, mask: true)
        mask.setFillColor(gray: 0, alpha: 1); mask.fill(CGRect(x: 0, y: 0, width: 96, height: 96))
        mask.setFillColor(gray: 1, alpha: 1); mask.fill(CGRect(x: 0, y: 0, width: 47, height: 96))
        let half = try #require(mask.makeImage())
        let masked = try #require(try MatchColor.measure(picture([gray, red]), coverage: [half]))
        for measure in [cut, masked] {
            #expect(zip(measure.lightness, whole.lightness).allSatisfy { abs($0 - $1) < 0.01 })
            #expect(measure.spread.x < 1e-4 && measure.spread.y < 1e-4)
        }
        #expect(try MatchColor.measure(picture([gray]) { _, _ in 0 }) == nil)
    }

    // MARK: In a document

    private func asset(_ image: CGImage, _ name: String) -> ImportedImage { ImportedImage(image: image, thumbnail: image, name: name) }

    /// A warm backdrop under a cool, half-transparent subject, the subject active.
    private func scene() throws -> (session: EditorSession, backdrop: UUID, subject: UUID) {
        let session = EditorSession()
        session.createDocument(width: 96, height: 96)
        session.insert(asset(try picture(lit(daylight, by: Self.warm)), "Backdrop"))
        let backdrop = try #require(session.activeLayerID)
        session.insert(asset(try picture(lit(daylight, by: Self.cold)) { x, _ in x < 48 ? 1 : 0 }, "Subject"))
        return (session, backdrop, try #require(session.activeLayerID))
    }

    private func settled(_ session: EditorSession, _ edit: MatchColorEdit) async {
        for _ in 0..<2000 {
            if edit.table != nil && !edit.isMeasuring || edit.problem != nil { return }
            try? await Task.sleep(for: .milliseconds(5))
        }
    }

    private func opened(_ session: EditorSession, projects: [MatchColorEdit.Project] = []) async throws -> MatchColorEdit {
        session.beginMatchColor(projects: projects)
        guard case .matchColor(let edit) = session.panelEdit else { throw ExportError.render }
        await settled(session, edit)
        return edit
    }

    /// The canvas's color at a point, 0–1.
    private func color(_ session: EditorSession, _ x: Int, _ y: Int) throws -> Color {
        let snapshot = try #require(session.projectSnapshot())
        let image = try SnapshotCompositor.composite(snapshot)
        let context = try BrushRaster.context(width: image.width, height: image.height, mask: false)
        BrushRaster.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height), mask: false, context: context)
        let data = try #require(context.data).assumingMemoryBound(to: UInt8.self), o = y * context.bytesPerRow + x * 4
        return Color(Double(data[o]), Double(data[o + 1]), Double(data[o + 2])) / 255
    }

    @Test func aMatchIsAClippedColorLookupLayerInOneStep() async throws {
        let (session, _, subject) = try scene()
        let steps = session.history.undoCount
        let grayBefore = try color(session, 5, 90), backdropBefore = try color(session, 60, 60)
        let edit = try await opened(session)
        try checkOneStep(session, edit, subject: subject, steps: steps, grayBefore: grayBefore, backdropBefore: backdropBefore)
    }

    private func checkOneStep(_ session: EditorSession, _ edit: MatchColorEdit, subject: UUID, steps: Int, grayBefore: SIMD3<Double>, backdropBefore: SIMD3<Double>) throws {
        #expect(edit.reference == .beneath && !session.canEditLayers && !session.canUndo && !session.canStartProjectOperation)
        // Live: already there while the panel is open.
        #expect(session.document?.layers.count == 3)
        session.commitMatchColor()
        #expect(session.panelEdit == nil && session.canEditLayers)
        #expect(session.history.undoCount == steps + 1 && session.history.undoName == "Match Color")
        let layers = try #require(session.document?.layers)
        let index = try #require(layers.firstIndex { $0.id == subject })
        let made = layers[index + 1]
        #expect(made.maskSourceID == subject && made.adjustment?.kind == .colorLookup && MatchColor.made(made))
        #expect(session.activeLayerID == made.id)
        // The subject's gray took on the backdrop's warmth, and the backdrop kept its own color.
        let gray = lab(try color(session, 5, 90))
        #expect(gray.z > lab(grayBefore).z + 0.02)
        let backdrop = try color(session, 60, 60)
        #expect(backdrop == backdropBefore)
        session.undo()
        #expect(session.document?.layers.count == 2)
    }

    @Test func cancelLeavesNothing() async throws {
        let (session, _, subject) = try scene()
        let before = session.document, steps = session.history.undoCount
        _ = try await opened(session)
        session.cancelPanelEdit()
        #expect(session.document == before && session.activeLayerID == subject && session.panelEdit == nil)
        #expect(session.history.undoCount == steps && session.canEditLayers)
    }

    /// Again on a layer matched before: its Color Lookup layer changes rather than a second going on top.
    @Test func matchingAgainChangesTheSameLayer() async throws {
        let (session, backdrop, subject) = try scene()
        _ = try await opened(session)
        session.commitMatchColor()
        let first = try #require(session.document?.layers.first { MatchColor.made($0) })
        #expect(session.activeLayerID == first.id)
        let edit = try await opened(session)
        #expect(edit.layerID == subject)
        edit.showsPreview = false
        session.updateMatchColor()
        #expect(session.document?.layers.first { $0.id == first.id }?.isVisible == false)
        session.chooseMatchColorReference(.layer(backdrop))
        await settled(session, edit)
        edit.tuning.brightness = 40
        edit.amount = 70
        session.updateMatchColor()
        // Without waiting for the last move of a slider: OK takes it in.
        session.commitMatchColor()
        let made = try #require(session.document?.layers.filter { MatchColor.made($0) })
        #expect(made.count == 1 && made[0].id == first.id && made[0].isVisible)
        #expect(made[0].adjustment?.colorLook.amount == 70)
        #expect(made[0].adjustment?.colorLook.table != first.adjustment?.colorLook.table)
    }

    /// A hidden layer, a layer in a folder and a picture file all serve as the reference.
    @Test func anyPictureServesAsTheReference() async throws {
        let (session, backdrop, _) = try scene()
        let expected = try #require(try MatchColor.measure(picture(lit(daylight, by: Self.warm))))
        let source = try #require(session.document?.layers.first { $0.id == session.activeLayerID }?.asset?.image)
        let own = try #require(try MatchColor.measure(source))
        let wanted = try #require(MatchColor.table(from: own, to: expected))
        func close(_ table: ColorLookTable?) -> Bool {
            guard let table else { return false }
            return zip(table.values, wanted.values).allSatisfy { abs($0 - $1) < 0.02 }
        }
        session.toggleLayerVisibility(backdrop)
        let edit = try await opened(session)
        #expect(!edit.hasBeneath && edit.problem != nil && !edit.canFinish)
        session.chooseMatchColorReference(.layer(backdrop))
        await settled(session, edit)
        #expect(close(edit.table))
        // The hidden layer itself stays hidden.
        #expect(session.document?.layers.first { $0.id == backdrop }?.isVisible == false)
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("Match-\(UUID()).png")
        defer { try? FileManager.default.removeItem(at: url) }
        let destination = try #require(CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil))
        CGImageDestinationAddImage(destination, try picture(lit(daylight, by: Self.warm)), nil)
        #expect(CGImageDestinationFinalize(destination))
        session.chooseMatchColorReference(.file(url))
        while edit.isMeasuring { try await Task.sleep(for: .milliseconds(5)) }
        await settled(session, edit)
        #expect(close(edit.table) && edit.file == url)
        // One that can't be read says so, and leaves the layers as they were.
        session.chooseMatchColorReference(.file(url.appendingPathExtension("gone")))
        while edit.isMeasuring { try await Task.sleep(for: .milliseconds(5)) }
        #expect(edit.problem != nil && !edit.canFinish && session.document?.layers.count == 2)
        session.cancelPanelEdit()
    }

    /// The color of the photo in one tab given to another's, then the finished layer copied to a third.
    @Test func aMatchGoesBetweenProjects() async throws {
        let workspace = ProjectWorkspace()
        let reference = workspace.current
        reference.session.createDocument(width: 96, height: 96)
        reference.session.insert(asset(try picture(lit(daylight, by: Self.warm)), "Reference"))
        let mine = workspace.addTab()
        mine.session.createDocument(width: 96, height: 96)
        mine.session.insert(asset(try picture(lit(daylight, by: Self.cold)), "Mine"))
        let projects = workspace.matchColorProjects(besides: mine.session)
        #expect(projects.map(\.id) == [reference.id])
        let edit = try await opened(mine.session, projects: projects)
        #expect(edit.reference == .project(reference.id))
        mine.session.commitMatchColor()
        let made = try #require(mine.session.activeLayer)
        #expect(MatchColor.made(made))
        let third = workspace.addTab()
        third.session.createDocument(width: 96, height: 96)
        third.session.insert(asset(try picture(lit(daylight, by: Self.cold)), "Third"))
        workspace.select(mine.id)
        await workspace.copyLayers([made.id], into: third.id)
        let copy = try #require(third.session.document?.layers.first { $0.adjustment != nil })
        #expect(copy.adjustment?.colorLook.table == made.adjustment?.colorLook.table)
        #expect(try color(third.session, 5, 60) == color(mine.session, 5, 60))
    }

    @Test func aMatchSurvivesSavingAndStaysTheSameLayer() async throws {
        let (session, _, _) = try scene()
        _ = try await opened(session)
        session.commitMatchColor()
        let made = try #require(session.activeLayer), snapshot = try #require(session.projectSnapshot())
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("Match-\(UUID()).comp")
        defer { try? FileManager.default.removeItem(at: url) }
        try await ProjectStore.shared.save(snapshot, to: url)
        let loaded = try await ProjectStore.shared.load(from: url)
        let record = try #require(loaded.manifest.layers.first { $0.id == made.id })
        #expect(record.maskSourceID == made.maskSourceID && record.adjustment?.colorLook.importedName == "Match Color: Layers Beneath")
        let table = try #require(record.adjustment?.colorLook.table), before = try #require(made.adjustment?.colorLook.table)
        #expect(zip(table.values, before.values).allSatisfy { abs($0 - $1) < 2e-6 })
    }

    @Test func whatCantBeMatchedSaysWhy() async throws {
        let (session, backdrop, subject) = try scene()
        #expect(session.linkMask(source: backdrop, target: subject))
        session.beginMatchColor()
        #expect(session.panelEdit == nil && session.brushError != nil)
        session.brushError = nil
        session.removeLiveMask(from: subject)
        session.toggleLayerVisibility(subject)
        session.beginMatchColor()
        #expect(session.panelEdit == nil && session.brushError != nil)
    }

    /// Only the selected part of the layer is measured.
    @Test func aSelectionLimitsTheMeasure() async throws {
        let session = EditorSession()
        session.createDocument(width: 96, height: 96)
        session.insert(asset(try picture(daylight), "Backdrop"))
        session.insert(asset(try picture([Color(0.3, 0.3, 0.3), Color(0.9, 0.9, 0.9)]), "Subject"))
        let whole = try await opened(session)
        let dark = try #require(whole.table)
        session.cancelPanelEdit()
        session.document?.selection = DocumentSelection(path: CGPath(rect: CGRect(x: 0, y: 0, width: 47, height: 96), transform: nil))
        let edit = try await opened(session)
        #expect(edit.table != nil && edit.table != dark)
        // The dark half alone is darker than the backdrop, so the match lightens it more.
        let gray = Color(0.3, 0.3, 0.3)
        #expect(ColorLook.sample(edit.table ?? dark, gray).x > ColorLook.sample(dark, gray).x + 0.02)
        session.cancelPanelEdit()
    }
}
