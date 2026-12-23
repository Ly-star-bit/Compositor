import AppKit
import Testing
@testable import Compositor

/// What the portrait panel shows is what the project's layers are set to: read back when it opens, after an undo or a change
/// made elsewhere, with what was done by hand left alone until its own control is moved.
@MainActor struct RetouchReadbackTests {
    /// A document with an Auto Portrait as a build with `options` lays it, every part made, and no memory of the build, as in
    /// a project opened again; `makeup` with a Makeup folder too.
    static func project(_ options: AutoPortraitOptions, makeup: MakeupOptions? = nil, without missing: Set<AutoPortraitPart> = []) throws -> EditorSession {
        let session = try RetouchPlacementTests.session(), photo = try #require(session.retouchPhotoLayer), image = try #require(photo.asset?.image)
        var masks = try RetouchPlacementTests.masks()
        let some = masks.skin
        masks.eyeWhites = some; masks.irises = some; masks.underEyes = some; masks.teeth = some; masks.brows = some; masks.highlights = some; masks.rim = some
        masks.blemishes = some; masks.shine = some; masks.wrinkles = some; masks.catchlights = some; masks.lids = some; masks.liner = some; masks.hair = some
        masks.aegyo = some; masks.aegyoShade = some
        var build = AutoPortraitBuild(masks: masks, smooth: image, spot: image, tone: image, faceWidth: 120, pores: image, shineTone: image)
        build.body = BodySkin.Found(skin: some, eased: some); build.bodySmooth = image; build.bodyTone = image
        func folder(_ name: String, _ parts: [ImageLayer]) -> [ImageLayer] {
            var folder = ImageLayer(name: name, over: photo, canvas: .zero)
            folder.isGroup = true
            return [folder] + parts.map { var part = $0; part.parentID = folder.id; return part }
        }
        let parts = try build.layers(photo: photo, options: options).filter { layer in !missing.contains { layer.name.hasPrefix($0.mark) } }
        session.document?.layers += folder(PortraitRetouchNames.autoFolder(options.style), parts)
        if let makeup { session.document?.layers += folder(PortraitRetouchNames.makeupFolder, try EditorSession.makeupLayers(makeup, masks: masks, photo: photo)) }
        return session
    }

    static func everything() -> AutoPortraitOptions {
        var options = AutoPortraitOptions()
        for (_, path) in AutoRecipe.partKeys { options[keyPath: path] = true }
        return options
    }

    static func change(_ session: EditorSession, _ part: AutoPortraitPart, _ change: (inout ImageLayer) -> Void) throws {
        let id = try #require(session.autoPortraitLayer(part)).id, index = try #require(session.document?.layers.firstIndex { $0.id == id })
        session.beginEdit("By hand")
        change(&session.document!.layers[index])
        session.endEdit()
    }

    // MARK: Opening the panel

    @Test(arguments: AutoPortraitStyle.allCases) func aProjectOpenedAgainShowsItsOwnSettings(style: AutoPortraitStyle) throws {
        var options = Self.everything()
        options.style = style; options.strength = 45
        options.amounts = [.lips: 40, .smoothing: 70, .irises: 25, .relight: 60, .bodyTone: 80]
        options.teethLift = 31; options.teethYellow = 9; options.lipsContrast = 12; options.lipsRed = 21; options.lipsDepth = 3
        options.eyeWhitesLift = 40; options.eyeVeins = 15; options.irisContrast = 22; options.skinFair = -35; options.skinWarmth = 45
        options.deShineDepth = 28; options.contourDepth = 20; options.browDepth = 33; options.relightWarmth = -60; options.catchLightLift = 90
        let state = PortraitPanelState(reading: try Self.project(options))
        #expect(state.auto.strength == 45 && state.auto.style == style)
        for part in AutoPortraitPart.allCases {
            #expect(abs(state.auto.amount(part.amountPart) - options.amount(part.amountPart)) < 0.1, "\(part)")
            #expect(part.isOn(state.auto), "\(part)")
        }
        for (name, path) in AutoRecipe.tuningKeys { #expect(abs(state.auto[keyPath: path] - options[keyPath: path]) < 0.01, "\(name)") }
    }

    @Test func partsTheProjectHasNotAreOffAndOnesSwitchedOffAreToo() throws {
        let session = try Self.project(Self.everything(), without: [.teeth, .bodySmoothing, .bodyTone, .highlights])
        var options = PortraitPanelState(reading: session).auto
        #expect(!options.teeth && !options.bodySmoothing && !options.bodyTone && options.lips && options.dimension && options.strength == 60)
        try Self.change(session, .lips) { $0.opacity = 0 }
        try Self.change(session, .glow) { $0.isVisible = false }
        try Self.change(session, .irises) { $0.opacity = 0 }
        options = PortraitPanelState(reading: session).auto
        #expect(!options.lips && !options.glow && options.eyes && options.amount(.irises) == 0 && options.amount(.eyeWhites) == 100)
        // All of them at nothing is the strength at nothing, and turning it up brings them back.
        let off = try Self.project({ var o = Self.everything(); o.strength = 0; return o }())
        let state = PortraitPanelState(reading: off)
        #expect(state.auto.strength == 0 && state.auto.lips && state.auto.smoothing)
        var up = state.auto; up.strength = 50
        state.change(up, in: off)
        #expect(abs(try #require(off.autoPortraitLayer(.lips)).opacity - AutoPortraitPart.lips.opacity(up)) < 1e-6)
    }

    @Test func withoutARetouchThePanelKeepsWhatItIsSetTo() throws {
        let session = try RetouchPlacementTests.session(), state = PortraitPanelState(reading: session), revision = session.history.currentRevision
        #expect(state.auto == AutoPortraitOptions())
        var options = state.auto; options.lips = false; options.strength = 75
        state.change(options, in: session); state.read(session)
        #expect(state.auto == options && session.history.currentRevision == revision)
    }

    // MARK: Strength in proportion

    @Test func strengthScalesPartsTunedOneByOne() throws {
        let session = try Self.project(Self.everything()), state = PortraitPanelState(reading: session)
        try Self.change(session, .lips) { $0.opacity *= 0.5 }          // Turned down in the Layers panel
        try Self.change(session, .glow) { $0.opacity = 0.9 }           // and up, past what the slider reaches.
        let before = Dictionary(uniqueKeysWithValues: try AutoPortraitPart.allCases.map { ($0, try #require(session.autoPortraitLayer($0)).opacity) })
        state.read(session)
        #expect(state.auto.strength == 60 && abs(state.auto.amount(.lips) - 50) < 0.1 && state.auto.amount(.glow) > 100 && state.auto.amount(.teeth) == 100)
        func set(_ strength: Double) { var options = state.auto; options.strength = strength; state.change(options, in: session, standalone: false); state.read(session) }
        session.beginEdit("Drag")
        set(30)
        for part in AutoPortraitPart.allCases {
            // But for the blemishes, which go by their own amount alone.
            #expect(abs(try #require(session.autoPortraitLayer(part)).opacity - (try #require(before[part])) / (part == .blemishes ? 1 : 2)) < 0.001, "\(part)")
        }
        // Through nothing and through the top, and back to where it was.
        for strength in [0, 100, 60] as [Double] { set(strength) }
        session.endEdit()
        for part in AutoPortraitPart.allCases {
            #expect(abs(try #require(session.autoPortraitLayer(part)).opacity - (try #require(before[part]))) < 0.001, "\(part)")
        }
    }

    /// The blemishes' amount is what their layer is at, whatever the strength: in a project from before that too, where a
    /// strength of 60 had them at less.
    @Test func theBlemishesAreReadByThemselves() throws {
        var options = Self.everything(); options.strength = 35; options.style = .refined; options.amounts[.blemishes] = 70
        var state = PortraitPanelState(reading: try Self.project(options))
        #expect(state.auto.strength == 35 && abs(state.auto.amount(.blemishes) - 70) < 0.1 && state.auto.amount(.lips) == 100)
        let old = try Self.project(Self.everything())
        try Self.change(old, .blemishes) { $0.opacity = 0.48 }
        state = PortraitPanelState(reading: old)
        #expect(state.auto.strength == 60 && abs(state.auto.amount(.blemishes) - 48) < 0.1)
        options = state.auto; options.strength = 100; state.change(options, in: old)
        #expect(abs(try #require(old.autoPortraitLayer(.blemishes)).opacity - 0.48) < 1e-6)
    }

    /// Even with settings that don't know of it, a part set by hand is scaled, not reset.
    @Test func aPartSetByHandIsScaledWhateverTheOptionsSay() throws {
        let options = Self.everything(), session = try Self.project(options)
        try Self.change(session, .lips) { $0.opacity = 0.1 }
        var next = options; next.strength = 90
        session.setAutoPortraitStrength(next, from: options)
        #expect(abs(try #require(session.autoPortraitLayer(.lips)).opacity - 0.15) < 1e-6)
        var own = next; own.amounts[.lips] = 80
        session.setAutoPortraitStrength(own, from: next)
        #expect(abs(try #require(session.autoPortraitLayer(.lips)).opacity - AutoPortraitPart.lips.opacity(own)) < 1e-6)
    }

    // MARK: By hand, past what the panel shows

    @Test func aCurveBentByHandWaitsForItsOwnSlider() throws {
        let session = try Self.project(Self.everything()), state = PortraitPanelState(reading: session)
        let bent = [CurvePoint(x: 0, y: 10), CurvePoint(x: 90, y: 120), CurvePoint(x: 255, y: 240)], green = [CurvePoint(x: 0, y: 0), CurvePoint(x: 100, y: 90), CurvePoint(x: 255, y: 255)]
        try Self.change(session, .glow) { $0.adjustment?.curves.channels[0] = bent }
        try Self.change(session, .teeth) { $0.adjustment?.curves.channels[2] = green }
        state.read(session)
        #expect(state.auto.glowLift == AutoPortraitOptions().glowLift && state.auto.strength == 60)
        func curves(_ part: AutoPortraitPart) throws -> [[CurvePoint]] { try #require(session.autoPortraitLayer(part)?.adjustment).curves.channels }
        var options = state.auto; options.strength = 80; options.amounts[.glow] = 70; options.browDepth = 30; options.style = .refined
        state.change(options, in: session)
        #expect(try curves(.glow)[0] == bent)
        // Its own slider sets it, and only its own channel.
        options.glowLift = 20; options.teethLift = 35
        state.change(options, in: session)
        #expect(try curves(.glow)[0] == AutoPortraitCurves.lift(20))
        #expect(try curves(.teeth)[0] == AutoPortraitCurves.lift(35) && curves(.teeth)[2] == green)
    }

    @Test func switchingOnAPartHiddenInTheLayersPanelShowsIt() throws {
        let session = try Self.project(Self.everything()), state = PortraitPanelState(reading: session)
        try Self.change(session, .lips) { $0.isVisible = false; $0.opacity = 0.12 }
        state.read(session)
        #expect(!state.auto.lips)
        // Anything else leaves it hidden and as it was.
        var options = state.auto; options.strength = 90; state.change(options, in: session); state.read(session)
        #expect(try #require(session.autoPortraitLayer(.lips)).isVisible == false && session.autoPortraitLayer(.lips)?.opacity == 0.12)
        options = state.auto; options.lips = true; state.change(options, in: session)
        #expect(try #require(session.autoPortraitLayer(.lips)).isVisible)
    }

    // MARK: While the panel is open

    @Test func anUndoAndAPartNotMadeYet() throws {
        let session = try Self.project(Self.everything(), without: [.pores]), state = PortraitPanelState(reading: session)
        #expect(!state.auto.pores)
        // Asked for, and there from the next Update on: reading again doesn't take the tick away.
        var options = state.auto; options.pores = true; state.change(options, in: session); state.read(session)
        #expect(state.auto.pores)
        let shown = state.auto, seen = session.retouchState
        options = state.auto; options.strength = 85; options.style = .glam; state.change(options, in: session)
        #expect(session.retouchState != seen && session.autoPortraitFolder?.name == PortraitRetouchNames.autoFolder(.glam))
        session.undo(); state.read(session)
        #expect(session.retouchState == seen && state.auto == shown)
        session.redo(); state.read(session)
        #expect(state.auto.strength == 85 && state.auto.style == .glam && state.auto.pores)
    }

    /// Reading writes nothing, whatever it finds.
    @Test func readingChangesNothing() throws {
        let session = try Self.project(Self.everything(), makeup: MakeupLook.smoky.options)
        try Self.change(session, .glow) { $0.opacity = 1; $0.adjustment?.curves.channels[0] = [CurvePoint(x: 0, y: 30), CurvePoint(x: 255, y: 200)] }
        let revision = session.history.currentRevision, seen = session.retouchState
        let state = PortraitPanelState(reading: session)
        for _ in 0..<3 { state.read(session) }
        #expect(session.retouchState == seen && session.history.currentRevision == revision)
    }

    @Test func anotherProjectInFrontShowsItsOwn() throws {
        var a = Self.everything(); a.strength = 80; a.glowLift = 33
        let one = try Self.project(a), two = try Self.project(AutoPortraitOptions(), without: [.lips])
        let state = PortraitPanelState(reading: one)
        #expect(state.auto.strength == 80 && state.auto.glowLift == 33 && state.auto.brows)
        state.read(two)
        #expect(state.auto.strength == 60 && state.auto.glowLift == 12 && !state.auto.brows && !state.auto.lips)
        state.read(one)
        #expect(state.auto.strength == 80 && state.auto.glowLift == 33)
    }

    // MARK: Makeup and Background Blur

    @Test(arguments: MakeupLook.allCases) func theMakeupIsReadBackFromItsLayers(look: MakeupLook) throws {
        var makeup = look.options
        makeup.hair = MakeupItem(isOn: true, color: MakeupColor(0.5, 0.1, 0.2), amount: 45); makeup.hairLift = 35
        let session = try Self.project(AutoPortraitOptions(), makeup: makeup), state = PortraitPanelState(reading: session)
        #expect(state.makeup.isLike(makeup) && state.makeup.liner.isOn == makeup.liner.isOn && !state.makeup.lenses.isOn)
        #expect(MakeupLook.allCases.filter { var o = $0.options; o.hair = makeup.hair; o.hairLift = 35; return state.makeup.isLike(o) } == [look])
        // One item's slider leaves the rest as they are, a gloss turned down by hand among them.
        let gloss = try #require(session.makeupLayer(.gloss)).id, index = try #require(session.document?.layers.firstIndex { $0.id == gloss })
        session.document?.layers[index].opacity = 0.5
        state.read(session)
        var options = state.makeup; options.blush.amount = 80; state.change(options, in: session)
        #expect(session.makeupLayer(.gloss)?.opacity == 0.5 && session.makeupLayer(.blush)?.opacity == 0.8)
        options.blush.color = MakeupColor(0.2, 0.4, 0.6); state.change(options, in: session)
        session.undo(); state.read(session)
        #expect(state.makeup.blush.color.isLike(look.options.blush.color) && state.makeup.blush.amount == 80)
    }

    @Test func theBlursStrengthIsInItsName() async throws {
        let names = PortraitRetouchNames.self
        for settings in [BackgroundBlurSettings(amount: 35, usesDepth: false), BackgroundBlurSettings(amount: 80, usesDepth: true)] {
            #expect(names.blurSettings(of: names.backgroundBlur(settings)) == settings)
        }
        #expect(names.blurSettings(of: names.backgroundBlur) == nil && names.blurSettings(of: "🌫️ Mine · soft") == nil)
        let session = try RetouchPlacementTests.session()
        let mask = try MaskPlane.ellipse(center: CGPoint(x: 100, y: 100), radiusX: 50, radiusY: 70, angle: 0, width: 200, height: 160)
        let person = try mask.image(width: 200, height: 160)
        #expect(await session.buildBackgroundBlur(amount: 65, usesDepth: false, findPerson: { _ in person }), "\(session.brushError ?? "")")
        #expect(session.backgroundBlurLayer?.name == names.backgroundBlur(BackgroundBlurSettings(amount: 65, usesDepth: false)))
        let state = PortraitPanelState(reading: session)
        #expect(state.blur.amount == 65 && !state.blur.usesDepth)
        #expect(await session.buildBackgroundBlur(amount: 20, usesDepth: false, rebuild: false, findPerson: { _ in person }))
        state.read(session)
        #expect(state.blur.amount == 20)
        session.undo(); state.read(session)
        #expect(state.blur.amount == 65)
        // A name of the person's own stays theirs.
        let index = try #require(session.document?.layers.firstIndex { $0.id == session.backgroundBlurLayer?.id })
        session.document?.layers[index].name = "🌫️ Soft"
        #expect(await session.buildBackgroundBlur(amount: 30, usesDepth: false, rebuild: false, findPerson: { _ in person }))
        #expect(session.backgroundBlurLayer?.name == "🌫️ Soft" && session.backgroundBlurSettings?.amount == 30)
    }
}
