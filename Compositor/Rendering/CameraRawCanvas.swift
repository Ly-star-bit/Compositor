import CoreImage
import Metal

/// The images that what the canvas keeps is described by, by where they are in memory, kept with the description: none can
/// go and leave its place, and so its name, to another. They add nothing to compare.
nonisolated struct KeptImages: Equatable, @unchecked Sendable {
    var images: [AnyObject] = []
    static func == (a: Self, b: Self) -> Bool { true }
}

/// The pictures the canvas shows for its Camera Raw layers. Each is what the export makes of the layer: everything under
/// it composited at the document's own size and depth, graded by the filter, off the main thread. One is made again only
/// when what's under its layer or its settings change; panning, zooming, and the layer's own mask, opacity and blend mode
/// go on over the one there is. While the next is on its way, the last one follows what changes under it.
@MainActor final class CameraRawPictures {
    /// The depth a picture is worked out at, the export's.
    nonisolated enum Depth: Sendable { case eight, sixteen, hdr }
    /// What a picture was made from: what lies under the layer, as the canvas describes it, and the settings.
    nonisolated struct Key: Equatable {
        let under: [String]
        let images: KeptImages
        let settings: CameraRawSettings
        let seed: UInt32
        let depth: Depth
        let size: CGSize
        /// Whether a 16-bit picture is kept at 16 bits, for an adjustment over it to work on.
        let isRecolored: Bool
    }
    fileprivate struct Picture {
        let number: Int
        let key: Key
        /// Only standing in until the one for `key` is there.
        var isStandIn = false
        /// One of those that is a quick picture of the panel's: shown, and used for nothing else.
        var isQuick = false
        let image: CGImage
        /// Newer than `image`, in its place there: the panel's last quick picture was of the part on screen.
        var part: CameraRawLivePart?
        /// Where it lies in the document.
        let frame: CGRect
        /// What the settings make of each color alone, in a picture as bright as the one under it (`perPixelCube`).
        var cube: Data?
        /// Where the layer it's clipped to lay.
        let base: LayerTransform?
        /// What was under it on the last frame that showed it, as that frame placed it.
        var under: Under?
    }
    fileprivate struct Under {
        let number: Int
        let image: CIImage
        let placement: GPUPlacement
    }

    private var pictures: [UUID: Picture] = [:]
    /// The panel's last preview that has gone to the GPU, and the settings it was made with when it shows the grade. `part` is
    /// a newer quick picture of what's on screen, shown in its place there.
    private var preview: (id: UUID, image: CGImage, settings: CameraRawSettings?, part: CameraRawLivePart?, number: Int)?
    private var sending: ObjectIdentifier?
    /// The last of the panel's pictures sent there, let go once another is sent before it came to be shown.
    private var sent: CGImage?
    /// The halvings pictures are drawn at, as the last frame had them.
    private var level = 0
    /// What the open panel's settings come to, near enough to follow a slider by: made in a few milliseconds, off the main
    /// thread, one after another. The last few, each with a number.
    private struct Look {
        let settings: CameraRawSettings
        let number: Int
        /// What they make of each color alone.
        let cube: Data
        /// The picture graded at a fraction of its size, for the sliders that read a pixel's neighbors or its place.
        var small: CGImage?
        var bytes: Int { cube.count + (small.map { $0.width * $0.height * 4 } ?? 0) }
    }
    private var looks: [Look] = []
    private var isMakingLooks = false
    private weak var editing: FilterEdit?
    /// The panel's source at that fraction, and what it was made from.
    private var reduced: (source: ObjectIdentifier, image: CGImage)?
    /// Pictures with more pixels than this go to the GPU off the main thread, and are followed at about half as many.
    var largeAbove = 2_500_000
    /// What the layer whose panel is open showed before, for Cancel.
    private var held: (id: UUID, picture: Picture)?
    private func stands(_ id: UUID, for key: Key) -> Bool { pictures[id].map { $0.key == key && !$0.isStandIn } ?? false }
    /// What lies under the layer whose panel is open, and that with a picked lens's faults taken out: moving another
    /// slider asks for neither again.
    private(set) var straightened: Straightened?
    struct Straightened: Sendable {
        let key: Key
        let input: (image: CGImage, frame: CGRect)
        let lens = CameraRawLensCache()
        nonisolated func serves(_ other: Key) -> Bool {
            key.under == other.under && key.depth == other.depth && key.size == other.size && key.settings.optics.lensCorrection == other.settings.optics.lensCorrection
        }
    }
    /// What each layer should show, from the last frame that drew it.
    private var latest: [UUID: Key] = [:]
    /// What was under each layer on the last frame with nothing in progress there.
    private var steady: [UUID: (prints: [String], under: Under)] = [:]
    private var waiting: [UUID: Key] = [:]
    /// The document as the last frame drew it.
    private var drawn: CanvasDocument?
    private var making: [UUID: (key: Key, number: Int, task: Task<Void, Never>)] = [:]
    /// The last picture asked for: they are made one after another, a lower layer's before one that shows it.
    private var last: Task<Void, Never>?
    private var count = 0
    private var revisions: [UUID: (value: LayerAdjustment, number: Int)] = [:]
    /// Told when there's a new picture to show.
    var whenReady: (() -> Void)?
    /// A layer the pictures are made without: Camera Raw's own, for the before side of its panel's comparison.
    var without: UUID?

    /// Whether every Camera Raw layer on the last frame showed its own picture, made for what the frame showed.
    var isSettled: Bool { latest.allSatisfy { stands($0.key, for: $0.value) } }
    /// The layer's own picture and where it lies in the document, when the last frame showed it.
    func standing(_ id: UUID) -> (image: CGImage, frame: CGRect)? {
        guard let key = latest[id], stands(id, for: key), let picture = pictures[id] else { return nil }
        return (picture.image, picture.frame)
    }
    /// The pictures the last frame showed for the layers other than `id`, deep enough to work on, by layer: for a
    /// composite to take up instead of grading them again.
    private func standing(but id: UUID, sixteenBit: Bool) -> [UUID: (image: CGImage, frame: CGRect)] {
        pictures.filter { other, picture in
            other != id && latest[other].map { stands(other, for: $0) } == true && picture.image.bitsPerComponent == (sixteenBit ? 16 : 8)
        }.mapValues { ($0.image, $0.frame) }
    }
    /// The same for what lies under `id` in `document`, when that is what the last frame drew.
    func standing(under id: UUID, in document: CanvasDocument, sixteenBit: Bool) -> [UUID: (image: CGImage, frame: CGRect)] {
        document == drawn ? standing(but: id, sixteenBit: sixteenBit) : [:]
    }
    /// What there is of `layers` for a stroke over them, which can't wait: those pictures, and where a layer's settings have
    /// changed and theirs isn't there yet, the one it shows meanwhile, nothing under it having changed (then not `isExact`).
    func nearest(_ layers: [ProjectLayerRecord], in document: CanvasDocument) -> (made: [UUID: (image: CGImage, frame: CGRect)], isExact: Bool) {
        guard document == drawn else { return ([:], true) }
        // A quick one is made as the export makes it instead.
        let near = layers.map(\.id).filter { id in pictures[id]?.isQuick != true && latest[id].map { $0.under == pictures[id]?.key.under && $0.depth == pictures[id]?.key.depth } == true }
        return (pictures.filter { near.contains($0.key) }.mapValues { ($0.image, $0.frame) }, near.allSatisfy { stands($0, for: latest[$0]!) })
    }
    /// How many pictures have been made, for checking what makes the canvas work.
    private(set) var made = 0

    /// A number for a layer's settings, another one each time they change: describing them all takes longer than drawing.
    func revision(of id: UUID, _ adjustment: LayerAdjustment) -> Int {
        if let known = revisions[id], known.value == adjustment { return known.number }
        count += 1
        revisions[id] = (adjustment, count)
        return count
    }

    /// Whether what `shown` last gave has in it what the panel paints: the grade that takes its place isn't on the GPU yet.
    private(set) var showedPaint = false

    /// What `layer` shows over `below`, opaque where `base` says it's clipped (its stack is), and a line saying which
    /// picture that is. `prints`: what `below` was made from (see `gpuLayers`), and the `images` they name.
    func shown(_ layer: ImageLayer, _ adjustment: LayerAdjustment, over below: CIImage, prints: ArraySlice<String>, images: KeptImages, clippedTo base: ImageLayer?,
               isRecolored: Bool, placement: GPUPlacement, session: EditorSession) -> (image: CIImage, print: String)? {
        guard let document = session.document else { return nil }
        showedPaint = false
        let id = layer.id, settings = adjustment.cameraRaw
        // Its picture would be as long as the document: too long for the GPU, the frame is the Core Graphics canvas's from
        // the start, or it would go back there once the picture is made.
        if base == nil, !settings.isIdentity, max(document.size.width, document.size.height) > 16_384 { return nil }
        level = DownsampleCache.level(for: placement.scale)
        // An opaque stack goes on forever.
        let below = base == nil ? below : below.cropped(to: CGRect(origin: .zero, size: document.size).applying(placement.mapping))
        // Neither the frame nor which picture stands in below changes what is worked out.
        let under = prints.filter { !$0.hasPrefix("frame ") && !$0.hasPrefix("shown ") && $0 != "exact" && $0 != "live" }
        let depth = Self.depth(of: document)
        let key = Key(under: under, images: images, settings: settings, seed: adjustment.resolvedNoiseSeed, depth: depth, size: document.size,
                      isRecolored: isRecolored && depth == .sixteen)
        latest[id] = key
        let isSteady = !under.contains { $0.hasPrefix("transient") }
        if isSteady {
            let known = steady[id]
            if known?.prints != under || known?.under.placement.mapping != placement.mapping {
                count += 1
                steady[id] = (under, Under(number: count, image: below, placement: placement))
            }
        }
        func placed(_ image: CGImage, _ transform: LayerTransform, with part: CameraRawLivePart?) -> CIImage? {
            guard let picture = part.map({ placement.place(image, with: $0, transform: transform) }) ?? placement.place(image, transform: transform) else { return nil }
            // A stack is opaque while it's worked on, and takes its base's coverage at the end. Where a lens profile bent the
            // picture away from the layer's edges, what's under it shows.
            guard base != nil else { return picture }
            if settings.optics.movesPixels {
                let under = below.cropped(to: picture.extent)
                return FollowingKernel.apply(picture, now: under, then: under)
            }
            return picture.unpremultiplyingAlpha().settingAlphaOne(in: picture.extent)
        }
        func lying(in frame: CGRect) -> LayerTransform { LayerTransform(origin: frame.origin, size: frame.size) }
        func carried(_ image: CIImage, from then: GPUPlacement) -> CIImage {
            then.mapping == placement.mapping ? image : image.transformed(by: then.mapping.inverted().concatenating(placement.mapping))
        }
        let baseTransform = base.map { session.displayedTransform(for: $0) }

        // Its panel is open: the panel's own preview, which a slider makes again as it's dragged.
        let edit = session.adjustmentEditingID == id && session.filterEdit?.kind == .cameraRaw ? session.filterEdit : nil
        let isViewing = edit?.preview == true && edit?.showsCameraRawView == true
        // Settings that change nothing show what's under them as it is.
        if settings.isIdentity, !isViewing {
            latest[id] = nil
            if let edit { editing = edit }
            return (below, "shown as it is")
        }
        // Preview off: what it showed before the panel opened.
        if edit?.preview == false, !stands(id, for: key), let held, held.id == id, held.picture.key == key { pictures[id] = held.picture }
        if let edit, edit.preview, let image = edit.preparedPreview, preview?.image !== image {
            // A large one goes to the GPU first, and what its settings come to is made; the one before stays, following
            // the settings.
            let grade = edit.preparedIsGrade ? edit.preparedSettings?.cameraRaw.asLayer : nil
            // A quick one may be smaller than the layer: it's drawn from halvings of its own.
            let level = DownsampleCache.level(for: edit.transform.size.width * placement.scale / CGFloat(image.width))
            let isThere = image.width * image.height <= largeAbove || placement.renderer.holds(image, level: level)
            let isFollowed = edit.preparedIsQuick || edit.goesQuick || grade == nil || grade == settings || edit.previewBrightness == nil
                || looks.contains { $0.settings == grade }
            if (isThere && isFollowed) || (pictures[id] == nil && preview == nil) {
                show(image, grade, edit.livePart, for: id)
            } else {
                if !isThere { send(image, level: level, to: placement.renderer) }
                if !isFollowed, let grade { makeLooks([grade, settings], edit) }
            }
        }
        // A quick picture of a part is there already, and shows in the last whole one until the next whole one is there.
        if let edit, edit.preview, let part = edit.livePart, preview?.part?.image !== part.image {
            show(preview?.image ?? held?.picture.image ?? edit.previewSource, preview?.settings, part, for: id)
        }
        if let edit { editing = edit }
        /// `image`, made with `old` settings, as the ones there are now would change it: at once, while the picture they
        /// make is worked out.
        func following(_ image: CIImage, madeWith old: CameraRawSettings?) -> (image: CIImage, print: String)? {
            guard let edit, !isViewing, !edit.goesQuick, let old, old != settings, old.optics == settings.optics else { return nil }
            guard let now = looks.last(where: { $0.settings == settings }) ?? looks.last, let then = looks.last(where: { $0.settings == old }) else {
                makeLooks([old, settings], edit)
                return nil
            }
            if now.settings != settings || !canFollow(settings) { makeLooks([old, settings], edit) }
            guard now.number != then.number else { return nil }
            let after: CIImage?, before: CIImage?
            if now.settings.reach != then.settings.reach, let small = now.small, let old = then.small {
                (after, before) = (placement.place(small, transform: edit.transform), placement.place(old, transform: edit.transform))
            } else if now.cube != then.cube {
                // The new table's colors go into a texture of their own first. Worked out in one render with the old one's,
                // Core Image can take the two tables for one: nothing has changed, then, and the canvas stood still for as
                // long as a slider of a large picture's layer was dragged. Only what's on screen of them.
                let looked = Self.look(below, now.cube, hdr: depth == .hdr)
                let apart = looked.flatMap { placement.renderer.keep($0.cropped(to: placement.shows?.intersection(image.extent) ?? image.extent)) }
                (after, before) = (apart ?? looked, Self.look(below, then.cube, hdr: depth == .hdr))
            } else { return nil }
            guard let after, let before, let image = FollowingKernel.apply(image, now: after, then: before, keepsCoverage: true) else { return nil }
            return (image, "as \(now.number) from \(then.number)")
        }
        if !isViewing, isSteady, let edit, edit.preview, depth == .eight, !stands(id, for: key), let image = edit.wholePreview, preview?.image === image,
           edit.preparedIsGrade, edit.preparedSettings?.cameraRaw.asLayer == settings {
            // At 8 bits it is the picture.
            adopt(image, frame: CGRect(origin: edit.transform.origin, size: edit.transform.size), key: key, base: baseTransform,
                  brightness: edit.previewBrightness, for: id)
        }
        if isSteady, let picture = pictures[id], picture.isStandIn, picture.key.under == Self.anything {
            // Put there before the layer was first drawn: now it's known for what.
            pictures[id] = Picture(number: picture.number, key: key, isStandIn: true, image: picture.image, frame: picture.frame, cube: nil,
                                   base: baseTransform, under: nil)
        }
        if stands(id, for: key), !isViewing {
            pictures[id]?.under = steady[id]?.under
            guard let picture = pictures[id], let image = placed(picture.image, lying(in: picture.frame), with: nil) else { return nil }
            return (image, "shown \(picture.number)")
        }
        // At 8 bits the panel's preview on its way will be it.
        if isSteady, depth != .eight || (edit?.previewTask == nil && edit?.showsQuick != true) {
            make(id, key: key, base: baseTransform, isEditing: edit != nil, session: session)
        }
        if let edit, edit.preview, let preview, preview.id == id, let shown = placed(preview.image, edit.transform, with: preview.part) {
            // By its number: quick pictures come and go, and the next may well lie where the last one did.
            let line = "shown \(preview.part == nil ? "preview" : "part") \(preview.number)"
            showedPaint = preview.part?.paint.isOn ?? (preview.settings == nil)
            if preview.part == nil, let followed = following(shown, madeWith: preview.settings) { return (followed.image, "\(line) \(followed.print)") }
            return (shown, line)
        }

        if let picture = pictures[id] {
            // Only the settings have changed: the picture they had, until theirs is there.
            if picture.key.under == key.under, let image = placed(picture.image, lying(in: picture.frame), with: picture.part) {
                if picture.part == nil, let followed = following(image, madeWith: picture.key.settings) { return (followed.image, "shown \(picture.number) \(followed.print)") }
                return (image, "shown \(picture.number)")
            }
            // Clipped to a layer being moved, it goes along.
            if let from = picture.base, let to = baseTransform, from != to,
               let image = placed(picture.image, lying(in: picture.frame).carried(from: from, to: to), with: picture.part) {
                return (image, "shown \(picture.number) at \(to)")
            }
            // What's under it is changing: the picture, changed by what that change comes to through the settings. The view
            // may have moved since: the two that are compared are placed as they were then, as sharp as each other, and
            // carried along. Not once the document itself is another size: what it shows lies elsewhere in it.
            if picture.key.size == key.size, let was = picture.under, let cube = picture.cube,
               let image = was.placement.place(picture.image, transform: lying(in: picture.frame)),
               let now = Self.look(below, cube, hdr: depth == .hdr), let then = Self.look(was.image, cube, hdr: depth == .hdr),
               let following = FollowingKernel.apply(carried(image, from: was.placement), now: now, then: carried(then, from: was.placement)) {
                return (following, "shown \(picture.number) following \(was.number)")
            }
        }
        // Nothing to go by yet: what the settings make of each color alone.
        let cube = pictures[id].flatMap { $0.key.settings == settings ? $0.cube : nil } ?? quickCube(id, settings)
        guard let cube, let image = Self.look(below, cube, hdr: depth == .hdr) else { return nil }
        return (image, "shown alone")
    }

    private static func depth(of document: CanvasDocument) -> Depth {
        document.layers.contains { $0.asset?.isHDR == true } ? .hdr : document.layers.contains { $0.asset?.deep != nil } ? .sixteen : .eight
    }

    /// What was under each layer when the Core Graphics canvas last drew it, with a number for it.
    private var unders: [UUID: (snapshot: ProjectSnapshot, number: Int)] = [:]
    /// What `layer` shows on the Core Graphics canvas, which has pictures the GPU can't take: the picture made for what
    /// `under` draws, or until that is there the one before, when only the settings have changed since. Nil when there is
    /// none, or while something in progress shows under it (`under` is nil): then each color is graded alone.
    func shown(_ layer: ImageLayer, _ adjustment: LayerAdjustment, over under: ProjectSnapshot?, session: EditorSession) -> (image: CGImage, frame: CGRect)? {
        guard let document = session.document else { return nil }
        let id = layer.id, settings = adjustment.cameraRaw, depth = Self.depth(of: document)
        let edit = session.adjustmentEditingID == id && session.filterEdit?.kind == .cameraRaw ? session.filterEdit : nil
        let isViewing = edit?.preview == true && edit?.showsCameraRawView == true
        guard !settings.isIdentity || isViewing else { latest[id] = nil; return nil }
        // Shown by the last frame already, for the very same document: the GPU's picture will do.
        if under != nil, !isViewing, session.moviePreview == nil, let last = latest[id], last.settings == settings, stands(id, for: last),
           document == drawn, let picture = pictures[id] {
            return (picture.image, picture.frame)
        }
        if let under, unders[id]?.snapshot.shows(theSameAs: under) != true {
            count += 1
            unders[id] = (under, count)
        }
        let key = Key(under: [under == nil ? "transient" : "drawn \(unders[id]?.number ?? 0)"], images: KeptImages(), settings: settings,
                      seed: adjustment.resolvedNoiseSeed, depth: depth, size: document.size, isRecolored: false)
        latest[id] = key
        if edit?.preview == false, !stands(id, for: key), let held, held.id == id, held.picture.key == key { pictures[id] = held.picture }
        let base = layer.maskSourceID.flatMap { id in document.layers.first { $0.id == id } }.map { session.displayedTransform(for: $0) }
        let preview = edit?.preview == true ? edit?.preparedPreview.map { ($0, CGRect(origin: edit!.transform.origin, size: edit!.transform.size)) } : nil
        if let edit, let whole = edit.wholePreview, let preview, under != nil, !isViewing, depth == .eight, !stands(id, for: key), edit.preparedIsGrade,
           edit.preparedSettings?.cameraRaw.asLayer == settings {
            adopt(whole, frame: preview.1, key: key, base: base, brightness: edit.previewBrightness, for: id)
        }
        if stands(id, for: key), !isViewing { return pictures[id].map { ($0.image, $0.frame) } }
        if under != nil, depth != .eight || (edit?.previewTask == nil && edit?.showsQuick != true) {
            make(id, key: key, base: base, isEditing: edit != nil, forGPU: false, session: session)
        }
        if let preview { return preview }
        guard let picture = pictures[id], picture.key.under == key.under || picture.key.under == Self.anything else { return nil }
        return (picture.image, picture.frame)
    }

    /// What the frames so far have asked for and shown. Put back after one the GPU couldn't draw, before the Core Graphics
    /// canvas does: asked by both in turn, neither's pictures would ever be there.
    struct State {
        fileprivate let latest: [UUID: Key], steady: [UUID: (prints: [String], under: Under)], waiting: [UUID: Key], pictures: [UUID: Picture]
    }
    var state: State {
        get { State(latest: latest, steady: steady, waiting: waiting, pictures: pictures) }
        set { (latest, steady, waiting, pictures) = (newValue.latest, newValue.steady, newValue.waiting, newValue.pictures) }
    }

    /// The layers the frame drew: what another one showed is kept while it's hidden, and let go once it's deleted.
    func endFrame(_ drawn: Set<UUID>, of document: CanvasDocument) {
        self.drawn = document
        guard !latest.isEmpty || !pictures.isEmpty else { return }
        latest = latest.filter { drawn.contains($0.key) }
        steady = steady.filter { drawn.contains($0.key) }
        unders = unders.filter { drawn.contains($0.key) }
        guard pictures.keys.contains(where: { !drawn.contains($0) }) else { return }
        let kept = Set(document.layers.filter { $0.adjustment?.kind == .cameraRaw }.map(\.id))
        pictures = pictures.filter { kept.contains($0.key) }
        revisions = revisions.filter { kept.contains($0.key) }
    }

    /// Lets go of every picture, of those on their way, and of the document they were made for.
    func clear() {
        for case let image? in pictures.values.flatMap({ [$0.image, $0.part?.image] }) { GPUCanvasRenderer.shared?.release(image) }
        for one in making.values { one.task.cancel() }
        pictures = [:]; latest = [:]; steady = [:]; unders = [:]; waiting = [:]; making = [:]
        last = nil
        without = nil
        held = nil
        preview = nil
        drawn = nil
        letGoOfSent()
        stopFollowing()
    }

    /// The panel opens on `id`.
    func beginEditing(_ id: UUID) {
        held = pictures[id].map { (id, $0) }
        preview = nil
        stopFollowing()
    }
    /// It closes. Cancelled, the layer shows what it did before; otherwise `preview`, the last one, stays up until the
    /// layer's own picture is there, and `part` in it.
    func endEditing(_ id: UUID, cancelled: Bool, preview: CGImage?, part: CameraRawLivePart?, isQuick: Bool, at transform: LayerTransform) {
        if cancelled, let held, held.id == id {
            pictures[id] = held.picture
        } else if let preview, let key = latest[id], !stands(id, for: key) {
            count += 1
            pictures[id] = Picture(number: count, key: key, isStandIn: true, isQuick: isQuick, image: preview, part: part,
                                   frame: CGRect(origin: transform.origin, size: transform.size), cube: nil, base: pictures[id]?.base, under: nil)
        }
        held = nil
        let last = [self.preview?.image, self.preview?.part?.image, part?.image]
        self.preview = nil
        letGo(of: last)
        letGoOfSent()
        stopFollowing()
    }

    private func stopFollowing() {
        while !looks.isEmpty { forget(at: looks.count - 1) }
        reduced = nil
        straightened = nil
        editing = nil
    }

    /// Sends the panel's `image` to the GPU, one at a time: the newest there is when that one has arrived goes next.
    private func send(_ image: CGImage, level: Int, to renderer: GPUCanvasRenderer) {
        guard sending == nil else { return }
        if sent !== image { letGoOfSent() }
        sent = image
        sending = ObjectIdentifier(image)
        Task { [weak self] in
            await renderer.send(image, level: level)
            guard let self else { renderer.release(image); return }
            sending = nil
            // The panel has closed meanwhile.
            if sent !== image, !shows(image) { renderer.release(image) }
            whenReady?()
        }
    }
    /// The last picture sent, unless it shows: nothing will draw it, and kept as long as other pictures' are, the textures of
    /// a third of a second's drag came to more than a gigabyte.
    private func letGoOfSent() {
        if let sent { letGo(of: sent) }
        sent = nil
    }
    /// Lets go of the textures of a picture of the panel's that nothing here shows.
    func letGo(of image: CGImage) {
        if !shows(image) { GPUCanvasRenderer.shared?.release(image) }
    }
    private func letGo(of images: [CGImage?]) {
        for case let image? in images { letGo(of: image) }
    }
    private func shows(_ image: CGImage) -> Bool {
        let shown = pictures.values + [held?.picture].compactMap { $0 }
        return preview?.image === image || preview?.part?.image === image || shown.contains { $0.image === image || $0.part?.image === image }
    }
    /// Shows the panel's `image` for its layer, with `part` in it, from now on.
    private func show(_ image: CGImage, _ settings: CameraRawSettings?, _ part: CameraRawLivePart?, for id: UUID) {
        let old = [preview?.image, preview?.part?.image]
        count += 1
        preview = (id, image, settings, part, count)
        letGo(of: old)
    }

    /// What `settings`, the ones shown and the newest, come to, where that isn't there yet. What is asked for meanwhile is
    /// asked for again by the next frame.
    private func makeLooks(_ settings: [CameraRawSettings], _ edit: FilterEdit) {
        guard !isMakingLooks, let brightness = edit.previewBrightness else { return }
        isMakingLooks = true
        let known = settings.map { one in looks.last { $0.settings == one } }
        let place = edit.previewMapping, source = edit.previewSource, size = CGSize(width: source.width, height: source.height), isLarge = source.width * source.height > largeAbove
        let factor = min(1, sqrt(Double(max(largeAbove, 10_000)) * 0.4 / Double(source.width * source.height)))
        let ready = reduced?.source == ObjectIdentifier(source) ? reduced?.image : nil
        Task { [weak self] in
            let made = await Task.detached(priority: .userInitiated) { () -> (cubes: [Data?], small: [CGImage?], source: CGImage?) in
                let cubes = zip(settings, known).map { $1?.cube ?? (try? $0.perPixelCube(brightness: brightness)) }
                // A small picture's own preview is as quick.
                guard isLarge, settings[0].reach != settings[1].reach, let source = ready ?? Self.reduced(source, by: factor) else { return (cubes, known.map { $0?.small }, ready) }
                return (cubes, zip(settings, known).map { one, known in
                    if let small = known?.small { return small }
                    // Grain, sharpening and noise lie finer than its pixels.
                    var one = one
                    one.grainAmount = 0
                    one.detail = CameraRawDetailSettings()
                    return try? one.apply(source, scale: Double(source.width) / size.width, brightness: brightness, usesGPU: false, sixteenBit: false,
                                          place: CGAffineTransform(scaleX: size.width / CGFloat(source.width), y: size.height / CGFloat(source.height)).concatenating(place))
                }, source)
            }.value
            guard let self else { return }
            isMakingLooks = false
            // The panel it was for may have closed.
            guard editing === edit else { return }
            if let image = made.source { reduced = (ObjectIdentifier(source), image) }
            for (index, one) in settings.enumerated() {
                if let place = looks.lastIndex(where: { $0.settings == one }) {
                    if looks[place].small == nil { looks[place].small = made.small[index] }
                } else if let cube = made.cubes[index] {
                    count += 1
                    let look = Look(settings: one, number: count, cube: cube, small: made.small[index])
                    // The newest settings' last: they stand in for the ones after them.
                    if index == settings.count - 1 { looks.append(look) } else { looks.insert(look, at: 0) }
                }
            }
            // Kept long enough for the preview made with them to arrive, and as long as it shows.
            let shown = pictures.values.map(\.key.settings) + [preview?.settings, settings.last].compactMap { $0 }
            while looks.reduce(0, { $0 + $1.bytes }) > 48_000_000, let old = looks.firstIndex(where: { !shown.contains($0.settings) }) { forget(at: old) }
            whenReady?()
        }
    }

    /// Whether all there is to follow the panel's `settings` by is there, before their picture is made.
    func canFollow(_ settings: CameraRawSettings) -> Bool {
        guard let look = looks.last(where: { $0.settings == settings }) else { return false }
        guard let edit = editing, edit.previewSource.width * edit.previewSource.height > largeAbove, let old = preview?.settings, old.reach != settings.reach
        else { return true }
        return look.small != nil && looks.last { $0.settings == old }?.small != nil
    }

    private func forget(at index: Int) {
        if let small = looks.remove(at: index).small { GPUCanvasRenderer.shared?.release(small) }
    }

    nonisolated private static func reduced(_ image: CGImage, by factor: Double) -> CGImage? {
        let width = max(1, Int((Double(image.width) * factor).rounded())), height = max(1, Int((Double(image.height) * factor).rounded()))
        guard let context = try? BrushRaster.context(width: width, height: height, mask: false) else { return nil }
        BrushRaster.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height), mask: false, context: context)
        return context.makeImage()
    }

    private static let anything = ["anything"]
    /// Shows `image` for a layer just added, until its own picture is there.
    func standIn(_ image: CGImage, for id: UUID, frame: CGRect) {
        count += 1
        let key = Key(under: Self.anything, images: KeptImages(), settings: CameraRawSettings(), seed: 0, depth: .eight, size: .zero, isRecolored: false)
        pictures[id] = Picture(number: count, key: key, isStandIn: true, image: image, frame: frame, cube: nil, base: nil, under: nil)
    }

    // MARK: Making them

    private func make(_ id: UUID, key: Key, base transform: LayerTransform?, isEditing: Bool, forGPU: Bool = true, session: EditorSession) {
        guard waiting[id] != key, making[id]?.key != key else { return }
        waiting[id] = key
        // On the run loop, so it waits while a drag keeps the canvas busy; and a moment longer when what's under it has
        // changed, which may well go on changing, or while its panel is open, whose preview comes first.
        let delay = isEditing ? 0.3 : pictures[id]?.key.under == key.under ? 0.02 : 0.15
        Timer.scheduledTimer(withTimeInterval: delay, repeats: false) { [weak self, weak session] _ in MainActor.assumeIsolated {
            guard let self, self.waiting[id] == key else { return }
            self.waiting[id] = nil
            guard self.latest[id] == key, let session, let shown = session.document?.layers, let snapshot = session.shownSnapshot(of: shown.map { layer in
                var layer = layer
                if layer.id == self.without { layer.isVisible = false }
                return layer
            }, onCanvas: true) else { return }
            // One the document has moved on from ends at its next step, and this one waits for it.
            self.making[id]?.task.cancel()
            self.count += 1
            let before = self.last, number = self.count
            let task = Task { [weak self, weak session] in
                await before?.value
                guard let self, !Task.isCancelled else { return }
                // What the layers under it show already.
                let standing = self.standing(but: id, sixteenBit: key.depth != .eight)
                if isEditing, self.straightened?.serves(key) != true { self.straightened = nil }
                let straightened = isEditing ? self.straightened : nil
                let work = Task.detached(priority: .userInitiated) { Self.picture(id, key, in: snapshot, made: standing, straightened: straightened) }
                let result = await withTaskCancellationHandler { await work.value } onCancel: { work.cancel() }
                if isEditing, !Task.isCancelled, session?.adjustmentEditingID == id, let result { self.straightened = result.straightened }
                if forGPU, let image = result?.image, image.width * image.height > largeAbove, !Task.isCancelled {
                    await GPUCanvasRenderer.shared?.send(image, level: level)
                }
                self.finish(id, key: key, number: number, base: transform, result)
            }
            self.making[id] = (key, number, task)
            self.last = task
        } }
    }

    private struct Result: Sendable {
        let image: CGImage
        let frame: CGRect
        let cube: Data?
        let straightened: Straightened?
    }

    nonisolated private static func picture(_ id: UUID, _ key: Key, in snapshot: ProjectSnapshot, made: [UUID: (image: CGImage, frame: CGRect)],
                                            straightened: Straightened?) -> Result? {
        guard !Task.isCancelled, let input = try? straightened?.input
                ?? SnapshotCompositor.picture(under: id, in: snapshot, sixteenBit: key.depth != .eight, hdr: key.depth == .hdr, made: made),
              !Task.isCancelled else { return nil }
        let straight = straightened ?? (key.settings.optics.lensCorrection == nil ? nil : Straightened(key: key, input: input))
        let settings = key.settings, sixteenBit = key.depth != .eight
        let brightness = CameraRawTables.brightness(of: input.image)
        let usesGPU = !sixteenBit && input.image.width * input.image.height >= MetalCameraRawLookup.minimumPixels
        defer { if usesGPU { MetalCameraRawLookup.shared?.discardBuffers() } }
        // At 8 bits the brightness is the one the filter measures; at more, it measures those pixels itself.
        guard var image = try? settings.apply(input.image, seed: key.seed, brightness: sixteenBit ? nil : brightness, usesGPU: usesGPU, sixteenBit: sixteenBit,
                                               place: CGAffineTransform(a: input.frame.width / CGFloat(input.image.width), b: 0, c: 0,
                                                                        d: input.frame.height / CGFloat(input.image.height), tx: input.frame.minX, ty: input.frame.minY),
                                               lensCache: straight?.lens)
        else { return nil }
        if key.depth == .sixteen, !key.isRecolored, let shown = try? DeepLayer.dithered(image) { image = shown }
        return Result(image: image, frame: input.frame, cube: try? settings.perPixelCube(brightness: brightness), straightened: straight)
    }

    private func finish(_ id: UUID, key: Key, number: Int, base: LayerTransform?, _ result: Result?) {
        // Changed and changed back, the same picture may have been asked for again meanwhile: this one will do.
        if let asked = making[id], asked.number == number || (result != nil && asked.key == key) {
            if asked.number != number { asked.task.cancel() }
            making[id] = nil
        }
        if making.isEmpty { last = nil }
        // It is good for what the layer shows now, or, while that's changing, to follow the change from.
        guard let result, let now = latest[id], now == key || steady[id]?.prints == key.under || pictures[id] == nil else { return }
        made += 1
        put(Picture(number: number, key: key, image: result.image, frame: result.frame, cube: result.cube, base: base, under: nil), for: id)
        whenReady?()
    }

    private func adopt(_ image: CGImage, frame: CGRect, key: Key, base: LayerTransform?, brightness: CameraRawTables.Brightness?, for id: UUID) {
        making[id]?.task.cancel()
        making[id] = nil
        waiting[id] = nil
        count += 1
        let number = count, settings = key.settings
        put(Picture(number: number, key: key, image: image, frame: frame, cube: nil, base: base, under: nil), for: id)
        Task { [weak self] in
            let cube = await Task.detached(priority: .utility) { try? settings.perPixelCube(brightness: brightness ?? CameraRawTables.Brightness()) }.value
            if self?.pictures[id]?.number == number { self?.pictures[id]?.cube = cube }
        }
    }

    private func put(_ picture: Picture, for id: UUID) {
        let old = [pictures[id]?.image, pictures[id]?.part?.image]
        pictures[id] = picture
        letGo(of: old)
        if let steady = steady[id], steady.prints == picture.key.under { pictures[id]?.under = steady.under }
    }

    private var quick: (id: UUID, settings: CameraRawSettings, cube: Data)?
    private func quickCube(_ id: UUID, _ settings: CameraRawSettings) -> Data? {
        if let quick, quick.id == id, quick.settings == settings { return quick.cube }
        guard let cube = try? settings.perPixelCube(brightness: CameraRawTables.Brightness()) else { return nil }
        quick = (id, settings, cube)
        return cube
    }

    fileprivate static func look(_ image: CIImage, _ cube: Data, hdr: Bool) -> CIImage? {
        func looked(_ image: CIImage) -> CIImage {
            image.applyingFilter("CIColorCube", parameters: ["inputCubeDimension": CameraRawLayer.dimension(of: cube), "inputCubeData": cube])
        }
        return hdr ? GPUAdjustment.dividingHighlights(of: image, looked) : looked(image)
    }
}

/// The Camera Raw filter's preview following its sliders on the canvas while the preview they make is on its way:
/// grading all of a large photo takes longer than a frame, and zoomed in, a smaller copy would be seen as one. It takes
/// two color tables: what the settings of the preview that shows make of each color alone, brought along with it, and
/// what the sliders' newest do, made off the main thread in a few milliseconds.
@MainActor final class CameraRawFilterFollowing {
    /// Settings, what they make of each color alone (`perPixelCube`), and how many changes had been made when they were set.
    struct Table {
        let settings: CameraRawSettings
        let cube: Data
        let change: Int
    }
    /// The showing preview's. Nil when it isn't one to follow from.
    var shown: Table?
    private var next: Table?
    /// The changes made to the sliders since the panel opened.
    private(set) var changes = 0
    private var wanted: CameraRawSettings?
    private var isMaking = false

    /// The sliders are at `settings` now. `ready` is told when there's a table to draw them by.
    func follow(_ settings: CameraRawSettings, brightness: CameraRawTables.Brightness, ready: @escaping () -> Void) {
        changes += 1
        wanted = settings
        make(brightness, ready)
    }

    /// One table at a time: the newest settings there are go next.
    private func make(_ brightness: CameraRawTables.Brightness, _ ready: @escaping () -> Void) {
        guard !isMaking, let settings = wanted else { return }
        let change = changes
        wanted = nil
        isMaking = true
        Task { [weak self] in
            let cube = await Task.detached(priority: .userInitiated) { try? settings.perPixelCube(brightness: brightness) }.value
            guard let self else { return }
            isMaking = false
            if let cube {
                next = Table(settings: settings, cube: cube, change: change)
                ready()
            }
            make(brightness, ready)
        }
    }

    /// `preview`, made from `source` and placed as it is, changed by what going on to the sliders' newest settings comes
    /// to. Nil when it shows them already, or when that can't be told color by color.
    func apply(to preview: CIImage, from source: CIImage, renderer: GPUCanvasRenderer, shows: CGRect?) -> CIImage? {
        guard let shown, let next, next.change > shown.change, next.cube != shown.cube, next.settings.reach == shown.settings.reach,
              next.settings.optics == shown.settings.optics, let looked = CameraRawPictures.look(source, next.cube, hdr: false) else { return nil }
        // Into a texture of its own first, as a layer's is: worked out in one render with the old table's colors, Core
        // Image can take the two tables for one.
        let after = renderer.keep(looked.cropped(to: shows?.intersection(preview.extent) ?? preview.extent)) ?? looked
        guard let before = CameraRawPictures.look(source, shown.cube, hdr: false) else { return nil }
        return FollowingKernel.apply(preview, now: after, then: before, keepsCoverage: true)
    }
}

nonisolated extension CameraRawSettings {
    /// Whether a picture graded with these has each pixel where its source does, to be followed color by color.
    var keepsPixelsInPlace: Bool { !adjustsGeometry && !optics.movesPixels && optics.lensCorrection == nil }
    /// Only what takes pixels elsewhere: Geometry and the lens's correction.
    var movesOnly: Self {
        var result = Self()
        result.geometry = geometry
        result.optics.distortion = optics.distortion
        result.optics.enableLensProfile = optics.enableLensProfile
        result.optics.profileDistortion = optics.profileDistortion
        result.optics.profileVignetting = 0
        result.optics.lens = optics.lens
        return result
    }
    /// Whether it has each pixel where one graded with `other` does.
    func keepsPixels(where other: Self) -> Bool {
        geometry == other.geometry && optics.distortion == other.optics.distortion && optics.enableLensProfile == other.optics.enableLensProfile
            && optics.profileDistortion == other.optics.profileDistortion && optics.lensCorrection == other.optics.lensCorrection
    }
}

nonisolated private extension CameraRawSettings {
    /// The sliders that read a pixel's neighbors or its place, but for the ones finer than a reduced picture shows.
    var reach: [Double] {
        var people: [Double] = []
        if let tone = skinTone, let group = tone.group {
            for person in group.people { people += [tone.uniformity(of: person), person.color?.red ?? 0, person.color?.green ?? 0, person.color?.blue ?? 0] }
        }
        return people + [shadows, texture, clarity, dehaze, glow, glowRange, glowSpread, glowWarmth, Double(CameraRawGlowStyle.allCases.firstIndex(of: glowStyle) ?? 0),
         vignetteAmount, vignetteMidpoint, vignetteRoundness, vignetteFeather, vignetteHighlights,
         Double(CameraRawVignetteStyle.allCases.firstIndex(of: vignetteStyle) ?? 0)]
    }
}

private extension LayerTransform {
    /// This box taken along as another goes `from` one place `to` another: moved, scaled and turned with it.
    func carried(from: LayerTransform, to: LayerTransform) -> LayerTransform {
        let middle = to.point(from.unit(center)), sx = to.size.width / from.size.width, sy = to.size.height / from.size.height
        var result = self
        result.size = CGSize(width: size.width * sx, height: size.height * sy)
        result.origin = CGPoint(x: middle.x - result.size.width / 2, y: middle.y - result.size.height / 2)
        result.rotation += to.rotation - from.rotation
        if to.flipX != from.flipX { result.flipX.toggle() }
        if to.flipY != from.flipY { result.flipY.toggle() }
        return result
    }
}

/// A finished picture following a change under it: its colors, plus what the change comes to once each color is graded
/// alone (`now` less `then`). Where nothing has changed it is the picture as it stands. The result covers what `now` does,
/// or, when only the settings have changed, what the picture did.
final class FollowingKernel: CIImageProcessorKernel {
    static func apply(_ picture: CIImage, now: CIImage, then: CIImage, keepsCoverage: Bool = false) -> CIImage? {
        let extent = keepsCoverage ? picture.extent : now.extent
        guard pipeline != nil, !extent.isInfinite, !extent.isEmpty else { return nil }
        return try? apply(withExtent: extent.integral, inputs: [picture, now, then], arguments: ["keepsCoverage": keepsCoverage]).cropped(to: extent)
    }

    override class var outputFormat: CIFormat { .RGBAh }
    override class func formatForInput(at input: Int32) -> CIFormat { .RGBAh }
    override class func roi(forInput input: Int32, arguments: [String: Any]?, outputRect: CGRect) -> CGRect { outputRect }

    nonisolated private static let pipeline: MTLComputePipelineState? = {
        guard let device = MTLCreateSystemDefaultDevice(), let library = try? device.makeLibrary(source: source, options: nil),
              let function = library.makeFunction(name: "following") else { return nil }
        return try? device.makeComputePipelineState(function: function)
    }()

    override class func process(with inputs: [CIImageProcessorInput]?, arguments: [String: Any]?, output: CIImageProcessorOutput) throws {
        guard let inputs, inputs.count == 3, let destination = output.metalTexture, let command = output.metalCommandBuffer, let pipeline,
              let encoder = command.makeComputeCommandEncoder() else { throw ExportError.render }
        // Core Image hands over textures with their first row at the top of their region.
        var offsets = [SIMD2<Float>](repeating: .zero, count: 3)
        encoder.setComputePipelineState(pipeline)
        for (index, input) in inputs.enumerated() {
            guard let texture = input.metalTexture else { encoder.endEncoding(); throw ExportError.render }
            offsets[index] = SIMD2(Float(output.region.minX - input.region.minX), Float(input.region.maxY - output.region.maxY))
            encoder.setTexture(texture, index: index)
        }
        encoder.setTexture(destination, index: 3)
        encoder.setBytes(&offsets, length: MemoryLayout<SIMD2<Float>>.stride * 3, index: 0)
        var keeps: Int32 = arguments?["keepsCoverage"] as? Bool == true ? 1 : 0
        encoder.setBytes(&keeps, length: MemoryLayout<Int32>.size, index: 1)
        encoder.dispatchThreads(MTLSize(width: destination.width, height: destination.height, depth: 1),
                                threadsPerThreadgroup: MTLSize(width: 16, height: 16, depth: 1))
        encoder.endEncoding()
    }

    nonisolated private static let source = """
#include <metal_stdlib>
using namespace metal;

kernel void following(texture2d<float, access::read> picture [[texture(0)]], texture2d<float, access::read> now [[texture(1)]],
                      texture2d<float, access::read> before [[texture(2)]], texture2d<float, access::write> result [[texture(3)]],
                      constant float2 *offsets [[buffer(0)]], constant int &keepsCoverage [[buffer(1)]], uint2 pixel [[thread_position_in_grid]]) {
    float2 place = float2(pixel);
    float4 a = picture.read(uint2(place + offsets[0])), b = now.read(uint2(place + offsets[1])), c = before.read(uint2(place + offsets[2]));
    if (keepsCoverage != 0 && (a.a <= 0.0 || b.a <= 0.0 || c.a <= 0.0)) { result.write(a, pixel); return; }
    if (b.a <= 0.0) { result.write(float4(0.0), pixel); return; }
    float3 color = b.rgb / b.a;
    // Colors as they are, not multiplied by their coverage.
    if (a.a > 0.0 && c.a > 0.0) {
        float3 shown = a.rgb / a.a;
        float brightest = max(1.0, max(max(max(shown.r, shown.g), shown.b), max(max(color.r, color.g), color.b)));
        color = clamp(shown + color - c.rgb / c.a, 0.0, brightest);
    }
    float alpha = keepsCoverage != 0 ? a.a : b.a;
    result.write(float4(color * alpha, alpha), pixel);
}
"""
}
