import AppKit
import Combine
import CoreGraphics

/// How the one-click retouch leans: how much skin texture stays and how far each part goes at the same strength.
nonisolated enum AutoPortraitStyle: String, CaseIterable, Sendable {
    case natural = "Natural", refined = "Refined", glam = "Glam"
    var title: String { rawValue.localized }
    /// Skin smoothing's pores kept, 0–100, and its edge threshold.
    var texture: Double { self == .natural ? 100 : self == .refined ? 90 : 75 }
    var threshold: Double { self == .glam ? 30 : 24 }
    /// A factor on every part's share.
    var reach: Double { self == .natural ? 0.8 : self == .refined ? 1 : 1.2 }
}

/// What the one-click retouch adds, each part its own layer behind its own mask, so anything it does can be repainted,
/// turned down or taken away by hand afterwards.
nonisolated struct AutoPortraitOptions: Equatable, Sendable {
    /// 0–100, how far all of it goes; every part's layer opacity is its own share of this.
    var strength = 60.0
    var style = AutoPortraitStyle.natural
    var smoothing = true
    var tone = true
    var glow = true
    var eyes = true
    var teeth = true
    var lips = true
    var blemishes = true
    var brows = false
    var dimension = false
    var catchLight = false
    /// A soft light over the face, as a radial filter would be: off by default.
    var relight = false
    /// The shine taken off the skin, and its pores flattened: off by default.
    var deShine = false
    var pores = false
    /// Fine lines on the forehead, in the smile folds and under the eyes made lighter: off by default.
    var wrinkles = false
    /// Each part's own amount, 0–100 (100 when absent), on top of the overall strength: the Pro page's sliders. Over 100
    /// where its layer was turned up by hand past what they reach.
    var amounts: [AutoPortraitPart: Double] = [:]
    /// The curves' own settings, in levels, as the Pro page sets them.
    var eyeWhitesLift = 26.0, irisContrast = 14.0, underEyeLift = 20.0
    var teethLift = 22.0, teethYellow = 14.0
    var lipsContrast = 8.0, lipsRed = 10.0, lipsDepth = 6.0
    var glowLift = 12.0, browDepth = 18.0
    var highlightLift = 16.0, contourDepth = 14.0
    /// Redness taken out of the eye whites, in levels.
    var eyeVeins = 8.0
    var catchLightLift = 70.0
    /// How much lighter the lit side goes, in levels; warmer (+) or cooler (−), −100…100; and which way the light comes from,
    /// in degrees counterclockwise from the right (90 from above, 135 from the upper left).
    var relightLift = 18.0, relightWarmth = 20.0, relightAngle = 135.0
    /// How far the shine's whites are pulled down, in levels at white.
    var deShineDepth = 16.0
    /// How much the lines are lifted, in levels.
    var wrinkleLift = 14.0
    /// The skin's tone shifted, on the face and the body's skin alike: off by default. Fairer (+) or more tanned (−), and
    /// warmer (+) or cooler (−), each −100…100.
    var skinTone = false
    var skinFair = 30.0, skinWarmth = 0.0
    /// The skin beyond the face — ears, neck, chest, arms, hands — smoothed and its color evened, more gently than the face's.
    var bodySmoothing = true
    var bodyTone = true

    func amount(_ part: AutoPortraitPart) -> Double { max(0, amounts[part] ?? 100) }
}

nonisolated enum AutoPortraitPart: CaseIterable, Sendable {
    case smoothing, blemishes, tone, glow, eyeWhites, irises, underEyes, teeth, lips, brows, highlights, contour, catchLight, relight, relightTint
    case deShine, deShineTone, pores, wrinkles, skinTone, bodySmoothing, bodyTone

    /// The part whose amount this one follows, when it is the other half of a pair.
    var amountPart: AutoPortraitPart {
        switch self {
        case .relightTint: .relight
        case .deShineTone: .deShine
        default: self
        }
    }

    var mark: String {
        switch self {
        case .smoothing: PortraitRetouchNames.smoothingMark
        case .blemishes: PortraitRetouchNames.blemishMark
        case .brows: PortraitRetouchNames.browsMark
        case .highlights: PortraitRetouchNames.highlightMark
        case .contour: PortraitRetouchNames.contourMark
        case .catchLight: PortraitRetouchNames.catchLightMark
        case .relight: PortraitRetouchNames.relightMark
        case .relightTint: PortraitRetouchNames.relightTintMark
        case .deShine: PortraitRetouchNames.deShineMark
        case .deShineTone: PortraitRetouchNames.deShineToneMark
        case .pores: PortraitRetouchNames.poresMark
        case .wrinkles: PortraitRetouchNames.wrinklesMark
        case .skinTone: PortraitRetouchNames.skinToneMark
        case .bodySmoothing: PortraitRetouchNames.bodySmoothingMark
        case .bodyTone: PortraitRetouchNames.bodyToneMark
        case .tone: PortraitRetouchNames.toneMark
        case .glow: PortraitRetouchNames.glowMark
        case .eyeWhites: PortraitRetouchNames.eyeWhitesMark
        case .irises: PortraitRetouchNames.irisMark
        case .underEyes: PortraitRetouchNames.underEyeMark
        case .teeth: PortraitRetouchNames.teethMark
        case .lips: PortraitRetouchNames.lipsMark
        }
    }

    /// The part's opacity at full strength and the natural style.
    var share: Double {
        switch self {
        case .smoothing: 1
        case .blemishes: 1
        case .brows: 0.7
        case .highlights: 0.7
        case .contour: 0.6
        case .catchLight: 0.6
        case .relight: 0.8
        case .relightTint: 0.5
        case .deShine: 0.9
        case .deShineTone: 0.5
        case .pores: 0.7
        case .wrinkles: 0.8
        case .skinTone: 1
        case .bodySmoothing: 1
        case .bodyTone: 0.7
        case .tone: 0.7
        case .glow: 0.6
        case .eyeWhites: 0.75
        case .irises: 0.6
        case .underEyes: 0.6
        case .teeth: 0.8
        case .lips: 0.5
        }
    }

    func isOn(_ options: AutoPortraitOptions) -> Bool {
        switch self {
        case .smoothing: options.smoothing
        case .blemishes: options.blemishes
        case .brows: options.brows
        case .highlights, .contour: options.dimension
        case .catchLight: options.catchLight
        case .relight, .relightTint: options.relight
        case .deShine, .deShineTone: options.deShine
        case .pores: options.pores
        case .wrinkles: options.wrinkles
        case .skinTone: options.skinTone
        case .bodySmoothing: options.bodySmoothing
        case .bodyTone: options.bodyTone
        case .tone: options.tone
        case .glow: options.glow
        case .eyeWhites, .irises, .underEyes: options.eyes
        case .teeth: options.teeth
        case .lips: options.lips
        }
    }

    /// The layer's opacity, 0…1; 0 while the part is switched off, so unticking it hides the layer it already made.
    func opacity(_ options: AutoPortraitOptions) -> Double {
        guard isOn(options) else { return 0 }
        return min(1, max(0, full(options.style, strength: options.strength) * options.amount(amountPart) / 100))
    }

    /// The opacity with the part's own amount at 100. A blemish is there or it isn't, and half of one left is still one: how
    /// far it goes is up to its own amount, not to the style and the strength, unless that is nothing.
    func full(_ style: AutoPortraitStyle, strength: Double) -> Double {
        followsStrength ? share * style.reach * strength / 100 : strength > 0 ? share : 0
    }
    var followsStrength: Bool { self != .blemishes }

    /// The blend the part's layer uses.
    var blend: LayerBlendMode {
        switch self {
        case .tone, .deShineTone, .bodyTone: .color
        case .glow, .underEyes, .brows, .highlights, .contour, .relight, .deShine, .wrinkles: .luminosity
        default: .normal
        }
    }

    /// The curves of a part made of a Curves layer, by channel (0 the whole, 1 red, 2 green, 3 blue); nil for the parts that
    /// are pixels. The layer's curves are read from here whenever it's made or tuned.
    func channels(_ o: AutoPortraitOptions) -> [Int: [CurvePoint]]? {
        typealias C = AutoPortraitCurves
        switch self {
        case .smoothing, .blemishes, .tone, .deShineTone, .pores, .bodySmoothing, .bodyTone: return nil
        case .deShine: return [0: C.pullWhites(o.deShineDepth)]
        case .wrinkles: return [0: C.lift(o.wrinkleLift)]
        // Fairer is lighter; warmer is more red and less blue, as a white balance would turn it.
        case .skinTone: return [0: C.lift(o.skinFair * 0.4), 1: C.lift(o.skinWarmth * 0.2), 3: C.lift(-o.skinWarmth * 0.2)]
        case .glow: return [0: C.lift(o.glowLift)]
        case .eyeWhites: return [0: C.lift(o.eyeWhitesLift), 1: C.lift(-o.eyeVeins), 3: C.lift(o.eyeVeins * 0.5)]
        case .irises: return [0: C.contrast(o.irisContrast)]
        case .underEyes: return [0: C.lift(o.underEyeLift)]
        case .teeth: return [0: C.lift(o.teethLift), 3: C.lift(o.teethYellow)]
        case .lips: return [0: C.contrast(o.lipsContrast), 1: C.lift(o.lipsRed), 2: C.lift(-o.lipsDepth)]
        case .brows: return [0: C.lift(-o.browDepth)]
        case .highlights: return [0: C.lift(o.highlightLift)]
        case .contour: return [0: C.lift(-o.contourDepth)]
        case .catchLight: return [0: C.lift(o.catchLightLift)]
        case .relight: return [0: C.lift(o.relightLift)]
        // Warm: a little more red and a little less blue; cool, the other way.
        case .relightTint: return [1: C.lift(o.relightWarmth * 0.2), 3: C.lift(-o.relightWarmth * 0.2)]
        }
    }
}

extension PortraitRetouchNames {
    static let autoMark = "✨", toneMark = "🌸", glowMark = "💡", eyeWhitesMark = "👁️", irisMark = "👀", underEyeMark = "🫧"
    /// Every mark a retouch puts at the front of a layer's name: what makes a layer part of a retouch, not the photo.
    /// None is the start of another, or a layer would be taken for the wrong part.
    static var allMarks: [String] {
        [frequencyMark, skinMark, lightMark, inspectionMark, smoothingMark, grayMark, lightenMark, darkenMark, looksMark,
         personLookMark, backgroundLookMark, autoMark, toneMark, glowMark, eyeWhitesMark, irisMark, underEyeMark, teethMark, lipsMark,
         blemishMark, browsMark, highlightMark, contourMark, makeupMark, catchLightMark, relightMark, relightTintMark, deShineMark,
         deShineToneMark, poresMark, wrinklesMark, skinToneMark, bodySmoothingMark, bodyToneMark, backgroundBlurMark] + MakeupPart.allCases.map(\.mark)
    }
    static let bodySmoothingMark = "💪", bodyToneMark = "🤲"
    static var bodySmoothing: String { "💪 " + String(localized: "Body Skin · smoothing") }
    static var bodyTone: String { "🤲 " + String(localized: "Body Skin · color only") }
    static let wrinklesMark = "〰️", skinToneMark = "🥛", backgroundBlurMark = "🌫️"
    /// At the front of the name of a layer Stamp Visible made. Not among `allMarks`: a stamp is a photo of its own, for a
    /// retouch to work from, with the retouches under it baked in.
    static let stampMark = "📸"
    static var stamp: String { "📸 " + String(localized: "Stamp") }
    static var backgroundBlur: String { "🌫️ " + String(localized: "Background Blur") }
    static var skinTone: String { "🥛 " + String(localized: "Skin Tone · fair and warm") }
    static var wrinkles: String { "〰️ " + String(localized: "Wrinkles · fine lines") }
    static let deShineMark = "🔅", deShineToneMark = "🍯", poresMark = "🧊"
    static var deShine: String { "🔅 " + String(localized: "De-shine · lightness") }
    static var deShineTone: String { "🍯 " + String(localized: "De-shine · color") }
    static var pores: String { "🧊 " + String(localized: "Pores") }
    static let catchLightMark = "⭐", relightMark = "🌟", relightTintMark = "🧡"
    static var catchLight: String { "⭐ " + String(localized: "Catch Lights") }
    static var relight: String { "🌟 " + String(localized: "Relight") }
    static var relightTint: String { "🧡 " + String(localized: "Relight · warmth") }
    static let teethMark = "🦷", lipsMark = "💋", blemishMark = "🩹", browsMark = "🖋️", highlightMark = "🔆", contourMark = "🌘"
    static var blemishes: String { "🩹 " + String(localized: "Blemish Removal · detected spots") }
    static var brows: String { "🖋️ " + String(localized: "Brows") }
    static var highlights: String { "🔆 " + String(localized: "Highlights · nose and forehead") }
    static var contour: String { "🌘 " + String(localized: "Contour · face edge") }
    static var autoFolder: String { "✨ " + String(localized: "Auto Portrait") }
    static var tone: String { "🌸 " + String(localized: "Even Skin Tone · color only") }
    static var glow: String { "💡 " + String(localized: "Skin Glow") }
    static var eyeWhites: String { "👁️ " + String(localized: "Eye Whites") }
    static var iris: String { "👀 " + String(localized: "Irises") }
    static var underEyes: String { "🫧 " + String(localized: "Under Eyes") }
    static var teeth: String { "🦷 " + String(localized: "Teeth") }
    static var lips: String { "💋 " + String(localized: "Lips") }
    static var autoSmoothing: String { "🔥✋ " + String(localized: "Skin Smoothing · auto skin mask") }
}

nonisolated enum AutoPortraitCurves {
    /// A curve that lifts the middle by `lift` levels, leaving black and white where they are.
    static func lift(_ lift: Double) -> [CurvePoint] {
        [CurvePoint(x: 0, y: 0), CurvePoint(x: 128, y: min(255, max(0, 128 + lift))), CurvePoint(x: 255, y: 255)]
    }
    /// The whites pulled down by `amount` levels at white, the middle and below left alone: for taking shine down.
    static func pullWhites(_ amount: Double) -> [CurvePoint] {
        [CurvePoint(x: 0, y: 0), CurvePoint(x: 128, y: 128), CurvePoint(x: 255, y: min(254, max(129, 255 - amount)))]
    }
    /// A gentle S: shadows down and highlights up by `amount` levels.
    static func contrast(_ amount: Double) -> [CurvePoint] {
        [CurvePoint(x: 0, y: 0), CurvePoint(x: 64, y: 64 - amount), CurvePoint(x: 192, y: 192 + amount), CurvePoint(x: 255, y: 255)]
    }
}

/// What the last one-click retouch noticed about itself, for the panel to say.
@MainActor final class AutoPortraitReport: ObservableObject {
    static let shared = AutoPortraitReport()
    /// The least share of the skin's fine texture the smoothing may leave.
    static let textureFloor = 0.55
    @Published var note: String?
    /// The amount (0–100) the last build held Skin Smoothing to; nil when it left it as asked. The panel takes it as its
    /// own amount for that part, so its next slider change starts from what was built, not from what was asked.
    @Published var heldSmoothing: Double?
    /// The faces found in a photo, as boxes in its pixels from left to right: what the panel lists to set each face's share by
    /// and to say who is who.
    func remember(faces: [CGRect], in image: CGImage, layer: UUID) {
        objectWillChange.send()
        PortraitFaceBook.shared.remember(faces: faces, in: image, layer: layer)
    }
    func choose(_ kind: PersonKind?, for face: Int, layer: UUID) {
        objectWillChange.send()
        PortraitFaceBook.shared.choose(kind, for: face, layer: layer)
    }
}

extension EditorSession {
    /// The top folder the one-click retouch made, if the project has one.
    var autoPortraitFolder: ImageLayer? { retouchLayer(marked: PortraitRetouchNames.autoMark) { $0.isGroup } }

    var hasAutoPortrait: Bool { autoPortraitFolder != nil }

    var isAutoPortraitShown: Bool { autoPortraitFolder?.isVisible ?? false }

    /// The one-click retouch: finds the faces, makes their masks, and lays a folder of parts above the photo as one
    /// undo step. Run again, it replaces what it made before — or, with `rebuild` false, brings it up to date and keeps
    /// what was done to it by hand: a part already there keeps its opacity and its curves, and its mask if it was painted
    /// on (a mask still as the last build made it is made afresh, since the face may have been reshaped since, and a copy
    /// of the photo takes fresh pixels); a part newly switched on is added in its place; and one switched off is hidden,
    /// not taken out, so what was painted on it is there when it's switched on again.
    ///
    /// `versions` has some of the people take less of it than others, in the parts' masks. Without it, the people keep the
    /// shares the project's Auto Portrait gave them.
    @discardableResult
    func buildAutoPortrait(_ options: AutoPortraitOptions, rebuild: Bool = true, versions: PortraitVersions? = nil) async -> Bool {
        guard canBuildPortraitRetouch, let document else {
            brushError = String(localized: "Finish what’s in progress, and open a photo, then try again.")
            return false
        }
        commitTransform()
        guard let photo = retouchPhotoLayer.map(pixelEditingLayer(for:)), let image = photo.asset?.image, let source = healedPhoto(photo) else {
            brushError = String(localized: "Auto Portrait works from the photo’s layer. Select it and try again.")
            return false
        }
        let names = PortraitRetouchNames.self
        let wanted = options
        isProjectBusy = true
        brushError = nil
        let built: Result<AutoPortraitBuild?, Error> = await Task.detached(priority: .userInitiated) {
            Result {
                let (image, deep) = try source.pixels()
                return try AutoPortraitBuild.make(image: image, deep: deep, options: wanted)
            }
        }.value
        isProjectBusy = false
        let made: AutoPortraitBuild
        switch built {
        case .failure(let error): brushError = error.localizedDescription; return false
        case .success(nil):
            brushError = String(localized: "No face found in the photo. Auto Portrait needs a face to work on; the Set Up page works on any photo.")
            return false
        case .success(let value?): made = value
        }
        // The project may have moved on while the faces were found.
        guard canEditLayers, let current = self.document, current.id == document.id, isStill(source, photo) else {
            brushError = String(localized: "The photo changed while the faces were being found. Try again.")
            return false
        }
        var options = options
        let boxes = made.faceBoxes(in: image), shares: PersonShares?
        if let versions { (options, shares) = PersonShares.split(options, versions: versions, faces: boxes) }
        else { shares = autoPortraitFolder.flatMap { RetouchSettingsMemory.shared.autoShares[$0.id] }?.matched(to: boxes) }
        // A style that smooths past what the skin can bear is held back, so it never comes out airbrushed.
        AutoPortraitReport.shared.note = nil
        AutoPortraitReport.shared.heldSmoothing = nil
        if options.smoothing, let kept = made.textureKept, kept < 0.999 {
            let wanted = AutoPortraitPart.smoothing.opacity(options)
            if 1 - wanted * (1 - kept) < AutoPortraitReport.textureFloor {
                let allowed = (1 - AutoPortraitReport.textureFloor) / (1 - kept)
                let base = AutoPortraitPart.smoothing.full(options.style, strength: options.strength)
                if base > 0 {
                    let held = min(options.amount(.smoothing), allowed / base * 100)
                    options.amounts[.smoothing] = held
                    AutoPortraitReport.shared.heldSmoothing = held
                    AutoPortraitReport.shared.note = String(localized: "Skin smoothing was held back so the skin keeps its texture.")
                }
            }
        }
        AutoPortraitReport.shared.remember(faces: boxes, in: image, layer: photo.id)
        do {
            var layers = current.layers
            if !rebuild, let existing = autoPortraitFolder, existing.parentID == photo.parentID {
                // The parts switched on, as they'd be made now. One switched off is left as it is, hidden, until it's on again.
                let parts = try made.layers(photo: photo, options: options, shares: shares)
                layers = Self.settlingRetouch(layers, folder: existing.id, marks: AutoPortraitPart.allCases.map(\.mark), on: photo)
                layers = Self.refreshedRetouch(layers, folder: existing.id, parts: parts, marks: AutoPortraitPart.allCases.map(\.mark),
                                               freshPixels: true, asMade: RetouchMaskMemory.shared.isAsMade)
                // Switched off is hidden, and switched back on shows again at its share; anything else keeps the opacity it has.
                for index in layers.indices where layers[index].parentID == existing.id {
                    guard let part = AutoPortraitPart.allCases.first(where: { layers[index].name.hasPrefix($0.mark) }) else { continue }
                    if !part.isOn(options) { layers[index].opacity = 0 } else if layers[index].opacity == 0 { layers[index].opacity = part.opacity(options) }
                }
                if let index = layers.firstIndex(where: { $0.id == existing.id }), names.style(ofAutoFolder: existing.name) != nil {
                    layers[index].name = names.autoFolder(options.style)
                }
                guard (try? LayerHierarchy.validate(layers.map(\.hierarchyRecord))) != nil, layers.count <= 10_000 else { throw ProjectError.invalid }
                finishOpacityEdit()
                beginEdit(String(localized: "Auto Portrait"))
                self.document?.layers = layers
                endEdit()
                RetouchSettingsMemory.shared.remember(options, for: existing.id, shares: shares)
                if let held = AutoPortraitReport.shared.heldSmoothing { RetouchSettingsMemory.shared.held(held, for: existing.id) }
                RetouchMaskMemory.shared.remember(layers.filter { layer in parts.contains { $0.mask?.asset.image === layer.mask?.asset.image } })
                RetouchSourceMemory.shared.remember(existing.id, in: self.document?.layers ?? layers, madeFrom: source)
                return true
            }
            // What an earlier run made for the photo goes; the new parts take its place. One on the other side of a stamp
            // is another photo's, and stays.
            let old = layers.filter { $0.isGroup && $0.name.hasPrefix(names.autoMark) && Self.retouch($0, isOf: photo, in: layers) }.map(\.id)
            layers = Self.taking(Self.withContents(old, in: layers), outOf: layers)
            let parent = photo.parentID
            var folder = ImageLayer(name: names.autoFolder(options.style), over: photo, canvas: current.size)
            folder.isGroup = true
            folder.parentID = parent
            let children = try made.layers(photo: photo, options: options, shares: shares).map { layer -> ImageLayer in
                var layer = layer; layer.parentID = folder.id; return layer
            }
            // Above the photo, and above the whole of a Frequency Separation folder stacked on it (its children too).
            let index = Self.retouchInsertionIndex(in: layers, photo: photo, above: [names.frequencyMark], on: source)
            layers.insert(contentsOf: [folder] + children, at: index)
            guard (try? LayerHierarchy.validate(layers.map(\.hierarchyRecord))) != nil, layers.count <= 10_000 else { throw ProjectError.invalid }
            finishOpacityEdit()
            beginEdit(String(localized: "Auto Portrait"))
            installRetouch(layers, selecting: photo.id)
            collapsedGroupIDs.remove(folder.id)
            endEdit()
            RetouchMaskMemory.shared.remember(children)
            RetouchSourceMemory.shared.remember(folder.id, in: self.document?.layers ?? layers, madeFrom: source)
            RetouchSettingsMemory.shared.remember(options, for: folder.id, shares: shares)
            RetouchSettingsMemory.shared.held(AutoPortraitReport.shared.heldSmoothing, for: folder.id)
            return true
        } catch { brushError = error.localizedDescription; return false }
    }

    /// Where a retouch folder goes in `layers`: just above `photo` and what was healed over it (`source`'s, when that is known
    /// already: the folder goes over what is in its pixels, and under what isn't), and above the whole of each folder marked by one of
    /// `marks` that sits beside it (the folder and everything inside it, as `insertPortraitRetouch` places its parts).
    static func retouchInsertionIndex(in layers: [ImageLayer], photo: ImageLayer, above marks: [String], on source: HealedPhoto? = nil) -> Int {
        func isInside(_ layer: ImageLayer, _ folder: UUID) -> Bool {
            var parent = layer.parentID, depth = 0
            while let id = parent, depth < 64 {
                if id == folder { return true }
                parent = layers.first { $0.id == id }?.parentID
                depth += 1
            }
            return false
        }
        func end(of id: UUID) -> Int { layers.lastIndex { $0.id == id || isInside($0, id) }.map { $0 + 1 } ?? layers.count }
        var index = end(of: source?.top ?? HealedPhoto.healingLayers(on: photo, in: layers).last?.id ?? photo.id)
        for mark in marks {
            // A retouch is a folder, but for the background's blur, a layer by itself. The photo's own: one over a stamp
            // above the photo is the stamp's.
            if let folder = layers.last(where: { ($0.isGroup || mark == PortraitRetouchNames.backgroundBlurMark) && $0.name.hasPrefix(mark)
                && $0.parentID == photo.parentID && retouch($0, isOf: photo, in: layers) }) {
                index = max(index, end(of: folder.id))
            }
        }
        return index
    }

    /// A retouch folder brought up to date in `layers` without losing what was done to it by hand. `parts` are the folder's
    /// layers as they would be made now, bottom to top, and `marks` every mark its parts go by. A part the folder already
    /// has stays as it is — its opacity, blend and curves — taking the new pixels when `freshPixels` is set, and the new
    /// mask only when `asMade` says its own is still the one a build gave it (painted on, it is the user's and stays). A
    /// part it lacks goes in above the part before it. Nothing is taken out: the folder's other layers, and parts not
    /// among `parts`, stay where they are.
    static func refreshedRetouch(_ layers: [ImageLayer], folder: UUID, parts: [ImageLayer], marks: [String], freshPixels: Bool,
                                 asMade: (ImageLayer) -> Bool = { _ in false }) -> [ImageLayer] {
        // The longest first, so a mark that begins another's name can't take its layer.
        let known = marks.sorted { $0.count > $1.count }
        func mark(_ layer: ImageLayer) -> String? { known.first { layer.name.hasPrefix($0) } }
        var result = layers
        var below: UUID?
        for part in parts {
            guard let partMark = mark(part) else { continue }
            if let index = result.firstIndex(where: { $0.parentID == folder && mark($0) == partMark }) {
                if freshPixels, let asset = part.asset, result[index].asset != nil, result[index].adjustment == nil {
                    result[index].asset = asset
                    result[index].transform = part.transform
                }
                if let mask = part.mask, asMade(result[index]) {
                    result[index].mask = mask
                    result[index].transform = part.transform
                }
                below = result[index].id
            } else {
                var added = part
                added.parentID = folder
                let anchor = below.flatMap { id in result.firstIndex { $0.id == id } } ?? result.firstIndex { $0.id == folder }
                result.insert(added, at: anchor.map { $0 + 1 } ?? result.count)
                below = added.id
            }
        }
        return result
    }

    /// The faces in the photo a one-click retouch sits on, as boxes in the photo's pixels from left to right: empty until they
    /// have been looked for in this session, by a build or by `findPortraitFaces`.
    var autoPortraitFaces: [CGRect] { hasAutoPortrait ? (portraitPeople ?? []).map(\.box) : [] }

    /// The people in the project's photo, from left to right, and who each has been said to be; nil until they are looked for.
    var portraitPeople: [PortraitPeople.Person]? {
        retouchPhotoLayer.flatMap { PortraitFaceBook.shared.people(in: $0.asset?.image, layer: $0.id) }
    }

    /// Looks for the faces in the photo, for the panel to list. Changes nothing in the project.
    func findPortraitFaces() async {
        guard portraitPeople == nil, let photo = retouchPhotoLayer, let image = photo.asset?.image else { return }
        let boxes = await Task.detached(priority: .utility) { () -> [CGRect]? in
            guard let (first, more) = try? FaceDetection.everyone(in: image) else { return nil }
            return (first + ((try? more.value()) ?? [])).map(\.bounds)
        }.value
        guard let boxes, !Task.isCancelled else { return }
        AutoPortraitReport.shared.remember(faces: boxes, in: image, layer: photo.id)
    }

    /// Each face's share of the retouch, 0…1 in the order of `autoPortraitFaces`: 1 is all of it, 0 leaves that face as it
    /// was. Kept as the folder's own mask, gray where the people turned down are, so every part's own mask stays as it was
    /// painted. All at 1, the folder has no mask. One undo step, or part of the open one when `standalone` is false.
    func setAutoPortraitFaceShares(_ shares: [Double], standalone: Bool = true) {
        setFaceShares(shares, on: autoPortraitFolder, named: String(localized: "Auto Portrait Faces"), standalone: standalone)
    }

    /// The same for the folder of any retouch of the photo's faces.
    func setFaceShares(_ shares: [Double], on folder: ImageLayer?, named name: String, standalone: Bool) {
        guard canEditLayers, let folder, let document, let photo = retouchPhotoLayer,
              let image = photo.asset?.image,
              let index = document.layers.firstIndex(where: { $0.id == folder.id }) else { return }
        let faces = (portraitPeople ?? []).map(\.box)
        guard !faces.isEmpty, shares.count == faces.count else { return }
        // As the mask already has them (the panel sets what it has just read back as it opens): nothing to do.
        let current = faceShares(on: folder)
        guard current.count != shares.count || zip(current, shares).contains(where: { abs($0 - min(1, max(0, $1))) > 0.006 }) else { return }
        var mask: LayerMask?
        do {
            if let plane = try AutoPortraitFaces.shareMask(faces: faces, shares: shares, pixelSize: CGSize(width: image.width, height: image.height)) {
                mask = LayerMask(asset: try LayerMask.asset(from: try plane.image(width: plane.width, height: plane.height)))
            }
        } catch { brushError = error.localizedDescription; return }
        guard mask != nil || folder.mask != nil else { return }
        if standalone { beginEdit(name) }
        self.document?.layers[index].mask = mask
        self.document?.layers[index].transform = photo.transform
        if standalone { endEdit() }
    }

    /// Each face's share as the folder's mask holds it now, read at the middle of each face; all 1 without a mask.
    var autoPortraitFaceShares: [Double] { faceShares(on: autoPortraitFolder) }

    func faceShares(on folder: ImageLayer?) -> [Double] {
        let faces = folder == nil ? [] : (portraitPeople ?? []).map(\.box)
        guard let folder, let photo = retouchPhotoLayer, let image = photo.asset?.image,
              let mask = folder.mask?.asset.image, !faces.isEmpty else { return faces.map { _ in 1 } }
        guard let plane = try? FaceMasks.plane(of: mask, width: mask.width, height: mask.height) else { return faces.map { _ in 1 } }
        // From the photo's pixels to the mask's, wherever it lies: over the photo, or, made before, over the canvas.
        let toMask = BrushRaster.pixelToDocument(photo.transform, width: image.width, height: image.height)
            .concatenating(BrushRaster.pixelToDocument(folder.maskTransform, width: plane.width, height: plane.height).inverted())
        return faces.map { box in
            let at = CGPoint(x: box.midX, y: box.midY).applying(toMask)
            let x = min(plane.width - 1, max(0, Int(at.x))), y = min(plane.height - 1, max(0, Int(at.y)))
            return Double(plane.data[y * plane.width + x]) / 255
        }
    }

    /// Sets how far each part goes and how its curves are shaped, without working anything out again: each part's opacity
    /// is its share of `options`, and a Curves part takes its curves from them. One undo step.
    /// `standalone` makes the change its own undo step; a slider being dragged opens one step for the whole drag instead.
    /// `old`, the options as they were a moment ago, limits the writing to what changed between the two. A part whose layer
    /// isn't at the opacity they give it was set by hand: the overall strength and the style turn it up and down in
    /// proportion, and only its own slider sets it. Its curves are written a channel at a time, by the settings that shape it.
    func setAutoPortraitStrength(_ options: AutoPortraitOptions, from old: AutoPortraitOptions? = nil, standalone: Bool = true) {
        guard canEditLayers, let folder = autoPortraitFolder, let document else { return }
        var changes: [ImageLayer] = []
        for layer in document.layers where layer.parentID == folder.id {
            guard let part = AutoPortraitPart.allCases.first(where: { layer.name.hasPrefix($0.mark) }) else { continue }
            var changed = layer
            changed.opacity = part.opacity(options)
            if let old {
                let before = part.opacity(old), isOwn = part.isOn(old) != part.isOn(options) || old.amount(part.amountPart) != options.amount(part.amountPart)
                if before == changed.opacity { changed.opacity = layer.opacity }
                else if !isOwn, before > 0, abs(layer.opacity - before) > 0.003 { changed.opacity = min(1, layer.opacity * changed.opacity / before) }
                // Hidden in the Layers panel, it counts as switched off, and switching it on shows it.
                if part.isOn(options), !part.isOn(old) { changed.isVisible = true }
            }
            if let channels = part.channels(options), var adjustment = layer.adjustment {
                let before = old.flatMap(part.channels)
                for (channel, points) in channels where before?[channel] != points { adjustment.curves.channels[channel] = points }
                changed.adjustment = adjustment
            }
            if abs(layer.opacity - changed.opacity) > 0.001 || changed.isVisible != layer.isVisible || changed.adjustment != layer.adjustment { changes.append(changed) }
        }
        if old?.style != options.style, PortraitRetouchNames.style(ofAutoFolder: folder.name) != nil, folder.name != PortraitRetouchNames.autoFolder(options.style) {
            var named = folder
            named.name = PortraitRetouchNames.autoFolder(options.style)
            changes.append(named)
        }
        RetouchSettingsMemory.shared.remember(options, for: folder.id)
        guard !changes.isEmpty else { return }
        if standalone { beginEdit(String(localized: "Auto Portrait Strength")) }
        for change in changes {
            if let index = self.document?.layers.firstIndex(where: { $0.id == change.id }) { self.document?.layers[index] = change }
        }
        if standalone { endEdit() }
    }

    /// The Brush set up on a part's mask, to paint it by hand: white adds to it, black (X) takes away.
    func paintAutoPortrait(_ part: AutoPortraitPart) {
        guard canEditLayers, let layer = autoPortraitLayer(part) else { return }
        setUpRetouchBrush(on: layer.id, mask: true)
        // A part's mask is a coverage to refine: a soft, faint brush builds it up.
        if tool == .brush { brushSettings.opacity = 0.35 }
    }

    /// Whether the project has the layer for `part`.
    func hasAutoPortraitPart(_ part: AutoPortraitPart) -> Bool { autoPortraitLayer(part) != nil }

    /// The layer the one-click retouch made for `part`: the one in its own folder, not another retouch's layer that begins
    /// with the same mark (the Set Up page's skin smoothing has Auto's).
    func autoPortraitLayer(_ part: AutoPortraitPart) -> ImageLayer? {
        guard let folder = autoPortraitFolder else { return nil }
        return document?.layers.last { $0.parentID == folder.id && $0.name.hasPrefix(part.mark) }
    }

    /// Shows or hides the one-click retouch, to compare with the photo as it was.
    func toggleAutoPortrait() {
        guard canEditLayers, let folder = autoPortraitFolder,
              let index = document?.layers.firstIndex(where: { $0.id == folder.id }) else { return }
        beginEdit(folder.isVisible ? "Hide Layer" : "Show Layer")
        document?.layers[index].isVisible.toggle()
        endEdit()
    }

    /// Takes the one-click retouch away.
    func removeAutoPortrait() {
        guard canEditLayers, let folder = autoPortraitFolder, let document else { return }
        let photo = retouchPhotoLayer?.id
        beginEdit(String(localized: "Remove Auto Portrait"))
        installRetouch(Self.taking(Self.withContents([folder.id], in: document.layers), outOf: document.layers), selecting: photo)
        endEdit()
    }
}

/// What the faces in a photo gave: the pixel layers and masks the parts are made from, worked out off the main thread.
nonisolated struct AutoPortraitBuild: @unchecked Sendable {
    var masks: FaceMaskSet
    var smooth: CGImage?
    var spot: CGImage?
    var tone: CGImage?
    var faceWidth: CGFloat
    var pores: CGImage? = nil
    /// The skin's color round the shine, for the shine to take back.
    var shineTone: CGImage? = nil
    /// How much fine texture the smoothed copy keeps of the skin's, 0…1 (nil without one).
    var textureKept: Double? = nil
    /// The body's skin beyond the faces, a gentler smoothed copy of the photo and its own evened color; nil when none shows, or
    /// it wasn't asked for.
    var body: BodySkin.Found? = nil
    var bodySmooth: CGImage? = nil
    var bodyTone: CGImage? = nil

    /// The faces' boxes in `image`'s own pixels (the masks hold them in the working pixels).
    func faceBoxes(in image: CGImage) -> [CGRect] {
        let scale = CGFloat(image.width) / CGFloat(max(1, masks.width))
        return masks.boxes.map { CGRect(x: $0.minX * scale, y: $0.minY * scale, width: $0.width * scale, height: $0.height * scale) }
    }

    /// `known`: the faces, for a picture whose faces needn't be looked for; `finders`, what tells its skin and the parts of a face.
    static func make(image: CGImage, deep: CGImage?, options: AutoPortraitOptions, known: [FaceLandmarks]? = nil, finders: PeopleParts.Finders = .init()) throws -> AutoPortraitBuild? {
        // The photo at the masks' size, for what is measured or averaged there.
        let size = FaceMasks.workingSize(image, side: 2560)
        // What doesn't wait on something else is worked out beside it: the people while the faces' masks are made, then the
        // copies of the photo beside the body's skin.
        let wantsBody = options.bodySmoothing || options.bodyTone || options.skinTone
        // What the landmarks have wrong of the lips and the eyes is put right by the same look at the picture as the body's skin is found by.
        let corrects = options.eyes || options.catchLight || options.teeth || options.lips
        let bodies = Later { wantsBody ? BodySkin.bodies(in: image) : [] }
        // And what color alone takes for the face's skin is taken out of it by that look.
        let isOnSkin = options.smoothing || options.blemishes || options.tone || options.glow || options.pores || options.deShine || options.wrinkles || options.dimension
        let seen = Later { () -> (skin: PeopleSegments?, people: BodySkin.People?) in
            guard wantsBody || corrects || isOnSkin else { return (nil, nil) }
            let segments = try BodySkin.segments(in: image, width: size.width, height: size.height, find: finders.segments)
            return (segments, wantsBody && segments == nil ? BodySkin.people(in: image) : nil)
        }
        let (first, more) = try known.map { faces in (faces, Later { [] }) } ?? finders.faces(image)
        guard !first.isEmpty else { return nil }
        let workPixels = try FaceMasks.workingPixels(image, width: size.width, height: size.height)
        func masksFor(_ faces: [FaceLandmarks], others: FaceMaskSet? = nil) throws -> FaceMaskSet? {
            try FaceMasks.masks(for: faces.map { $0.scaled(by: size.factor) }, over: workPixels, width: size.width, height: size.height,
                                includeShine: options.deShine, includeWrinkles: options.wrinkles, others: others)
        }
        let firstMasks = try masksFor(first), small = try more.value()
        guard var found = small.isEmpty ? firstMasks : try masksFor(small, others: firstMasks) else { return nil }
        let faces = (first + small).sorted { $0.bounds.midX < $1.bounds.midX }
        let faceWidth = faces.map(\.bounds.width).max() ?? CGFloat(image.width) / 4
        let framed = faces.compactMap { face in FaceFrame(face.scaled(by: size.factor)).map { (face: face, frame: $0) } }
        let near = Later { try seen.value().skin?.nearer(to: faces.map(\.bounds), in: image, find: finders.segments) }
        let strange = try found.keepToSkin(by: near.value(), places: framed.map { FacePlace(box: $0.face.scaled(by: size.factor).bounds, frame: $0.frame) }, pixels: workPixels)
        let masks = found
        var build = AutoPortraitBuild(masks: masks, smooth: nil, spot: nil, tone: nil, faceWidth: faceWidth)
        let scale = Double(masks.width) / Double(max(1, image.width))
        let frames = framed.map(\.frame)
        // Each face is worked on at its own size, and what is under it with it.
        let places = framed.map { FacePlace(box: $0.face.bounds, frame: $0.frame) }
        let faceSizes = FaceSizes(places, width: image.width, height: image.height, shown: masks.face.union(masks.skin)), hasSizes = !faceSizes.own.isEmpty
        let parts = Later { corrects ? finders.features(image, framed.map(\.face.bounds)) : [] }
        let corrected = Later { () -> FaceMaskSet in
            guard corrects, let found = try near.value() else { return masks }
            var result = masks
            try result.correct(by: found, faces: PeopleParts.KnownFace.all(framed.map(\.face), features: parts.value(), found, size: size), pixels: workPixels)
            return result
        }
        /// The largest face and those near it keep the least radii they always had; a smaller one's go lower, or they would be too much for it.
        @Sendable func isLarge(_ width: CGFloat) -> Bool { width >= faceWidth * FaceSizes.alike }
        @Sendable func field(_ skin: MaskPlane, _ sizes: FaceSizes, keepsFreckles: Bool = false, _ sigma: @escaping (Double) -> Double) throws -> CGImage? {
            try FaceMasks.skinColorField(pixels: workPixels, skin: skin, sizes: sizes, scale: scale, keepsFreckles: keepsFreckles, sigma: sigma, width: masks.width, height: masks.height)
        }
        let body = Later { () -> (BodySkin.Found, CGImage?)? in
            guard wantsBody else { return nil }
            let people = try seen.value().people
            let found = try BodySkin.find(segments: near.value(),
                                          pixels: workPixels, masks: masks, frames: frames, bodies: bodies.value,
                                          people: { try BodySkin.completed(people ?? BodySkin.people(in: image), in: image, faces: places) }) { index in
                (corrects ? try? parts.value()[index] : finders.features(image, [framed[index].face.bounds])[0]).flatMap { FaceFeatures($0, factor: 1) }?.agrees(with: framed[index].face) == true
            }
            guard var found else { return nil }
            if let strange { found.skin = found.skin.subtracting(strange); found.eased = found.eased.subtracting(strange) }
            // Averaged more broadly than the face's color, and over its skin too: the neck's goes over into the face's at the jaw.
            return (found, options.bodyTone ? try field(masks.skin.union(found.skin), FaceSizes(places, width: image.width, height: image.height, shown: found.skin), keepsFreckles: true) {
                max(2, $0 / 8)
            } : nil)
        }
        let spot = Later { () -> CGImage? in
            guard options.blemishes, masks.blemishes != nil else { return nil }
            // Smoothed hard over a spot's size, for the spots' mask to take from.
            var settings = SkinSmoothingSettings()
            settings.radius = nil
            settings.texture = 20
            settings.threshold = 70
            return try PortraitPixels.smoothed(image, deep: deep, largest: faceWidth, sizes: { faceSizes }, radius: {
                max(isLarge($0) ? 3 : 1.5, Double($0) / 40)
            }, settings: [settings])[0]
        }
        let tone = Later {
            // The skin's own color averaged broadly enough to dissolve blotches and redness, put back as color only. Only skin
            // goes into the average, so the lips, hair and background beside it don't tint the skin's edge.
            options.tone ? try field(masks.skin, faceSizes, keepsFreckles: true) { max(2, $0 / 14) } : nil
        }
        var settings = SkinSmoothingSettings()
        // All of it: how much shows is the layer's opacity.
        settings.amount = 100
        settings.texture = options.style.texture
        settings.threshold = options.style.threshold
        // The body's: more of its texture kept, and fainter edges, as fingers and tendons have.
        var bodySettings = settings
        bodySettings.texture = 100 - (100 - settings.texture) * 0.55
        bodySettings.threshold = settings.threshold * 0.75
        if options.smoothing || options.bodySmoothing {
            let wanted = (options.smoothing ? [settings] : []) + (options.bodySmoothing ? [bodySettings] : [])
            // Evened without the spots that are healed, as a large red one would leave the skin round it a little darker.
            let spots = options.blemishes ? masks.blemishes : nil
            let clean = try spots.map { try BlemishHealing.healed(deep ?? image, photo: deep ?? image, smoothed: nil, amount: 0, spots: $0, skin: masks.skin, pore: Double(faceWidth) / 100) }
            var copies = try PortraitPixels.evened(deep == nil ? clean ?? image : image, deep: deep.map { clean ?? $0 }, largest: faceWidth, sizes: {
                guard options.bodySmoothing, hasSizes, let found = try body.value()?.0 else { return faceSizes }
                return FaceSizes(places, width: image.width, height: image.height, shown: masks.face.union(masks.skin).union(found.skin))
            }, radius: {
                isLarge($0) ? PortraitPixels.smoothingRadius(faceWidth: $0, width: image.width, height: image.height) : PortraitPixels.ownSmoothingRadius(faceWidth: $0)
            }, settings: wanted)
            // The spots themselves are in it as they are: one kept after all, by hand or with the healing hidden, isn't smoothed away.
            if let spots { copies = try copies.map { try BlemishHealing.keeping(spots, of: deep ?? image, in: $0) } }
            if options.bodySmoothing { build.bodySmooth = copies.removeLast() }
            build.smooth = copies.first
        }
        if let smooth = build.smooth {
            // How much of the skin's fine texture is left in it, so a style that smooths too far can be held back.
            let sigma = max(1, Double(faceWidth) * scale * 0.006)
            let before = FaceMasks.textureEnergy(pixels: workPixels, skin: masks.skin, sigma: sigma, width: masks.width, height: masks.height)
            let after = FaceMasks.textureEnergy(pixels: try FaceMasks.workingPixels(smooth, width: masks.width, height: masks.height),
                                                skin: masks.skin, sigma: sigma, width: masks.width, height: masks.height)
            if before > 0 { build.textureKept = min(1, after / before) }
        }
        if options.pores {
            // The pores' own band flattened, from the smoothed skin when there is one, so the two add up.
            var settings = SkinSmoothingSettings()
            settings.texture = 0
            settings.threshold = 18
            // A 16-bit photo's smoothed copy is 16-bit too, and is worked on as that. This lies over the spots: they aren't in it either.
            let base = try build.smooth.map { smooth in
                try options.blemishes ? masks.blemishes.map { try BlemishHealing.healed(smooth, photo: smooth, smoothed: nil, amount: 0, spots: $0, skin: masks.skin, pore: Double(faceWidth) / 100) } ?? smooth : smooth
            }
            let baseDeep = base.map { $0.bitsPerComponent > 8 ? $0 : nil } ?? deep
            build.pores = try PortraitPixels.smoothed(base ?? image, deep: baseDeep, largest: faceWidth, sizes: { faceSizes },
                                                      radius: { max(isLarge($0) ? 1 : 0.5, Double($0) * 0.006) }, settings: [settings])[0]
        }
        if options.deShine {
            // The skin round the shine, without the shine itself.
            build.shineTone = try field(masks.skin.subtracting(masks.shine), faceSizes) { max(2, $0 * 0.2) }
        }
        // The spots themselves healed from the skin beside them, as it shows with the smoothing over it.
        if let copy = try spot.value(), let spots = masks.blemishes {
            build.spot = try BlemishHealing.healed(copy, photo: deep ?? image, smoothed: build.smooth, amount: AutoPortraitPart.smoothing.opacity(options),
                                                   spots: spots, skin: masks.skin, pore: Double(faceWidth) / 100)
        }
        build.tone = try tone.value()
        if let (found, color) = try body.value() { build.body = found; build.bodyTone = color } else { build.bodySmooth = nil }
        build.masks = try corrected.value()
        return build
    }

    /// A soft light over each face, as a radial filter would put it: a wide oval centered a little toward the side the light
    /// comes from (`angle`, degrees counterclockwise from the right), fading out smoothly and kept to the face and its edges.
    func relightMask(angle: Double) throws -> MaskPlane? {
        guard !masks.boxes.isEmpty else { return nil }
        let radians = angle * .pi / 180
        let widest = masks.boxes.map(\.width).max() ?? 0
        /// The light over `boxes`, kept to the faces' edges as softly as the widest of them wants.
        func light(over boxes: [CGRect]) throws -> MaskPlane {
            var plane = MaskPlane(width: masks.width, height: masks.height)
            for box in boxes {
                let center = CGPoint(x: box.midX + CGFloat(cos(radians)) * box.width * 0.55, y: box.midY - CGFloat(sin(radians)) * box.width * 0.55)
                plane = plane.union(try MaskPlane.ellipse(center: center, radiusX: box.width * 0.75, radiusY: box.height * 1.0, angle: 0,
                                                          width: masks.width, height: masks.height)
                    .blurred(sigma: Double(box.width) * 0.25))
            }
            return plane.multiplied(by: masks.face.blurred(sigma: max(2, Double(boxes.map(\.width).max() ?? 0) * 0.12)))
        }
        // The large faces together, each smaller one by itself.
        var plane = try light(over: masks.boxes.filter { $0.width >= widest * FaceSizes.alike })
        for box in masks.boxes where box.width < widest * FaceSizes.alike { plane = plane.union(try light(over: [box])) }
        return plane
    }

    /// The layers for `options`, bottom to top, not yet in a folder.
    /// `shares`: how much of each part each person takes, where they differ.
    @MainActor func layers(photo: ImageLayer, options: AutoPortraitOptions, shares: PersonShares? = nil) throws -> [ImageLayer] {
        let names = PortraitRetouchNames.self
        let photoSize = photo.asset.map { CGSize(width: $0.image.width, height: $0.image.height) } ?? .zero
        // Several parts can have the same shares.
        var maps: [[Double]: MaskPlane] = [:], bodyMaps = maps
        func mask(_ plane: MaskPlane, _ part: AutoPortraitPart) throws -> LayerMask {
            var plane = plane
            if let shares, let values = shares.parts[part.amountPart] {
                let isBody = [.bodySmoothing, .bodyTone, .skinTone].contains(part), known = isBody ? bodyMaps[values] : maps[values]
                if let map = try known ?? shares.map(values, over: photoSize, width: plane.width, height: plane.height, bodies: isBody ? body?.bodies ?? [] : []) {
                    plane = plane.multiplied(by: map)
                    if isBody { bodyMaps[values] = map } else { maps[values] = map }
                }
            }
            // At the working size, stretched over its layer, which lies on the photo: a mask is soft, so it loses nothing.
            return LayerMask(asset: try LayerMask.asset(from: try plane.image(width: plane.width, height: plane.height)))
        }
        func asset(_ image: CGImage, name: String) throws -> ImportedImage {
            image.bitsPerComponent > 8 ? try DeepLayer.asset(image, name: name)
                : ImportedImage(image: image, thumbnail: try PixelAdjust.thumbnail(of: image), name: name)
        }
        func pixels(_ image: CGImage, name: String, part: AutoPortraitPart, blend: LayerBlendMode, plane: MaskPlane) throws -> ImageLayer {
            ImageLayer(id: UUID(), asset: try asset(image, name: name), name: name, isVisible: true, transform: photo.transform,
                       opacity: part.opacity(options), blendMode: blend, mask: try mask(plane, part))
        }
        func curves(_ name: String, part: AutoPortraitPart, blend: LayerBlendMode = .normal, plane: MaskPlane,
                    channels: [Int: [CurvePoint]]) throws -> ImageLayer {
            var layer = ImageLayer(name: name, over: photo, canvas: photo.transform.size)
            var adjustment = LayerAdjustment(kind: .curves)
            for (channel, points) in channels { adjustment.curves.channels[channel] = points }
            layer.adjustment = adjustment
            layer.blendMode = blend
            layer.opacity = part.opacity(options)
            layer.mask = try mask(plane, part)
            return layer
        }
        var result: [ImageLayer] = []
        func curvesPart(_ name: String, _ part: AutoPortraitPart, _ plane: MaskPlane) throws {
            guard let channels = part.channels(options) else { return }
            result.append(try curves(name, part: part, blend: part.blend, plane: plane, channels: channels))
        }
        if options.smoothing, let smooth = self.smooth {
            result.append(try pixels(smooth, name: names.autoSmoothing, part: .smoothing, blend: .normal, plane: masks.skin))
        }
        if options.bodySmoothing, let smooth = bodySmooth, let body {
            result.append(try pixels(smooth, name: names.bodySmoothing, part: .bodySmoothing, blend: .normal, plane: body.eased))
        }
        if options.blemishes, let spot = self.spot, let spots = masks.blemishes {
            result.append(try pixels(spot, name: names.blemishes, part: .blemishes, blend: .normal, plane: spots))
        }
        if options.pores, let pores = self.pores {
            result.append(try pixels(pores, name: names.pores, part: .pores, blend: .normal, plane: masks.skin))
        }
        if options.tone, let tone = self.tone {
            result.append(try pixels(tone, name: names.tone, part: .tone, blend: .color, plane: masks.skin))
        }
        if options.bodyTone, let tone = bodyTone, let body {
            result.append(try pixels(tone, name: names.bodyTone, part: .bodyTone, blend: .color, plane: body.eased))
        }
        if options.deShine, !masks.shine.isEmpty {
            // Its whites pulled down, its color taken back to the skin about it: low frequency only, as pointwise layers are.
            try curvesPart(names.deShine, .deShine, masks.shine)
            if let tone = shineTone { result.append(try pixels(tone, name: names.deShineTone, part: .deShineTone, blend: .color, plane: masks.shine)) }
        }
        if options.wrinkles, !masks.wrinkles.isEmpty { try curvesPart(names.wrinkles, .wrinkles, masks.wrinkles) }
        if options.glow { try curvesPart(names.glow, .glow, masks.skin) }
        // The face's skin and the body's, which add up to all of it at the jaw.
        if options.skinTone { try curvesPart(names.skinTone, .skinTone, body.map { masks.skin.adding($0.skin) } ?? masks.skin) }
        if options.relight, let radial = try relightMask(angle: options.relightAngle) {
            try curvesPart(names.relight, .relight, radial)
            try curvesPart(names.relightTint, .relightTint, radial)
        }
        if options.dimension {
            try curvesPart(names.highlights, .highlights, masks.highlights)
            try curvesPart(names.contour, .contour, masks.rim)
        }
        if options.brows { try curvesPart(names.brows, .brows, masks.brows) }
        if options.eyes {
            try curvesPart(names.underEyes, .underEyes, masks.underEyes)
            try curvesPart(names.eyeWhites, .eyeWhites, masks.eyeWhites)
            try curvesPart(names.iris, .irises, masks.irises)
        }
        if options.catchLight { try curvesPart(names.catchLight, .catchLight, masks.catchlights) }
        if options.teeth, let teeth = masks.teeth { try curvesPart(names.teeth, .teeth, teeth) }
        if options.lips { try curvesPart(names.lips, .lips, masks.lips) }
        return result
    }
}

/// Each face's share of a retouch, as a mask for the retouch's folder.
nonisolated enum AutoPortraitFaces {
    /// How much each person in the photo takes, as gray: `shares` for `faces` (boxes in the photo's pixels, `pixelSize`), told
    /// apart as a recipe's versions tell the people apart, so one turned down leaves the next one as they are; over the photo,
    /// as the parts' own masks are. Small: it is all soft edges. Nil when every share is 1.
    static func shareMask(faces: [CGRect], shares: [Double], pixelSize: CGSize) throws -> MaskPlane? {
        guard faces.count == shares.count, let least = faces.map(\.width).min(), pixelSize.width >= 1, pixelSize.height >= 1 else { return nil }
        // Twenty pixels to the smallest face at the least, or its edge would reach across it.
        let longest = max(pixelSize.width, pixelSize.height), scale = min(1, min(2560, max(640, longest * 20 / max(1, least))) / longest)
        return try PersonShares(faces: faces).map(shares, over: pixelSize, width: max(1, Int((pixelSize.width * scale).rounded())),
                                                  height: max(1, Int((pixelSize.height * scale).rounded())))
    }
}

/// The masks a retouch's build made, by the layer each went on: how the next Update tells a mask left as it was made (to
/// be made afresh, as the face may have been reshaped since) from one painted on since (the user's, to keep). For this
/// session only: in a project opened again, every mask counts as painted.
@MainActor final class RetouchMaskMemory {
    static let shared = RetouchMaskMemory()
    private final class Made {
        weak var image: CGImage?
        init(_ image: CGImage) { self.image = image }
    }
    private var made: [UUID: Made] = [:]

    /// `layers`' masks are as a build has just made them.
    func remember(_ layers: [ImageLayer]) {
        for layer in layers {
            if let image = layer.mask?.asset.image { made[layer.id] = Made(image) }
        }
        made = made.filter { $0.value.image != nil }
    }

    /// Whether `layer`'s mask is still the one a build gave it.
    func isAsMade(_ layer: ImageLayer) -> Bool {
        guard let image = layer.mask?.asset.image, let known = made[layer.id]?.image else { return false }
        return known === image
    }
}

/// Work under way beside the caller's own, for its answer to be waited on when it is needed.
nonisolated final class Later<Value>: @unchecked Sendable {
    private let done = DispatchGroup()
    private var result: Result<Value, Error>?

    init(_ work: @escaping @Sendable () throws -> Value) {
        DispatchQueue.global(qos: .userInitiated).async(group: done) { self.result = Result { try work() } }
    }

    func value() throws -> Value {
        done.wait()
        return try result!.get()
    }
}
