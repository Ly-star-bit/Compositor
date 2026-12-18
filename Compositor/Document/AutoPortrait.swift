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

    func amount(_ part: AutoPortraitPart) -> Double { min(100, max(0, amounts[part] ?? 100)) }
}

nonisolated enum AutoPortraitPart: CaseIterable, Sendable {
    case smoothing, blemishes, tone, glow, eyeWhites, irises, underEyes, teeth, lips, brows, highlights, contour, catchLight, relight, relightTint
    case deShine, deShineTone, pores, wrinkles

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
         deShineToneMark, poresMark, wrinklesMark] + MakeupPart.allCases.map(\.mark)
    }
    static let wrinklesMark = "〰️"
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
}

extension EditorSession {
    /// The top folder the one-click retouch made, if the project has one.
    var autoPortraitFolder: ImageLayer? { document?.layers.last { $0.isGroup && $0.name.hasPrefix(PortraitRetouchNames.autoMark) } }

    var hasAutoPortrait: Bool { autoPortraitFolder != nil }

    var isAutoPortraitShown: Bool { autoPortraitFolder?.isVisible ?? false }

    /// The one-click retouch: finds the faces, makes their masks, and lays a folder of parts above the photo as one
    /// undo step. Run again, it replaces what it made before.
    @discardableResult
    func buildAutoPortrait(_ options: AutoPortraitOptions) async -> Bool {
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
        do {
            var layers = current.layers
            // What an earlier run made goes; the new parts take its place.
            let old = layers.filter { $0.isGroup && $0.name.hasPrefix(names.autoMark) }.map(\.id)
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
                layers.removeAll { layer in old.contains(layer.id) || old.contains { isInside(layer, $0) } }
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
            if let folder = layers.last(where: { $0.isGroup && $0.name.hasPrefix(mark) && $0.parentID == photo.parentID }) {
                index = max(index, end(of: folder.id))
            }
        }
        return index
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
        layers.removeAll { $0.id == folder.id || isInside($0) }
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
