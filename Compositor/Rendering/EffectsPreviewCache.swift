import AppKit

/// Canvas-only previews. Full-resolution export continues to use LayerEffectsRenderer.render on its worker.
/// A single worker and a fixed pixel budget keep slider drags off the UI thread. A preview superseded before it
/// starts is skipped; one already rendering finishes and is shown, so a drag keeps the canvas moving. Once nothing has
/// changed for a moment, effects drawn from fewer pixels than the screen shows are made again from as many (`sharpen`).
@MainActor
final class EffectsPreviewCache {
    nonisolated private final class Request: @unchecked Sendable {
        let id = UUID()
        let image: CGImage
        let mask: CGImage?
        let maskSource: CGImage?
        let placement: LayerTransform?
        let transform: LayerTransform
        let effects: LayerEffects
        /// The longest side of what is made, its margins included; 8 more than it, for rounding.
        let sideLimit: Int
        /// Made from a color or filter preview's pixels (see `preview`).
        var followsPreview = false
        /// Of pixels with what Camera Raw's panel paints over its grade.
        var isPainted = false
        private let lock = NSLock()
        private var cancelled = false
        private var started = false
        init(image: CGImage, mask: CGImage?, maskSource: CGImage?, placement: LayerTransform?, transform: LayerTransform, effects: LayerEffects, sideLimit: Int) {
            self.image = image; self.mask = mask; self.maskSource = maskSource
            self.placement = placement; self.transform = transform; self.effects = effects; self.sideLimit = sideLimit
        }
        func cancel() { lock.lock(); cancelled = true; lock.unlock() }
        var isCancelled: Bool { lock.lock(); defer { lock.unlock() }; return cancelled }
        /// Marks the request as rendering, unless it was cancelled first.
        func begin() -> Bool { lock.lock(); defer { lock.unlock() }; started = !cancelled; return started }
        /// Cancels the request if it hasn't started rendering, and says whether it was stopped.
        func cancelIfWaiting() -> Bool {
            lock.lock(); defer { lock.unlock() }
            if !started { cancelled = true }
            return cancelled
        }
        /// Whether this request's result can stand in for `other`'s while that one renders: the same pixels and mask,
        /// so only the settings differ.
        func standsIn(for other: Request) -> Bool {
            image === other.image && maskSource === other.maskSource && placement == other.placement
                && (maskSource == nil || transform == other.transform) && sideLimit == other.sideLimit
        }
        func matches(_ other: Request) -> Bool {
            // Effects are rendered in layer pixels; moving, scaling or rotating the layer
            // only changes where the cached image is drawn. An independently placed mask
            // is the exception: its coverage must be resampled when either transform changes.
            let sameMaskGeometry = maskSource == nil && other.maskSource == nil
                || (placement == nil && other.placement == nil)
                || (placement == other.placement && transform == other.transform)
            return image === other.image && maskSource === other.maskSource && sameMaskGeometry
                && effects == other.effects && sideLimit == other.sideLimit
        }
    }
    nonisolated private struct Result: @unchecked Sendable {
        let image: CGImage
        let inset: CGFloat
        /// Set only on a seeded result: where that image belongs on the document, which an inset can't express
        /// when the layer's own box was cropped as well as warped.
        var placement: LayerTransform? = nil
        var isPainted = false
    }
    private struct Entry {
        let request: Request
        var result: Result?
        /// Whether `result` is this request's own, rather than an earlier one standing in for it.
        var settled = false
    }
    nonisolated private static let worker = DispatchQueue(label: "com.compositor.effects-preview", qos: .userInitiated)
    private var entries: [UUID: Entry] = [:]
    /// A few recent finished previews per layer, newest last. Undo and redo put a layer's earlier pixels back, and
    /// the effects for them are taken from here instead of blinking off while they're rendered again.
    private var recent: [UUID: [Entry]] = [:]
    private static let recentPerLayer = 3
    /// A result handed in from elsewhere — the effects warped with a distortion as it is applied — shown until the
    /// worker has rendered the layer's new pixels, so the effects don't blink off for a frame.
    private var seeds: [UUID: Result] = [:]
    /// The request a seed stands in for: other settings on the same pixels don't look like it.
    private var seeded: [UUID: UUID] = [:]
    private var sideLimit = 1536

    /// Effects as sharp as the screen shows them, and those being made. Never among `recent`: each can be the size of a
    /// photo.
    private var sharp: [UUID: (request: Request, result: Result)] = [:]
    private var sharpening: [UUID: Request] = [:]
    /// Screen pixels per document pixel, and how many pixels each layer's sharp effects may take.
    private var scale: CGFloat = 0
    private(set) var shares: [UUID: CGFloat] = [:]
    /// When the canvas will have been still long enough, and when it last drew.
    private var rests = ContinuousClock.now
    private var drawn = ContinuousClock.now
    /// Pixels held as sharp effects by every canvas together: about 190 MB, and as much again as textures. One photo of
    /// 24 megapixels is drawn whole from it, three at 80% of their size, six at 57%.
    nonisolated static let sharpBudget = 48_000_000
    nonisolated static let restTime = Duration.milliseconds(200)
    private static let caches = NSHashTable<EffectsPreviewCache>.weakObjects()

    init() { Self.caches.add(self) }

    var sharpPixels: Int { sharp.values.reduce(0) { $0 + $1.result.image.width * $1.result.image.height } }

    /// Shows `image` at `placement` for a layer until a fresh preview is ready. `isPainted`: see `isPainted(_:)`.
    func seed(_ id: UUID, image: CGImage, placement: LayerTransform, isPainted: Bool = false) {
        // Whatever is being rendered is for the pixels this replaces, and landing later would drop the seed.
        entries.removeValue(forKey: id)?.request.cancel()
        soften(id)
        seeds[id] = Result(image: image, inset: 0, placement: placement, isPainted: isPainted)
        seeded[id] = nil
    }

    /// Effects for a layer being painted, from the pixels the stroke has so far. Keyed by the stroke's revision:
    /// the last result stays on screen while the next one renders, so the effects never blink off mid-stroke.
    /// What is already rendered for a layer, without asking for anything new.
    func rendered(_ id: UUID) -> (image: CGImage, inset: CGFloat, placement: LayerTransform?)? {
        (entries[id]?.result ?? seeds[id]).map { ($0.image, $0.inset, $0.placement) }
    }

    /// Whether what shows for a layer has in it what Camera Raw's panel or Spot Healing paints over it, also when that stands
    /// in for the next.
    func isPainted(_ id: UUID) -> Bool {
        entries[id]?.result?.isPainted == true || sharp[id] == nil && seeds[id]?.isPainted == true
    }

    /// `scale`: screen pixels per document pixel, to sharpen the effects at rest for (0 never does). `canvases`: how many
    /// draw this document side by side, each with a cache of its own.
    func prepare(layers: [ImageLayer], visible: Set<UUID> = [], scale: CGFloat = 0, canvases: Int = 1) {
        let ids = Set(layers.filter { $0.effects?.visible.isEmpty == false }.map(\.id))
        for id in Array(entries.keys) where !ids.contains(id) { entries.removeValue(forKey: id)?.request.cancel() }
        for id in Array(seeds.keys) where !ids.contains(id) { seeds.removeValue(forKey: id) }
        for id in Set(sharp.keys).union(sharpening.keys) where !ids.contains(id) || !visible.contains(id) { soften(id) }
        for id in Array(recent.keys) where !ids.contains(id) { recent.removeValue(forKey: id) }
        // Share a ~64 MiB output budget across all effect layers. Do not evict visible layers in a
        // redraw cycle: that would repeatedly rebuild evicted previews when more layers are visible.
        sideLimit = min(1536, max(32, Int(sqrt(Double(16_777_216) / Double(max(1, ids.count))))))
        drawn = .now
        if scale != self.scale { self.scale = scale; rests = .now + Self.restTime }
        shares = [:]
        guard scale > 0 else { return }
        for layer in layers where ids.contains(layer.id) && visible.contains(layer.id) {
            guard let image = layer.asset?.image, let effects = layer.effects?.visible else { continue }
            let size = Self.grown(image, effects), step = Self.step(image, layer.transform, scale: scale)
            if step * max(size.width, size.height) > CGFloat(sideLimit - 8) { shares[layer.id] = size.width * size.height * step * step }
        }
        let share = CGFloat(Self.sharpBudget / max(1, canvases)) / max(1, shares.values.reduce(0, +))
        if share < 1 { shares = shares.mapValues { $0 * share } }
    }

    nonisolated private static func grown(_ image: CGImage, _ effects: LayerEffects) -> CGSize {
        let margin = LayerEffectsRenderer.margin(for: effects) * 2
        return CGSize(width: CGFloat(image.width) + margin, height: CGFloat(image.height) + margin)
    }
    /// How much of an image's own size the screen has pixels for, at most all of it. In halves, as the canvas reduces a
    /// picture (`DownsampleCache`): the effects are drawn as the layer is without them, and a zoom seldom asks for others.
    nonisolated private static func step(_ image: CGImage, _ transform: LayerTransform, scale: CGFloat) -> CGFloat {
        let shown = max(transform.size.width / CGFloat(image.width), transform.size.height / CGFloat(image.height)) * scale
        guard shown.isFinite, shown > 0, shown < 1 else { return 1 }
        return pow(2, log2(shown).rounded(.up))
    }
    /// The side limit that is sharp on the screen, within the layer's share; nil where the ordinary one is.
    private func sharpLimit(_ request: Request, of id: UUID) -> Int? {
        guard let share = shares[id] else { return nil }
        let size = Self.grown(request.image, request.effects), longest = max(size.width, size.height)
        let factor = min(Self.step(request.image, request.transform, scale: scale), sqrt(share / (size.width * size.height)), 16_000 / longest)
        let limit = Int((factor * longest).rounded(.up)) + 8
        return limit > request.sideLimit ? limit : nil
    }

    /// Lets go of a layer's sharp effects, made or being made.
    private func soften(_ id: UUID) {
        sharpening.removeValue(forKey: id)?.cancel()
        if let old = sharp.removeValue(forKey: id) { GPUCanvasRenderer.shared?.release(old.result.image) }
    }

    /// Makes `request`'s effects again from as many pixels as the screen shows, once the canvas has been still a moment.
    private func sharpen(_ request: Request, of id: UUID, completion: @escaping @MainActor @Sendable () -> Void) {
        guard let limit = sharpLimit(request, of: id) else { return soften(id) }
        // More than the screen shows does as well, unless others go short for it.
        if let held = sharp[id]?.request.sideLimit, held >= limit,
           held <= limit + 1 || held <= limit * 2 && Self.caches.allObjects.reduce(0, { $0 + $1.sharpPixels }) <= Self.sharpBudget {
            sharpening.removeValue(forKey: id)?.cancel()
            return
        }
        guard sharpening[id]?.sideLimit != limit else { return }
        sharpening[id]?.cancel()
        let wanted = Request(image: request.image, mask: request.mask, maskSource: request.maskSource, placement: request.placement,
                             transform: request.transform, effects: request.effects, sideLimit: limit)
        sharpening[id] = wanted
        Task { @MainActor [weak self] in
            while let rests = self?.rests, rests > .now, !wanted.isCancelled { try? await Task.sleep(until: rests) }
            // On the same worker, after whatever a slider still waits for there.
            guard let result = await Self.sharpResult(wanted) else { return }
            await GPUCanvasRenderer.shared?.send(result.image, level: 0)
            guard let self, self.sharpening[id] === wanted else { GPUCanvasRenderer.shared?.release(result.image); return }
            self.soften(id)
            // Those of a tab that isn't shown go first.
            for other in Self.caches.allObjects.filter({ $0 !== self }).sorted(by: { $0.drawn < $1.drawn }) {
                let total = Self.caches.allObjects.reduce(result.image.width * result.image.height) { $0 + $1.sharpPixels }
                guard total > Self.sharpBudget, other.drawn < self.drawn - .seconds(1) else { break }
                for id in Array(other.sharp.keys) { other.soften(id) }
            }
            self.sharp[id] = (wanted, result)
            self.seeds.removeValue(forKey: id)
            completion()
        }
    }
    nonisolated private static func sharpResult(_ request: Request) async -> Result? {
        await withCheckedContinuation { done in
            worker.async { done.resume(returning: request.begin() ? autoreleasepool { try? render(request) } : nil) }
        }
    }

    /// `followsPreview`: the pixels are a color or filter preview changing as a slider moves, and the last effects
    /// made from them stand in for the next ones rather than blinking off. `sharpens`: whether they may come from as many
    /// pixels as the screen shows. `isPainted`: see `isPainted(_:)`.
    func preview(for layer: ImageLayer, mask: CGImage?, transform: LayerTransform, maskPlacement: LayerTransform?,
                 followsPreview: Bool = false, isPainted: Bool = false, sharpens: Bool = false,
                 completion: @escaping @MainActor @Sendable () -> Void) -> (image: CGImage, inset: CGFloat, placement: LayerTransform?)? {
        guard let image = layer.asset?.image, let effects = layer.effects?.visible, !effects.isEmpty, effects.isValid else {
            entries.removeValue(forKey: layer.id)?.request.cancel()
            soften(layer.id)
            return nil
        }
        let request = Request(image: image, mask: mask, maskSource: layer.mask?.enabledImage,
                              placement: maskPlacement, transform: transform, effects: effects, sideLimit: sideLimit)
        request.followsPreview = followsPreview
        request.isPainted = isPainted
        if let entry = entries[layer.id], entry.request.matches(request) {
            guard sharpens, entry.settled, entry.result != nil else { return entry.result.map { ($0.image, $0.inset, $0.placement) } }
            sharpen(request, of: layer.id, completion: completion)
            // A stroke's own effects, made at full size, stay up until these are ready.
            if sharpening[layer.id] == nil || seeded[layer.id] != entry.request.id { seeds.removeValue(forKey: layer.id) }
            return (sharp[layer.id]?.result ?? seeds[layer.id] ?? entry.result).map { ($0.image, $0.inset, $0.placement) }
        }
        let old = entries[layer.id]
        soften(layer.id)
        rests = .now + Self.restTime
        // It stood in for what was just replaced.
        if let old, seeded[layer.id] == old.request.id, old.settled { seeds.removeValue(forKey: layer.id) }
        // One already rendering is left to finish: during a drag it is newer than what is on screen. Cancelling it
        // and waiting again on every change kept the canvas still until the slider stopped.
        _ = old?.request.cancelIfWaiting()
        if let known = recent[layer.id]?.last(where: { $0.request.matches(request) }), let result = known.result {
            entries[layer.id] = known
            seeds.removeValue(forKey: layer.id)
            if sharpens { sharpen(request, of: layer.id, completion: completion) }
            return (result.image, result.inset, result.placement)
        }
        // Keep effects visible during transforms and setting changes on the same pixels.
        // For an independently placed mask, retain the last preview until its updated
        // coverage finishes rendering on the worker. Hiding one of several effects changes
        // which kinds are visible but not the pixels underneath, and the effects still shown
        // shouldn't blink off while the rest of them are rebuilt — so the last preview stands
        // in for those few frames, one effect too many rather than none at all. The same goes for a mask added,
        // removed or replaced on the same pixels: the effects as they were stand in until the new ones are ready.
        // Effects made from a preview stand in for the next ones, and for those of the pixels OK leaves, which flashed
        // the layer without them for a frame. Pinned where they were drawn: a filter that reaches past the layer's
        // edge grows it as it previews and trims it again on OK.
        let previous = old.flatMap { entry -> Result? in
            guard let result = entry.result else { return nil }
            if entry.request.image === image { return result }
            guard followsPreview || entry.request.followsPreview else { return nil }
            var held = result
            if held.placement == nil {
                held.placement = LayerEffectsRenderer.placed(entry.request.transform, image: result.image, inset: result.inset)
            }
            return held
        } ?? seeds[layer.id]
        entries[layer.id] = Entry(request: request, result: previous)
        if seeds[layer.id] != nil, seeded[layer.id] == nil { seeded[layer.id] = request.id }
        let layerID = layer.id
        Self.worker.async { [weak self] in
            guard request.begin() else { return }
            let result = autoreleasepool { try? Self.render(request) }
            guard !request.isCancelled else { return }
            Task { @MainActor [weak self] in
                guard let self, let entry = self.entries[layerID] else { return }
                guard entry.request.id == request.id else {
                    // Superseded while it rendered: shown until the newer settings are ready, if it is for the same
                    // pixels and nothing newer has landed.
                    if let result, !entry.settled, request.standsIn(for: entry.request) {
                        self.entries[layerID]?.result = result
                        completion()
                    }
                    return
                }
                self.entries[layerID]?.result = result
                self.entries[layerID]?.settled = true
                if let result {
                    if self.seeded[layerID] != request.id || self.shares[layerID] == nil { self.seeds.removeValue(forKey: layerID) }
                    var kept = (self.recent[layerID] ?? []).filter { !$0.request.matches(request) }
                    kept.append(Entry(request: request, result: result, settled: true))
                    self.recent[layerID] = Array(kept.suffix(Self.recentPerLayer))
                }
                completion()
            }
        }
        return previous.map { ($0.image, $0.inset, $0.placement) }
    }

    /// Renders effects straight away, at the preview size: text being typed is small, and its effects shouldn't lag
    /// a keystroke behind it.
    func renderNow(image: CGImage, mask: CGImage?, effects: LayerEffects) -> (image: CGImage, inset: CGFloat)? {
        let request = Request(image: image, mask: mask, maskSource: nil, placement: nil, transform: LayerTransform(origin: .zero, size: .zero),
                              effects: effects, sideLimit: sideLimit)
        return (try? Self.render(request)).map { ($0.image, $0.inset) }
    }

    nonisolated private static func render(_ request: Request) throws -> Result {
        let image = request.image
        let margin = LayerEffectsRenderer.margin(for: request.effects)
        // Include stroke/shadow margins in the budget; even a 500px stroke stays bounded.
        let factor = min(1, CGFloat(request.sideLimit - 8) / (CGFloat(max(image.width, image.height)) + 2 * margin))
        let width = max(1, Int((CGFloat(image.width) * factor).rounded()))
        let height = max(1, Int((CGFloat(image.height) * factor).rounded()))
        func resized(_ source: CGImage, mask: Bool) throws -> CGImage {
            let context = try BrushRaster.context(width: width, height: height, mask: mask)
            context.interpolationQuality = .high
            // For a grayscale mask, draw its stored coverage values directly.
            context.translateBy(x: 0, y: CGFloat(height))
            context.scaleBy(x: 1, y: -1)
            context.draw(source, in: CGRect(x: 0, y: 0, width: width, height: height))
            guard let result = context.makeImage() else { throw ExportError.render }
            return result
        }
        let pixels = factor == 1 ? image : try resized(image, mask: false)
        let mask = try request.mask.map { factor == 1 ? $0 : try resized($0, mask: true) }
        let rendered = try LayerEffectsRenderer.render(pixels, mask: mask, effects: request.effects.scaled(by: factor))
        return Result(image: rendered.image, inset: rendered.inset, isPainted: request.isPainted)
    }
}
