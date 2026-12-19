import AppKit
import Combine
import CoreGraphics

/// How the one-click retouch leans: how much skin texture stays and how far each part goes at the same strength.
nonisolated enum AutoPortraitStyle: String, CaseIterable, Sendable {
    case natural = "Natural", refined = "Refined", glam = "Glam"
    var title: String { rawValue.localized }
    /// Skin smoothing's pores kept, 0–100, and its edge threshold.
    var texture: Double { self == .natural ? 85 : self == .refined ? 62 : 38 }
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
    /// Each part's own amount, 0–100 (100 when absent), on top of the overall strength: the Pro page's sliders.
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

    func amount(_ part: AutoPortraitPart) -> Double { min(100, max(0, amounts[part] ?? 100)) }
}

nonisolated enum AutoPortraitPart: CaseIterable, Sendable {
    case smoothing, blemishes, tone, glow, eyeWhites, irises, underEyes, teeth, lips, brows, highlights, contour, catchLight, relight, relightTint
    case deShine, deShineTone, pores, wrinkles, skinTone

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
        return min(1, max(0, share * options.style.reach * options.strength / 100 * options.amount(amountPart) / 100))
    }

    /// The blend the part's layer uses.
    var blend: LayerBlendMode {
        switch self {
        case .tone, .deShineTone: .color
        case .glow, .underEyes, .brows, .highlights, .contour, .relight, .deShine, .wrinkles: .luminosity
        default: .normal
        }
    }

    /// The curves of a part made of a Curves layer, by channel (0 the whole, 1 red, 2 green, 3 blue); nil for the parts that
    /// are pixels. The layer's curves are read from here whenever it's made or tuned.
    func channels(_ o: AutoPortraitOptions) -> [Int: [CurvePoint]]? {
        typealias C = AutoPortraitCurves
        switch self {
        case .smoothing, .blemishes, .tone, .deShineTone, .pores: return nil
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
         deShineToneMark, poresMark, wrinklesMark, skinToneMark, backgroundBlurMark] + MakeupPart.allCases.map(\.mark)
    }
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
    /// The faces the last build found, as boxes in the photo's pixels from left to right, and the photo they were found in:
    /// what the panel lists to set each face's share by. Forgotten with the photo.
    @Published private(set) var faces: [CGRect] = []
    private weak var facesImage: CGImage?

    func remember(faces: [CGRect], in image: CGImage) {
        self.faces = faces.sorted { $0.midX < $1.midX }
        facesImage = image
    }

    /// The remembered faces, if they are `image`'s.
    func faces(in image: CGImage?) -> [CGRect] { image != nil && facesImage === image ? faces : [] }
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
    @discardableResult
    func buildAutoPortrait(_ options: AutoPortraitOptions, rebuild: Bool = true) async -> Bool {
        guard canBuildPortraitRetouch, let document else {
            brushError = String(localized: "Finish what’s in progress, and open a photo, then try again.")
            return false
        }
        commitTransform()
        guard let photo = retouchPhotoLayer.map(pixelEditingLayer(for:)), let image = photo.asset?.image else {
            brushError = String(localized: "Auto Portrait works from the photo’s layer. Select it and try again.")
            return false
        }
        let names = PortraitRetouchNames.self
        var deep: CGImage?
        do {
            if let asset = photo.asset, let wide = try DeepLayer.flattened(asset), !DeepLayer.isHDR(wide) { deep = wide }
        } catch { brushError = error.localizedDescription; return false }
        let wanted = options, wide = deep
        isProjectBusy = true
        brushError = nil
        let built: Result<AutoPortraitBuild?, Error> = await Task.detached(priority: .userInitiated) {
            Result { try AutoPortraitBuild.make(image: image, deep: wide, options: wanted) }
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
        guard canEditLayers, let current = self.document, current.id == document.id,
              let now = current.layers.first(where: { $0.id == photo.id }), pixelEditTargetMatches(now, original: photo) else {
            brushError = String(localized: "The photo changed while the faces were being found. Try again.")
            return false
        }
        // A style that smooths past what the skin can bear is held back, so it never comes out airbrushed.
        var options = options
        AutoPortraitReport.shared.note = nil
        AutoPortraitReport.shared.heldSmoothing = nil
        if options.smoothing, let kept = made.textureKept, kept < 0.999 {
            let wanted = AutoPortraitPart.smoothing.opacity(options)
            if 1 - wanted * (1 - kept) < AutoPortraitReport.textureFloor {
                let allowed = (1 - AutoPortraitReport.textureFloor) / (1 - kept)
                let base = AutoPortraitPart.smoothing.share * options.style.reach * options.strength / 100
                if base > 0 {
                    let held = min(options.amount(.smoothing), allowed / base * 100)
                    options.amounts[.smoothing] = held
                    AutoPortraitReport.shared.heldSmoothing = held
                    AutoPortraitReport.shared.note = String(localized: "Skin smoothing was held back so the skin keeps its texture.")
                }
            }
        }
        AutoPortraitReport.shared.remember(faces: made.faceBoxes(in: image), in: image)
        do {
            var layers = current.layers
            if !rebuild, let existing = autoPortraitFolder, existing.parentID == photo.parentID {
                // The parts switched on, as they'd be made now. One switched off is left as it is, hidden, until it's on again.
                let parts = try made.layers(photo: photo, canvas: current.size, options: options)
                layers = Self.refreshedRetouch(layers, folder: existing.id, parts: parts, marks: AutoPortraitPart.allCases.map(\.mark),
                                               freshPixels: true, asMade: RetouchMaskMemory.shared.isAsMade)
                // Switched off is hidden, and switched back on shows again at its share; anything else keeps the opacity it has.
                for index in layers.indices where layers[index].parentID == existing.id {
                    guard let part = AutoPortraitPart.allCases.first(where: { layers[index].name.hasPrefix($0.mark) }) else { continue }
                    if !part.isOn(options) { layers[index].opacity = 0 } else if layers[index].opacity == 0 { layers[index].opacity = part.opacity(options) }
                }
                guard (try? LayerHierarchy.validate(layers.map(\.hierarchyRecord))) != nil, layers.count <= 10_000 else { throw ProjectError.invalid }
                finishOpacityEdit()
                beginEdit(String(localized: "Auto Portrait"))
                self.document?.layers = layers
                endEdit()
                RetouchMaskMemory.shared.remember(layers.filter { layer in parts.contains { $0.mask?.asset.image === layer.mask?.asset.image } })
                return true
            }
            // What an earlier run made for the photo goes; the new parts take its place. One on the other side of a stamp
            // is another photo's, and stays.
            let old = layers.filter { $0.isGroup && $0.name.hasPrefix(names.autoMark) && Self.retouch($0, isOf: photo, in: layers) }.map(\.id)
            if !old.isEmpty {
                func isInside(_ layer: ImageLayer, _ folder: UUID) -> Bool {
                    var parent = layer.parentID, depth = 0
                    while let id = parent, depth < 64 {
                        if id == folder { return true }
                        parent = layers.first { $0.id == id }?.parentID
                        depth += 1
                    }
                    return false
                }
                // Found first: `isInside` reads the layers, which can't go on while they are being taken out.
                let gone = Set(layers.filter { layer in old.contains(layer.id) || old.contains { isInside(layer, $0) } }.map(\.id))
                layers.removeAll { gone.contains($0.id) }
            }
            let parent = photo.parentID
            var folder = ImageLayer(name: names.autoFolder, blankSize: current.size)
            folder.isGroup = true
            folder.parentID = parent
            let children = try made.layers(photo: photo, canvas: current.size, options: options).map { layer -> ImageLayer in
                var layer = layer; layer.parentID = folder.id; return layer
            }
            // Above the photo, and above the whole of a Frequency Separation folder stacked on it (its children too).
            let index = Self.retouchInsertionIndex(in: layers, photo: photo, above: [names.frequencyMark])
            layers.insert(contentsOf: [folder] + children, at: index)
            guard (try? LayerHierarchy.validate(layers.map(\.hierarchyRecord))) != nil, layers.count <= 10_000 else { throw ProjectError.invalid }
            finishOpacityEdit()
            beginEdit(String(localized: "Auto Portrait"))
            self.document?.layers = layers
            collapsedGroupIDs.remove(folder.id)
            endEdit()
            RetouchMaskMemory.shared.remember(children)
            return true
        } catch { brushError = error.localizedDescription; return false }
    }

    /// Where a retouch folder goes in `layers`: just above `photo`, and above the whole of each folder marked by one of
    /// `marks` that sits beside it (the folder and everything inside it, as `insertPortraitRetouch` places its parts).
    static func retouchInsertionIndex(in layers: [ImageLayer], photo: ImageLayer, above marks: [String]) -> Int {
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
        var index = end(of: photo.id)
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
                if let mask = part.mask, asMade(result[index]) { result[index].mask = mask }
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

    /// The faces the one-click retouch found in the photo it sits on, as boxes in the photo's pixels from left to right:
    /// empty until it has been run on this photo in this session.
    var autoPortraitFaces: [CGRect] {
        guard hasAutoPortrait, let photo = retouchPhotoLayer else { return [] }
        return AutoPortraitReport.shared.faces(in: photo.asset?.image)
    }

    /// Each face's share of the retouch, 0…1 in the order of `autoPortraitFaces`: 1 is all of it, 0 leaves that face as it
    /// was. Kept as the folder's own mask — white but for a soft oval round each face that's turned down — so every part's
    /// own mask stays as it was painted. All at 1, the folder has no mask. One undo step, or part of the open one when
    /// `standalone` is false.
    func setAutoPortraitFaceShares(_ shares: [Double], standalone: Bool = true) {
        guard canEditLayers, let folder = autoPortraitFolder, let document, let photo = retouchPhotoLayer,
              let image = photo.asset?.image,
              let index = document.layers.firstIndex(where: { $0.id == folder.id }) else { return }
        let faces = AutoPortraitReport.shared.faces(in: image)
        guard !faces.isEmpty, shares.count == faces.count else { return }
        // As the mask already has them (the panel sets what it has just read back as it opens): nothing to do.
        let current = autoPortraitFaceShares
        guard current.count != shares.count || zip(current, shares).contains(where: { abs($0 - min(1, max(0, $1))) > 0.006 }) else { return }
        var mask: LayerMask?
        do {
            if let plane = try AutoPortraitFaces.shareMask(faces: faces, shares: shares, pixelSize: CGSize(width: image.width, height: image.height),
                                                           photo: photo.transform, canvas: document.size) {
                mask = LayerMask(asset: try LayerMask.asset(from: try plane.image(width: plane.width, height: plane.height)),
                                 placement: LayerTransform(origin: .zero, size: document.size), isLinked: false)
            }
        } catch { brushError = error.localizedDescription; return }
        guard mask != nil || folder.mask != nil else { return }
        if standalone { beginEdit(String(localized: "Auto Portrait Faces")) }
        self.document?.layers[index].mask = mask
        if standalone { endEdit() }
    }

    /// Each face's share as the folder's mask holds it now, read at the middle of each face; all 1 without a mask.
    var autoPortraitFaceShares: [Double] {
        let faces = autoPortraitFaces
        guard let folder = autoPortraitFolder, let photo = retouchPhotoLayer, let image = photo.asset?.image, let document,
              let mask = folder.mask?.asset.image, !faces.isEmpty else { return faces.map { _ in 1 } }
        guard let plane = try? FaceMasks.plane(of: mask, width: mask.width, height: mask.height) else { return faces.map { _ in 1 } }
        let toDocument = BrushRaster.pixelToDocument(photo.transform, width: image.width, height: image.height)
        return faces.map { box in
            let at = CGPoint(x: box.midX, y: box.midY).applying(toDocument)
            let x = min(plane.width - 1, max(0, Int(at.x / max(1, document.size.width) * CGFloat(plane.width))))
            let y = min(plane.height - 1, max(0, Int(at.y / max(1, document.size.height) * CGFloat(plane.height))))
            return Double(plane.data[y * plane.width + x]) / 255
        }
    }

    /// Sets how far each part goes and how its curves are shaped, without working anything out again: each part's opacity
    /// is its share of `options`, and a Curves part takes its curves from them. One undo step.
    /// `standalone` makes the change its own undo step; a slider being dragged opens one step for the whole drag instead.
    /// `old`, the options the panel had a moment ago, limits the writing to the parts that changed between the two: the panel
    /// starts at its defaults whatever the project holds, so a nudge to one slider must not reset the rest of what was tuned.
    func setAutoPortraitStrength(_ options: AutoPortraitOptions, from old: AutoPortraitOptions? = nil, standalone: Bool = true) {
        guard canEditLayers, let folder = autoPortraitFolder, let document else { return }
        let children = document.layers.filter { $0.parentID == folder.id }
        func part(_ layer: ImageLayer) -> AutoPortraitPart? { AutoPortraitPart.allCases.first { layer.name.hasPrefix($0.mark) } }
        var changes: [(id: UUID, opacity: Double, adjustment: LayerAdjustment?)] = []
        for layer in children {
            guard let part = part(layer) else { continue }
            if let old, part.opacity(old) == part.opacity(options), part.channels(old) == part.channels(options) { continue }
            let opacity = part.opacity(options)
            var adjustment = layer.adjustment
            if let channels = part.channels(options), var current = adjustment {
                for (channel, points) in channels { current.curves.channels[channel] = points }
                adjustment = current
            }
            if abs(layer.opacity - opacity) > 0.001 || adjustment != layer.adjustment { changes.append((layer.id, opacity, adjustment)) }
        }
        guard !changes.isEmpty else { return }
        if standalone { beginEdit(String(localized: "Auto Portrait Strength")) }
        for change in changes {
            guard let index = self.document?.layers.firstIndex(where: { $0.id == change.id }) else { continue }
            self.document?.layers[index].opacity = change.opacity
            if let adjustment = change.adjustment { self.document?.layers[index].adjustment = adjustment }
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
        var layers = document.layers
        func isInside(_ layer: ImageLayer) -> Bool {
            var parent = layer.parentID, depth = 0
            while let id = parent, depth < 64 {
                if id == folder.id { return true }
                parent = layers.first { $0.id == id }?.parentID
                depth += 1
            }
            return false
        }
        // Found first: `isInside` reads the layers, which can't go on while they are being taken out.
        let gone = Set(layers.filter { $0.id == folder.id || isInside($0) }.map(\.id))
        layers.removeAll { gone.contains($0.id) }
        beginEdit(String(localized: "Remove Auto Portrait"))
        self.document?.layers = layers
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
    /// The person's skin, the faces' and the body's, for the skin tone; nil when it wasn't asked for.
    var bodySkin: MaskPlane? = nil

    /// The faces' boxes in `image`'s own pixels (the masks hold them in the working pixels).
    func faceBoxes(in image: CGImage) -> [CGRect] {
        let scale = CGFloat(image.width) / CGFloat(max(1, masks.width))
        return masks.boxes.map { CGRect(x: $0.minX * scale, y: $0.minY * scale, width: $0.width * scale, height: $0.height * scale) }
    }

    static func make(image: CGImage, deep: CGImage?, options: AutoPortraitOptions) throws -> AutoPortraitBuild? {
        let faces = try FaceDetection.faces(in: image)
        guard !faces.isEmpty, let masks = try FaceMasks.masks(for: faces, in: image, workSide: 2560, includeShine: options.deShine, includeWrinkles: options.wrinkles) else { return nil }
        let faceWidth = faces.map(\.bounds.width).max() ?? CGFloat(image.width) / 4
        var build = AutoPortraitBuild(masks: masks, smooth: nil, spot: nil, tone: nil, faceWidth: faceWidth)
        // The photo at the masks' size, for what is measured or averaged there.
        let scale = Double(masks.width) / Double(max(1, image.width))
        let workPixels = try FaceMasks.workingPixels(image, width: masks.width, height: masks.height)
        if options.smoothing {
            let radius = PortraitPixels.smoothingRadius(faceWidth: faceWidth, width: image.width, height: image.height)
            var settings = SkinSmoothingSettings()
            settings.texture = options.style.texture
            settings.threshold = options.style.threshold
            let smooth = try PortraitPixels.smoothed(image, deep: deep, radius: radius, settings: settings)
            build.smooth = smooth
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
            // A 16-bit photo's smoothed copy is 16-bit too, and is worked on as that.
            let base = build.smooth
            let baseDeep = base.map { $0.bitsPerComponent > 8 ? $0 : nil } ?? deep
            build.pores = try PortraitPixels.smoothed(base ?? image, deep: baseDeep, radius: max(1, Double(faceWidth) * 0.006),
                                                      settings: settings)
        }
        if options.blemishes, masks.blemishes != nil {
            // Smoothed hard over a spot's size, for the spots' mask to take from.
            var settings = SkinSmoothingSettings()
            settings.radius = nil
            settings.texture = 20
            settings.threshold = 70
            let radius = max(3, Double(faceWidth) / 40)
            build.spot = try PortraitPixels.smoothed(image, deep: deep, radius: radius, settings: settings)
        }
        if options.tone {
            // The skin's own color averaged broadly enough to dissolve blotches and redness, put back as color only. Only skin
            // goes into the average, so the lips, hair and background beside it don't tint the skin's edge.
            build.tone = try FaceMasks.skinColorField(pixels: workPixels, skin: masks.skin, sigma: max(2, Double(faceWidth) * scale / 14),
                                                      width: masks.width, height: masks.height)
        }
        if options.skinTone {
            // The face's skin, and with a person found, whatever else of them has its color: neck, arms, hands.
            if let person = try? PortraitLookMasks.person(in: image) {
                build.bodySkin = FaceMasks.bodySkin(pixels: workPixels, skin: masks.skin,
                                                    person: try FaceMasks.plane(of: person, width: masks.width, height: masks.height),
                                                    frames: faces.compactMap { FaceFrame($0.scaled(by: CGFloat(scale))) },
                                                    width: masks.width, height: masks.height)
            } else {
                build.bodySkin = masks.skin
            }
        }
        if options.deShine {
            // The skin round the shine, without the shine itself.
            build.shineTone = try FaceMasks.skinColorField(pixels: workPixels, skin: masks.skin.subtracting(masks.shine),
                                                           sigma: max(2, Double(faceWidth) * scale * 0.2), width: masks.width, height: masks.height)
        }
        return build
    }

    /// A soft light over each face, as a radial filter would put it: a wide oval centered a little toward the side the light
    /// comes from (`angle`, degrees counterclockwise from the right), fading out smoothly and kept to the face and its edges.
    func relightMask(angle: Double) throws -> MaskPlane? {
        guard !masks.boxes.isEmpty else { return nil }
        let radians = angle * .pi / 180
        var plane = MaskPlane(width: masks.width, height: masks.height)
        var widest: CGFloat = 0
        for box in masks.boxes {
            let center = CGPoint(x: box.midX + CGFloat(cos(radians)) * box.width * 0.55, y: box.midY - CGFloat(sin(radians)) * box.width * 0.55)
            plane = plane.union(try MaskPlane.ellipse(center: center, radiusX: box.width * 0.75, radiusY: box.height * 1.0, angle: 0,
                                                      width: masks.width, height: masks.height)
                .blurred(sigma: Double(box.width) * 0.25))
            widest = max(widest, box.width)
        }
        return plane.multiplied(by: masks.face.blurred(sigma: max(2, Double(widest) * 0.12)))
    }

    /// The layers for `options`, bottom to top, not yet in a folder.
    @MainActor func layers(photo: ImageLayer, canvas: CGSize, options: AutoPortraitOptions) throws -> [ImageLayer] {
        let names = PortraitRetouchNames.self
        func mask(_ plane: MaskPlane) throws -> LayerMask {
            // At the working size, stretched over the photo's place: a mask is soft, so it loses nothing.
            let image = try plane.image(width: plane.width, height: plane.height)
            return LayerMask(asset: try LayerMask.asset(from: image), placement: photo.transform, isLinked: false)
        }
        func asset(_ image: CGImage, name: String) throws -> ImportedImage {
            image.bitsPerComponent > 8 ? try DeepLayer.asset(image, name: name)
                : ImportedImage(image: image, thumbnail: try PixelAdjust.thumbnail(of: image), name: name)
        }
        func pixels(_ image: CGImage, name: String, part: AutoPortraitPart, blend: LayerBlendMode, plane: MaskPlane) throws -> ImageLayer {
            ImageLayer(id: UUID(), asset: try asset(image, name: name), name: name, isVisible: true, transform: photo.transform,
                       opacity: part.opacity(options), blendMode: blend, mask: try mask(plane))
        }
        func curves(_ name: String, part: AutoPortraitPart, blend: LayerBlendMode = .normal, plane: MaskPlane,
                    channels: [Int: [CurvePoint]]) throws -> ImageLayer {
            var layer = ImageLayer(name: name, blankSize: canvas)
            var adjustment = LayerAdjustment(kind: .curves)
            for (channel, points) in channels { adjustment.curves.channels[channel] = points }
            layer.adjustment = adjustment
            layer.blendMode = blend
            layer.opacity = part.opacity(options)
            layer.mask = try mask(plane)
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
        if options.blemishes, let spot = self.spot, let spots = masks.blemishes {
            result.append(try pixels(spot, name: names.blemishes, part: .blemishes, blend: .normal, plane: spots))
        }
        if options.pores, let pores = self.pores {
            result.append(try pixels(pores, name: names.pores, part: .pores, blend: .normal, plane: masks.skin))
        }
        if options.tone, let tone = self.tone {
            result.append(try pixels(tone, name: names.tone, part: .tone, blend: .color, plane: masks.skin))
        }
        if options.deShine, !masks.shine.isEmpty {
            // Its whites pulled down, its color taken back to the skin about it: low frequency only, as pointwise layers are.
            try curvesPart(names.deShine, .deShine, masks.shine)
            if let tone = shineTone { result.append(try pixels(tone, name: names.deShineTone, part: .deShineTone, blend: .color, plane: masks.shine)) }
        }
        if options.wrinkles, !masks.wrinkles.isEmpty { try curvesPart(names.wrinkles, .wrinkles, masks.wrinkles) }
        if options.glow { try curvesPart(names.glow, .glow, masks.skin) }
        if options.skinTone { try curvesPart(names.skinTone, .skinTone, bodySkin ?? masks.skin) }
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
    /// White, but for a soft oval round each of `faces` (boxes in the photo's pixels, `pixelSize`) whose share is under 1,
    /// gray to that share; in the document's own frame (`canvas`), the photo placed by `photo`. Small: it is all soft
    /// edges. Nil when every share is 1.
    static func shareMask(faces: [CGRect], shares: [Double], pixelSize: CGSize, photo: LayerTransform, canvas: CGSize) throws -> MaskPlane? {
        guard faces.count == shares.count, shares.contains(where: { $0 < 0.999 }), canvas.width >= 1, canvas.height >= 1 else { return nil }
        let scale = min(1, 640 / max(canvas.width, canvas.height))
        let width = max(1, Int((canvas.width * scale).rounded())), height = max(1, Int((canvas.height * scale).rounded()))
        let toDocument = BrushRaster.pixelToDocument(photo, width: Int(pixelSize.width), height: Int(pixelSize.height))
        var plane = MaskPlane(width: width, height: height)
        plane.data = [UInt8](repeating: 255, count: width * height)
        for (box, share) in zip(faces, shares) where share < 0.999 {
            // The box holds the face from brows to chin: the oval takes in the forehead, the hair's edge and the jaw.
            let middle = CGPoint(x: box.midX, y: box.midY - box.height * 0.12).applying(toDocument)
            let edge = CGPoint(x: box.maxX, y: box.midY - box.height * 0.12).applying(toDocument)
            let half = hypot(edge.x - middle.x, edge.y - middle.y) * scale
            let center = CGPoint(x: middle.x * scale, y: middle.y * scale)
            let oval = try MaskPlane.ellipse(center: center, radiusX: max(1, half * 1.5), radiusY: max(1, half * 1.9),
                                             angle: atan2(edge.y - middle.y, edge.x - middle.x), width: width, height: height)
                .blurred(sigma: max(0.8, Double(half) * 0.3))
            let cut = 1 - min(1, max(0, share))
            for i in 0..<plane.data.count where oval.data[i] > 0 {
                plane.data[i] = UInt8((Double(plane.data[i]) * (1 - cut * Double(oval.data[i]) / 255)).rounded())
            }
        }
        return plane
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
