import Combine
import CoreGraphics
import Foundation

// What the project holds of a portrait retouch, read back from its layers as the settings the panel shows: their opacities,
// curves, colors and names. A setting that isn't in the layers comes from what the last build or slider left.

/// The settings each retouch was last given, by the folder (or the blur's layer) it is. The layers have the last word: this
/// is for what they can't say, such as a part switched on that waits for the next Update. For this run of the app only.
@MainActor final class RetouchSettingsMemory {
    static let shared = RetouchSettingsMemory()
    private(set) var auto: [UUID: AutoPortraitOptions] = [:]
    private(set) var makeup: [UUID: MakeupOptions] = [:]
    private(set) var blur: [UUID: BackgroundBlurSettings] = [:]
    /// The Skin Smoothing amount the texture guard put on: not the person's own choice, so the next build starts from the
    /// full amount again unless they've changed it since.
    private(set) var heldSmoothing: [UUID: Double] = [:]
    /// What each person takes of them, where a recipe treated people apart: for the next Update to do so too.
    private(set) var autoShares: [UUID: PersonShares] = [:]
    private(set) var makeupShares: [UUID: PersonShares] = [:]

    func remember(_ options: AutoPortraitOptions, for folder: UUID) { auto[folder] = options }
    func remember(_ options: MakeupOptions, for folder: UUID) { makeup[folder] = options }
    func remember(_ options: AutoPortraitOptions, for folder: UUID, shares: PersonShares?) { auto[folder] = options; autoShares[folder] = shares }
    func remember(_ options: MakeupOptions, for folder: UUID, shares: PersonShares?) { makeup[folder] = options; makeupShares[folder] = shares }
    func remember(_ settings: BackgroundBlurSettings, for layer: UUID) { blur[layer] = settings }
    func held(_ smoothing: Double?, for folder: UUID) { heldSmoothing[folder] = smoothing }
}

/// The smoothed copies the Set Up page has made, each with the settings it was made with: a slider moved since works one out
/// again only while it is still as it was made, so nothing painted or healed on it by hand is lost to a slider. Known by the
/// picture itself, so an undo brings its settings back with it. For this run of the app only.
@MainActor final class RetouchSmoothingMemory {
    static let shared = RetouchSmoothingMemory()
    private struct Made {
        weak var image: CGImage?
        var settings: SkinSmoothingSettings
        /// The layer of the photo it was made from.
        var photo: UUID
    }
    private var made: [Made] = []

    /// `layer`'s pixels have just been made with `settings` from the photo in the layer `photo`.
    func remember(_ layer: ImageLayer, _ settings: SkinSmoothingSettings, of photo: UUID) {
        let gone = made.indices.filter { made[$0].image == nil }
        for index in gone.reversed() { made.remove(at: index) }
        if let image = layer.asset?.image { made.append(Made(image: image, settings: settings, photo: photo)) }
    }

    /// What `layer`'s pixels were made with; nil where they are something else.
    func settings(of layer: ImageLayer) -> SkinSmoothingSettings? { made(for: layer)?.settings }

    /// The layer of the photo they were made from.
    func photo(of layer: ImageLayer) -> UUID? { made(for: layer)?.photo }

    private func made(for layer: ImageLayer) -> Made? {
        guard let image = layer.asset?.image else { return nil }
        return made.last { $0.image === image }
    }
}

nonisolated struct BackgroundBlurSettings: Equatable, Sendable {
    var amount = 40.0
    var usesDepth = true
}

/// The retouch layers as they are, to tell when something other than the panel has changed them: an undo, the Layers panel,
/// another project come to the front.
nonisolated struct RetouchState: Equatable {
    struct Layer: Equatable {
        var id: UUID, name: String, opacity: Double, isVisible: Bool, adjustment: LayerAdjustment?, image: ObjectIdentifier?
    }
    var layers: [Layer]
}

private nonisolated func isNear(_ a: Double, _ b: Double) -> Bool { abs(a - b) < 0.003 }
/// Without the dust arithmetic leaves, for a number a slider shows.
private nonisolated func tidy(_ value: Double) -> Double { (value * 1000).rounded() / 1000 }

extension AutoPortraitOptions {
    /// The options `layers`, the parts in an Auto Portrait's folder, are set to. `base` gives what they don't say; it is the
    /// folder's own when `isItsOwn`, so a part it has switched on but not made yet stays switched on. A part's amount can
    /// come out over 100: its layer was turned up by hand past what the sliders reach.
    @MainActor static func read(_ layers: [ImageLayer], named folder: String, over base: AutoPortraitOptions, isItsOwn: Bool) -> AutoPortraitOptions {
        var result = base
        if let style = PortraitRetouchNames.style(ofAutoFolder: folder) { result.style = style }
        var found: [AutoPortraitPart: ImageLayer] = [:]
        for layer in layers { if let part = AutoPortraitPart.allCases.first(where: { layer.name.hasPrefix($0.mark) }) { found[part] = layer } }
        // The other half of a pair follows the first.
        let own = found.filter { $0.key.amountPart == $0.key }
        func shows(_ layer: ImageLayer) -> Bool { layer.isVisible && layer.opacity > 0.0005 }
        func isAsSet(_ part: AutoPortraitPart, _ layer: ImageLayer) -> Bool {
            isNear(part.opacity(result), layer.opacity) && (layer.isVisible || !part.isOn(result))
        }

        if !(isItsOwn && own.allSatisfy(isAsSet)), !own.isEmpty {
            let lit = own.filter { $0.value.opacity > 0.0005 }
            /// The opacity `part` has at `strength` with its amount at `amount`.
            func opacity(_ part: AutoPortraitPart, _ strength: Double, _ amount: Double) -> Double {
                min(1, max(0, part.full(result.style, strength: strength) * amount / 100))
            }
            if lit.isEmpty {
                // Every part at nothing is the strength at nothing; the only one that was on is that one switched off.
                if !isItsOwn || own.filter({ $0.key.opacity(result) > 0 }).count > 1 { result.strength = 0 }
            } else {
                // The strength most of the parts agree on; where none do, the most any of them asks, so all fit under it.
                var candidates: [Double] = isItsOwn ? [base.strength] : []
                for (part, layer) in lit where layer.opacity < 0.9995 && part.followsStrength {
                    for amount in Set([base.amount(part), 100]) where amount > 0 {
                        let strength = tidy(layer.opacity / (part.full(result.style, strength: 100) * amount / 100) * 100)
                        if strength <= 100.5 { candidates.append(min(100, strength)) }
                    }
                }
                func votes(_ strength: Double) -> Int {
                    lit.filter { part, layer in
                        isNear(opacity(part, strength, base.amount(part)), layer.opacity) || isNear(opacity(part, strength, 100), layer.opacity)
                    }.count
                }
                func rank(_ strength: Double) -> (Int, Int, Double) { (votes(strength), isItsOwn && strength == base.strength ? 1 : 0, strength) }
                result.strength = candidates.max { rank($0) < rank($1) } ?? (lit.contains { $0.key.followsStrength } ? 100 : base.strength)
            }
            for (part, layer) in own {
                if lit.isEmpty { continue }
                let full = opacity(part, result.strength, 100)
                if layer.opacity <= 0.0005 {
                    // Off as a whole, or the one of its group that was turned down to nothing.
                    if own.contains(where: { $0.key.group == part.group && shows($0.value) }) { result.amounts[part] = 0 }
                } else if isNear(opacity(part, result.strength, base.amount(part)), layer.opacity) {
                    result.amounts[part] = base.amounts[part]
                } else if isNear(full, layer.opacity) {
                    result.amounts[part] = nil
                } else {
                    result.amounts[part] = tidy(layer.opacity / part.full(result.style, strength: result.strength) * 100)
                }
            }
        }
        for group in AutoPortraitPart.groups {
            let members = found.filter { $0.key.group == group }
            if members.isEmpty {
                if !isItsOwn { result[keyPath: group] = false }
            } else if result.strength > 0 {
                // Off in the panel already, and hidden by it: as it is.
                let isShown = members.contains { shows($0.value) }
                if isShown != result[keyPath: group], isShown || members.contains(where: { result.amount($0.key.amountPart) > 0 }) { result[keyPath: group] = isShown }
            } else if !isItsOwn { result[keyPath: group] = true }
        }
        for (part, layer) in found { result.readCurves(of: part, from: layer.adjustment) }
        return result
    }

    /// Takes a part's own settings from its curves, where they are the shape the panel makes; one bent another way by hand
    /// leaves them as they were.
    private mutating func readCurves(of part: AutoPortraitPart, from adjustment: LayerAdjustment?) {
        guard let adjustment, adjustment.kind == .curves, let mine = part.channels(self) else { return }
        let curves = adjustment.curves.channels
        func holds(_ channels: [Int: [CurvePoint]]) -> Bool {
            channels.allSatisfy { channel, points in
                curves.indices.contains(channel) && curves[channel].count == points.count
                    && zip(curves[channel], points).allSatisfy { abs($0.x - $1.x) < 0.01 && abs($0.y - $1.y) < 0.01 }
            }
        }
        guard !holds(mine) else { return }
        /// The level the curve gives at `x`, where it has a point there.
        func level(_ channel: Int, _ x: Double) -> Double { curves.indices.contains(channel) ? curves[channel].first { abs($0.x - x) < 0.01 }?.y ?? x : x }
        func lift(_ channel: Int) -> Double { tidy(level(channel, 128) - 128) }
        func contrast(_ channel: Int) -> Double { tidy(64 - level(channel, 64)) }
        var read = self
        switch part {
        case .smoothing, .blemishes, .tone, .deShineTone, .pores, .bodySmoothing, .bodyTone: return
        case .deShine: read.deShineDepth = tidy(255 - level(0, 255))
        case .wrinkles: read.wrinkleLift = lift(0)
        case .skinTone: read.skinFair = tidy(lift(0) / 0.4); read.skinWarmth = tidy(lift(1) / 0.2)
        case .glow: read.glowLift = lift(0)
        case .eyeWhites: read.eyeWhitesLift = lift(0); read.eyeVeins = -lift(1)
        case .irises: read.irisContrast = contrast(0)
        case .underEyes: read.underEyeLift = lift(0)
        case .teeth: read.teethLift = lift(0); read.teethYellow = lift(3)
        case .lips: read.lipsContrast = contrast(0); read.lipsRed = lift(1); read.lipsDepth = -lift(2)
        case .brows: read.browDepth = -lift(0)
        case .highlights: read.highlightLift = lift(0)
        case .contour: read.contourDepth = -lift(0)
        case .catchLight: read.catchLightLift = lift(0)
        case .relight: read.relightLift = lift(0)
        case .relightTint: read.relightWarmth = tidy(lift(1) / 0.2)
        }
        if let theirs = part.channels(read), holds(theirs) { self = read }
    }
}

nonisolated extension AutoPortraitPart {
    /// The switch on the Auto page the part goes by: several parts can share one.
    var group: WritableKeyPath<AutoPortraitOptions, Bool> {
        switch self {
        case .smoothing: \.smoothing
        case .blemishes: \.blemishes
        case .brows: \.brows
        case .highlights, .contour: \.dimension
        case .catchLight: \.catchLight
        case .relight, .relightTint: \.relight
        case .deShine, .deShineTone: \.deShine
        case .pores: \.pores
        case .wrinkles: \.wrinkles
        case .skinTone: \.skinTone
        case .bodySmoothing: \.bodySmoothing
        case .bodyTone: \.bodyTone
        case .tone: \.tone
        case .glow: \.glow
        case .eyeWhites, .irises, .underEyes: \.eyes
        case .teeth: \.teeth
        case .lips: \.lips
        }
    }
    static var groups: Set<WritableKeyPath<AutoPortraitOptions, Bool>> { Set(allCases.map(\.group)) }
}

extension MakeupOptions {
    /// The makeup `layers`, a Makeup folder's, are set to, as `AutoPortraitOptions.read` reads its own.
    @MainActor static func read(_ layers: [ImageLayer], over base: MakeupOptions, isItsOwn: Bool) -> MakeupOptions {
        var result = base, found: [MakeupPart: ImageLayer] = [:]
        // The longest mark first: some begin with another's.
        let parts = MakeupPart.allCases.sorted { $0.mark.count > $1.mark.count }
        for layer in layers { if let part = parts.first(where: { layer.name.hasPrefix($0.mark) }) { found[part] = layer } }
        let items: [(MakeupPart, WritableKeyPath<MakeupOptions, MakeupItem>)] = [
            (.lipstick, \.lipstick), (.blush, \.blush), (.shadow, \.shadow), (.liner, \.liner), (.brows, \.brows), (.lenses, \.lenses),
            (.hair, \.hair), (.aegyo, \.aegyo)]
        for (part, item) in items {
            guard let layer = found[part] else {
                if !isItsOwn { result[keyPath: item].isOn = false }
                continue
            }
            if !(isItsOwn && isNear(part.opacity(base), layer.opacity) && (layer.isVisible || !base[keyPath: item].isOn)) {
                result[keyPath: item].isOn = layer.isVisible && layer.opacity > 0.0005
                if layer.opacity > 0.0005, !isNear(result[keyPath: item].amount / 100, layer.opacity) {
                    result[keyPath: item].amount = tidy(layer.opacity * 100)
                }
            }
            if layer.adjustment == nil, let color = MakeupPixels.color(of: layer.asset?.image), !color.isLike(result[keyPath: item].color) {
                result[keyPath: item].color = color
            }
        }
        if let gloss = found[.gloss], gloss.isVisible, result.lipstick.isOn,
           let finish = LipFinish.allCases.first(where: { isNear($0.gloss, gloss.opacity) }) { result.finish = finish }
        if let lift = found[.hairLift]?.adjustment, lift.kind == .curves, let points = lift.curves.channels.first, points.count == 3, abs(points[1].x - 128) < 0.01 {
            result.hairLift = tidy(points[1].y - 128)
        }
        return result
    }

    /// Whether it comes to the same makeup: the items on alike, in the same color to what a color keeps when it is painted.
    func isLike(_ other: MakeupOptions) -> Bool {
        let items: [KeyPath<MakeupOptions, MakeupItem>] = [\.lipstick, \.blush, \.shadow, \.liner, \.brows, \.lenses, \.hair, \.aegyo]
        return items.allSatisfy { item in
            let a = self[keyPath: item], b = other[keyPath: item]
            return a.isOn == b.isOn && (!a.isOn || (abs(a.amount - b.amount) < 0.5 && a.color.isLike(b.color)))
        } && (!lipstick.isOn || finish == other.finish) && (!hair.isOn || abs(hairLift - other.hairLift) < 0.5)
    }
}

nonisolated extension MakeupColor {
    func isLike(_ other: MakeupColor) -> Bool {
        let a = clamped, b = other.clamped
        return abs(a.red - b.red) < 0.004 && abs(a.green - b.green) < 0.004 && abs(a.blue - b.blue) < 0.004
    }
}

nonisolated extension MakeupPixels {
    /// The color of an image that is all one color; nil where it was painted on.
    static func color(of image: CGImage?) -> MakeupColor? {
        guard let image, let context = try? BrushRaster.context(width: 4, height: 4, mask: false), image.width > 0 else { return nil }
        context.interpolationQuality = .none
        BrushRaster.draw(image, in: CGRect(x: 0, y: 0, width: 4, height: 4), mask: false, context: context)
        guard let data = context.data?.assumingMemoryBound(to: UInt8.self) else { return nil }
        return withExtendedLifetime(context) {
            for y in 0..<4 { for x in 0..<4 { for c in 0..<4 where abs(Int(data[y * context.bytesPerRow + x * 4 + c]) - Int(data[c])) > 1 { return nil } } }
            guard data[3] == 255 else { return nil }
            return MakeupColor(Double(data[0]) / 255, Double(data[1]) / 255, Double(data[2]) / 255)
        }
    }
}

extension PortraitRetouchNames {
    /// The folder's name says the style, as nothing else in the project does; the natural one, which most are, goes without.
    static func autoFolder(_ style: AutoPortraitStyle) -> String { style == .natural ? autoFolder : autoFolder + " · " + style.title }
    /// The style in a folder's name; nil for one the person gave it.
    static func style(ofAutoFolder name: String) -> AutoPortraitStyle? {
        AutoPortraitStyle.allCases.first { name == autoFolder($0) }
    }

    /// The blur's strength is in its layer's name, as a Low Frequency layer's radius is in that one's, and whether it goes by distance.
    static func backgroundBlur(_ settings: BackgroundBlurSettings) -> String {
        let amount = "\(Int(settings.amount.rounded()))%"
        return backgroundBlur + " · " + (settings.usesDepth ? String(localized: "\(amount) · by distance") : amount)
    }
    static func blurSettings(of name: String) -> BackgroundBlurSettings? {
        let parts = name.components(separatedBy: " · ").dropFirst()
        guard let amount = parts.first, amount.hasSuffix("%"), let value = Double(amount.dropLast()), (0...100).contains(value) else { return nil }
        return BackgroundBlurSettings(amount: value, usesDepth: parts.count > 1)
    }
}

extension EditorSession {
    /// The settings of the project's Auto Portrait, read from its layers; nil without one.
    var autoPortraitSettings: AutoPortraitOptions? {
        guard let folder = autoPortraitFolder, let document else { return nil }
        let known = RetouchSettingsMemory.shared.auto[folder.id]
        return .read(document.layers.filter { $0.parentID == folder.id }, named: folder.name, over: known ?? AutoPortraitOptions(), isItsOwn: known != nil)
    }

    /// The makeup's; nil without any.
    var makeupSettings: MakeupOptions? {
        guard let folder = makeupFolder, let document else { return nil }
        let known = RetouchSettingsMemory.shared.makeup[folder.id]
        return .read(document.layers.filter { $0.parentID == folder.id }, over: known ?? MakeupLook.rose.options, isItsOwn: known != nil)
    }

    /// The background blur's; nil without one, or where neither its name nor this run of the app knows them.
    var backgroundBlurSettings: BackgroundBlurSettings? {
        guard let layer = backgroundBlurLayer else { return nil }
        let known = RetouchSettingsMemory.shared.blur[layer.id]
        guard var said = PortraitRetouchNames.blurSettings(of: layer.name) else { return known }
        if let known {
            // Asked for by distance and made without, for want of the model: still what was asked.
            said.usesDepth = known.usesDepth
            if Int(known.amount.rounded()) == Int(said.amount) { said.amount = known.amount }
        }
        return said
    }

    /// What a recipe with versions for women, men and children took off the look's own amounts for the people in the photo.
    var portraitShares: (auto: PersonShares?, makeup: PersonShares?) {
        let memory = RetouchSettingsMemory.shared
        return (autoPortraitFolder.flatMap { memory.autoShares[$0.id] }, makeupFolder.flatMap { memory.makeupShares[$0.id] })
    }

    var retouchState: RetouchState {
        guard let layers = document?.layers else { return RetouchState(layers: []) }
        let tops = [autoPortraitFolder, makeupFolder, backgroundBlurLayer, skinSmoothingLayer].compactMap { $0?.id }
        return RetouchState(layers: layers.filter { tops.contains($0.id) || $0.parentID.map(tops.contains) == true }.map {
            RetouchState.Layer(id: $0.id, name: $0.name, opacity: $0.opacity, isVisible: $0.isVisible, adjustment: $0.adjustment,
                               image: $0.asset.map { ObjectIdentifier($0.image) })
        })
    }
}

/// The portrait panel's settings: those of the retouch in the project where it has one, and otherwise what the next one is
/// to be made with. Only `change` writes to the project; reading never does.
@MainActor final class PortraitPanelState: ObservableObject {
    @Published private(set) var auto = AutoPortraitOptions()
    @Published private(set) var makeup = MakeupLook.rose.options
    @Published var blur = BackgroundBlurSettings()
    /// The Set Up page's skin smoothing: what the next one is made with, or the one in the project is worked out again with.
    @Published var smoothing = SkinSmoothingSettings()
    /// What the layer in the project had when it was last read or made: the sliders take its settings on only when it has
    /// others since (an undo, another project), not while one is being moved.
    private var smoothingRead: SkinSmoothingSettings?
    private var isSmoothing = false
    /// The same for the blur, and which project it was read from.
    private var blurRead: BackgroundBlurSettings?
    private weak var blurReadFrom: EditorSession?
    /// The projects whose blur is being worked out, and what each is to be worked out again with after that.
    private var blurring: Set<ObjectIdentifier> = []
    private var blurNext: [ObjectIdentifier: (settings: BackgroundBlurSettings, rebuild: Bool)] = [:]

    init() {}
    init(reading session: EditorSession) { read(session) }

    /// Takes on what the project has.
    func read(_ session: EditorSession) {
        if let settings = session.autoPortraitSettings, settings != auto { auto = settings }
        if let settings = session.makeupSettings, settings != makeup { makeup = settings }
        readBlur(session)
        guard !isSmoothing else { return }
        // With none there the sliders are the next one's, so whichever is there after that is read afresh.
        let settings = session.skinSmoothingSettings
        if let settings, settings != smoothingRead { smoothing = settings }
        smoothingRead = settings
    }

    private func readBlur(_ session: EditorSession) {
        guard !blurring.contains(ObjectIdentifier(session)) else { return }
        let settings = session.backgroundBlurSettings
        if let settings, settings != blur, settings != blurRead || blurReadFrom !== session { blur = settings }
        blurRead = settings
        blurReadFrom = session
    }

    /// The background blurred as the panel is set, or, unless `rebuild`, the blur there is at another strength behind its own
    /// mask, once the slider is let go. Moved again meanwhile, it goes once more, for where the slider was last left.
    func redoBlur(in session: EditorSession, rebuild: Bool = false,
                  findPerson: @escaping @Sendable (CGImage) throws -> CGImage? = { try PortraitLookMasks.person(in: $0) }) async {
        let key = ObjectIdentifier(session)
        guard rebuild || session.hasBackgroundBlur || blurring.contains(key) else { return }
        blurNext[key] = (blur, rebuild || blurNext[key]?.rebuild == true)
        guard blurring.insert(key).inserted else { return }
        while let next = blurNext.removeValue(forKey: key) {
            guard await session.buildBackgroundBlur(amount: next.settings.amount, usesDepth: next.settings.usesDepth, rebuild: next.rebuild, findPerson: findPerson) else { continue }
            if blurReadFrom === session { blurRead = session.backgroundBlurSettings }
        }
        blurring.remove(key)
    }

    /// The smoothing in the project worked out again, once a slider is let go, where it is still as it was made; `anyway`,
    /// for the button, whatever has been done to it, and with the photo as it is now. Moved again meanwhile, it goes once more.
    func redoSmoothing(in session: EditorSession, anyway: Bool = false) async {
        guard !isSmoothing else { return }
        isSmoothing = true
        defer { isSmoothing = false }
        var anyway = anyway
        while anyway || session.skinSmoothingSettings.map({ $0 != smoothing }) == true {
            anyway = false
            let settings = smoothing
            guard await session.redoSkinSmoothing(settings) else { return }
            smoothingRead = settings
        }
    }

    func change(_ options: AutoPortraitOptions, in session: EditorSession, standalone: Bool = true) {
        let old = auto
        auto = options
        session.setAutoPortraitStrength(options, from: old, standalone: standalone)
    }

    func change(_ options: MakeupOptions, in session: EditorSession, standalone: Bool = true) {
        let old = makeup
        makeup = options
        session.setMakeup(options, from: old, standalone: standalone)
    }

    /// The options to build with: the smoothing the texture guard held back last time asked for in full again, unless its
    /// slider has been moved since.
    func request(in session: EditorSession) -> AutoPortraitOptions {
        var options = auto
        if let folder = session.autoPortraitFolder, let held = RetouchSettingsMemory.shared.heldSmoothing[folder.id], options.amounts[.smoothing] == held {
            options.amounts[.smoothing] = nil
        }
        return options
    }
}
