import CoreGraphics
import CoreImage
import Foundation
import ImageIO

/// What the View menu's scopes show: the whole picture as the canvas has it, counted from a small copy. The canvas hands one
/// over with its frames while all of the picture is in view, so they follow a slider or a brush; otherwise one is drawn once
/// the picture has been still for a moment.
@MainActor @Observable final class DocumentScopes {
    /// A picture to match this one by.
    struct Reference {
        let id = UUID()
        let name: String
        let image: CGImage
        /// What was counted of it when it was this picture: a selection or a mask, which it has no other way to know.
        var kept: (region: ScopeRegion, coverage: ScopeCoverage)?
        /// Its own skin, once looked for.
        var skin: ScopeCoverage?
        var isSearched = false
    }

    private(set) var scope: CameraRawScope?
    private(set) var reference: Reference?
    private(set) var referenceScope: CameraRawScope?
    var showsReference = true { didSet { count() } }
    /// The color under the pointer, on the canvas.
    private(set) var mark: ScopeMark?
    private(set) var modes: [CameraRawScopeMode] = [.histogram]
    private(set) var region: ScopeRegion = .whole
    private(set) var zoom = 1
    /// Skin is being looked for, to count that alone; why there is none to count.
    private(set) var findsSkin = false
    private(set) var skinMessage: String?
    /// Why a picture could not be made the reference, until another is chosen or the panel closes.
    var referenceMessage: String?

    private(set) weak var session: EditorSession?
    /// The panel is up, and there to be counted for.
    @ObservationIgnored private(set) var isOpen = false
    /// What is counted, and when it came.
    @ObservationIgnored private(set) var picture: CGImage?
    @ObservationIgnored private var tookFrame: ContinuousClock.Instant?
    @ObservationIgnored private var measuring: Task<Void, Never>?
    @ObservationIgnored private(set) var counting: Task<Void, Never>?
    @ObservationIgnored private var countsAgain = false
    @ObservationIgnored private(set) var coverage: (of: ScopeCoverageSource, picture: CGSize, document: CGSize, made: ScopeCoverage)?
    @ObservationIgnored private var skin: (of: SkinPlaces, made: ScopeCoverage?)?
    @ObservationIgnored private(set) var skinSearch: Task<Void, Never>?
    @ObservationIgnored private var pointer: CGPoint?
    /// A frame is on its way from the GPU; another one has been drawn since.
    @ObservationIgnored private var isReading = false
    @ObservationIgnored private var missedFrame = false
    /// Between two frames taken: about twenty a second, whatever the canvas makes.
    @ObservationIgnored var spacing = Duration.milliseconds(50)
    /// How long the picture stays as it is before it's drawn to be counted. Set by tests.
    @ObservationIgnored var rests = Duration.milliseconds(400)
    /// And before skin is looked for again: long enough for the next stroke of a brush to come first. Set by tests.
    @ObservationIgnored var restsAfter = Duration.seconds(1)
    /// What finds the skin in a picture. Set by tests.
    @ObservationIgnored var findSkin: @Sendable (CGImage) throws -> CGImage = { try CameraRawMaskPicture($0).cutout(.skin) }

    /// The longest side of what is counted.
    nonisolated static let side = 1024

    /// Shows `session`'s picture from now on, the panel's tab having changed or the panel opened. The reference stays: it may
    /// be of the tab before.
    func follow(_ session: EditorSession?) {
        isOpen = true
        guard self.session !== session else { return measure(after: .zero) }
        endSkinSearch()
        self.session?.scopes = nil
        self.session = session
        session?.scopes = self
        scope = nil; picture = nil; coverage = nil; skin = nil; mark = nil; pointer = nil; tookFrame = nil; skinMessage = nil
        measure(after: .zero)
    }
    /// The panel has closed: nothing is counted for it any more.
    func stop() {
        isOpen = false
        measuring?.cancel()
        endSkinSearch()
        session?.scopes = nil
        session = nil
        picture = nil
        coverage = nil
        referenceMessage = nil
    }

    func show(_ modes: [CameraRawScopeMode], zoom: Int, region: ScopeRegion) {
        // Chosen again, skin is looked for again.
        let isChosenAgain = modes == self.modes && zoom == self.zoom && region == self.region
        guard !isChosenAgain || skinMessage != nil else { return }
        if isChosenAgain || region != self.region { skin = nil; skinMessage = nil }
        self.modes = modes
        self.zoom = zoom
        self.region = region
        count()
    }

    /// Whether there is such a region to keep the scopes to. Skin is looked for once it's asked for.
    func has(_ region: ScopeRegion) -> Bool { session != nil && (region == .whole || region == .skin || source(region) != nil) }
    /// What the region is made from now: when it changes, the scopes count again.
    var keptTo: ScopeCoverageSource? { source(region) }

    // MARK: The picture

    /// The picture has changed: it's drawn and counted once it rests, unless the canvas has handed it over by then.
    func measure() { measure(after: rests) }
    func measure(after delay: Duration) {
        measuring?.cancel()
        let asked = ContinuousClock.now
        measuring = Task { @MainActor [weak self] in
            try? await Task.sleep(for: delay)
            guard let self, !Task.isCancelled, let session = self.session else { return }
            // The frame with the change in it may have been drawn just before the change was told of here.
            if let tookFrame = self.tookFrame, tookFrame >= asked - .milliseconds(100) { return }
            guard let made = session.scopePicture(side: CGFloat(Self.side)) else { self.scope = nil; self.picture = nil; return }
            self.take(made)
        }
    }

    /// A frame's layers, where they lie in it (`rect`), of a document of `size`. Not one much smaller than what is counted: small
    /// lights and darks are lost in it. After one a little smaller the picture is drawn once it rests, unless the canvas alone has
    /// what is in it. One at a time: `again` has the canvas draw once more when it has drawn others meanwhile, so the last one
    /// is counted.
    func take(_ layers: CIImage, in rect: CGRect, of size: CGSize, _ renderer: GPUCanvasRenderer, again: @escaping @MainActor () -> Void) {
        let factor = min(1, CGFloat(Self.side) / max(size.width, size.height, 1)), share = rect.width / max(1, size.width * factor)
        guard share >= 0.5 else { return }
        guard !isReading else { missedFrame = true; return }
        isReading = true
        let now = ContinuousClock.now, spacing = spacing, from = session
        tookFrame = share > 0.99 || session?.hasEditOnlyOnCanvas == true ? now : nil
        if tookFrame == nil { measure(after: rests) }
        renderer.read(layers, rect, width: max(1, Int((size.width * factor).rounded())), height: max(1, Int((size.height * factor).rounded()))) { made in
            Task { @MainActor [weak self] in
                guard let self else { return }
                if let made, self.session === from { self.take(made) } else if made == nil { self.tookFrame = nil }
                try? await Task.sleep(until: now + spacing, clock: .continuous)
                self.isReading = false
                guard self.missedFrame else { return }
                self.missedFrame = false
                again()
            }
        }
    }

    private func take(_ made: CGImage) {
        picture = made
        if let pointer { point(at: pointer) }
        count()
    }

    /// The pointer is over `point` of the document, or has left the canvas.
    func point(at point: CGPoint?) {
        pointer = point
        let found = point.flatMap { point -> ScopeMark? in
            guard let size = session?.document?.size, let picture, size.width > 0, size.height > 0 else { return nil }
            let x = point.x / size.width, y = point.y / size.height
            guard x >= 0, y >= 0, x < 1, y < 1,
                  let sample = picture.cropping(to: CGRect(x: floor(x * CGFloat(picture.width)), y: floor(y * CGFloat(picture.height)), width: 1, height: 1)),
                  let one = try? BrushRaster.copy(sample), let bytes = one.data?.assumingMemoryBound(to: UInt8.self), bytes[3] > 0 else { return nil }
            func straight(_ channel: Int) -> Int { min(255, (Int(bytes[channel]) * 255 + Int(bytes[3]) / 2) / Int(bytes[3])) }
            return ScopeMark(red: straight(0), green: straight(1), blue: straight(2), column: x)
        }
        if found != mark { mark = found }
    }

    // MARK: Counting

    /// Counts the picture there is, off the main thread; asked again meanwhile, once more after that.
    func count() {
        countsAgain = true
        guard counting == nil else { return }
        counting = Task { @MainActor [weak self] in
            while let self, self.countsAgain {
                self.countsAgain = false
                guard let session = self.session, let picture = self.picture else { break }
                let coverage = await self.preparedCoverage(picture)
                let request = ScopeRequest(modes: Set(self.modes), zoom: self.zoom, coverage: coverage)
                // Every pixel of the small copy: a quarter of them leaves the histogram ragged.
                let made = await Task.detached(priority: .userInitiated) { CameraRawScope.make(picture, step: 1, for: request) }.value
                guard self.session === session else { continue }
                self.scope = made
                await self.countReference()
            }
            self?.counting = nil
        }
    }

    private func source(_ region: ScopeRegion) -> ScopeCoverageSource? {
        switch region {
        case .whole: return nil
        case .skin: return ScopeCoverageSource(region: .skin)
        case .selection:
            guard let selection = session?.selection, !selection.isEmpty else { return nil }
            return ScopeCoverageSource(region: .selection, selection: selection)
        case .mask:
            guard let layer = session?.activeLayer, let mask = session?.scopeMask(of: layer) else { return nil }
            return ScopeCoverageSource(region: .mask, mask: mask.image, place: mask.transform)
        }
    }

    /// What the scopes are kept to, on `picture`; nil for all of it.
    private func preparedCoverage(_ picture: CGImage) async -> ScopeCoverage? {
        guard let source = source(region), let size = session?.document?.size else { coverage = nil; return nil }
        if source.region == .skin { return skinCoverage(picture) }
        let width = picture.width, height = picture.height, grid = CGSize(width: width, height: height)
        if let coverage, coverage.of == source, coverage.picture == grid, coverage.document == size { return coverage.made }
        let mapping = CGAffineTransform(scaleX: size.width / grid.width, y: size.height / grid.height)
        let made = await Task.detached(priority: .userInitiated) { () -> ScopeCoverage? in
            if let selection = source.selection {
                guard let clip = try? selection.clip(canvas: size) else { return nil }
                return try? ScopeCoverage(width: width, height: height, mapping: mapping) { clip.apply(to: $0); $0.fill(clip.rect) }
            }
            guard let mask = source.mask, let place = source.place else { return nil }
            return try? ScopeCoverage(width: width, height: height, mapping: mapping) { FolderMaskClip(image: mask, transform: place).fill($0) }
        }.value
        // Not once the panel has closed: it holds the mask.
        if session != nil { coverage = made.map { (source, grid, size, $0) } }
        return made
    }

    /// The photos shown, where they lie, and what bends them: while that stays the same so does the skin, whatever adjustments
    /// make of its color.
    private struct SkinPlaces: Equatable {
        struct Layer: Equatable {
            let id: UUID, place: LayerTransform, isSeen: Bool, isMasked: Bool, maskPlace: LayerTransform?
            /// Weak: a movie's frames are not to be kept for this.
            weak var image: CGImage?
            weak var mask: CGImage?
            static func == (a: Self, b: Self) -> Bool {
                a.id == b.id && a.place == b.place && a.isSeen == b.isSeen && a.isMasked == b.isMasked && a.maskPlace == b.maskPlace
                    && a.image === b.image && a.mask === b.mask
            }
        }
        /// What a Liquify layer moves, by its field, which is another one after each change.
        struct Warp: Equatable {
            let field: UUID, place: CGAffineTransform?
        }
        let size: CGSize
        let layers: [Layer]
        let warps: [Warp]
        /// Camera Raw's Geometry and lens correction, of the open panel and of the layers.
        let moves: [CameraRawSettings]
    }
    private func skinPlaces() -> SkinPlaces? {
        guard let session, let document = session.scopeDocument else { return nil }
        let raw = session.filterEdit.flatMap { $0.kind == .cameraRaw && $0.preview ? $0.renderSettings().cameraRaw : nil }
        let visible = document.effectiveVisibleIDs, shown = document.layers.filter { visible.contains($0.id) }
        let byID = Dictionary(uniqueKeysWithValues: document.layers.map { ($0.id, $0) })
        return SkinPlaces(size: document.size, layers: shown.filter { $0.adjustment == nil || $0.isLiquifyLayer && $0.adjustment?.liquifySettings?.drawn != nil }.map { layer in
            let mask = layer.mask?.enabledImage
            return SkinPlaces.Layer(id: layer.id, place: session.displayedTransform(for: layer), isSeen: layer.effectiveOpacity(in: byID) > 0,
                                    isMasked: mask != nil, maskPlace: mask == nil ? nil : session.displayedMaskPlacement(for: layer),
                                    image: session.displayedAsset(for: layer, onCanvas: true)?.image, mask: mask)
        }, warps: shown.compactMap { layer in
            guard layer.isLiquifyLayer, let settings = session.displayedAdjustment(for: layer)?.liquifySettings, let field = settings.drawn else { return nil }
            return SkinPlaces.Warp(field: field.id, place: settings.placement)
        }, moves: shown.compactMap { $0.adjustment?.kind == .cameraRaw ? $0.adjustment?.cameraRaw.movesOnly : nil } + (raw.map { [$0.movesOnly] } ?? []))
    }

    private func endSkinSearch() {
        skinSearch?.cancel()
        findsSkin = false
    }
    /// The skin last found, and a search for it again once other photos are shown, or elsewhere, and have come to rest.
    private func skinCoverage(_ picture: CGImage) -> ScopeCoverage? {
        guard let places = skinPlaces(), skin?.of != places else { return skin?.made }
        let isFirst = skin == nil
        // The first search goes on; a later one begins anew with each change of place.
        if isFirst, findsSkin { return nil }
        if !isFirst { skinSearch?.cancel() }
        findsSkin = true
        let find = findSkin, rest = restsAfter
        skinSearch = Task { @MainActor [weak self] in
            if !isFirst { try? await Task.sleep(for: rest) }
            guard let self, !Task.isCancelled else { return }
            guard let picture = self.picture, let places = self.skinPlaces() else { self.findsSkin = false; return }
            let found = await Task.detached(priority: isFirst ? .userInitiated : .utility) { Result { try ScopeCoverage(find(picture)) } }.value
            guard !Task.isCancelled else { return }
            self.findsSkin = false
            guard self.region == .skin else { return }
            self.skin = (places, (try? found.get()).flatMap { $0.isEmpty ? nil : $0 })
            switch found {
            case .success(let made): self.skinMessage = made.isEmpty ? String(localized: "No skin was found in the picture.") : nil
            case .failure(let error): self.skinMessage = error.localizedDescription
            }
            self.count()
        }
        return skin?.made
    }

    // MARK: The reference

    /// Keeps the picture as it is now, named `name`, to match another one, or itself later on, by.
    func keepAsReference(named name: String) {
        guard let picture else { return }
        var made = Reference(name: name, image: picture)
        if region == .selection || region == .mask, let coverage, coverage.of.region == region { made.kept = (region, coverage.made) }
        if region == .skin, let skin { made.skin = skin.made; made.isSearched = true }
        put(made)
    }
    /// Takes the picture in a file for one. Read small and upright, as any picture the system can.
    func chooseReference(_ url: URL) async {
        let image = await Task.detached(priority: .userInitiated) { () -> CGImage? in
            let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
                                            kCGImageSourceThumbnailMaxPixelSize: Self.side]
            guard let source = CGImageSourceCreateWithURL(url as CFURL, nil), let small = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
            else { return nil }
            // In the scopes' own colors, whatever the file's are.
            return try? BrushRaster.copy(small).makeImage()
        }.value
        guard let image else { referenceMessage = ImageImportError.unreadable.localizedDescription; return }
        put(Reference(name: url.deletingPathExtension().lastPathComponent, image: image))
    }
    private func put(_ made: Reference) {
        reference = made
        referenceMessage = nil
        referenceScope = nil
        showsReference = true
    }
    func removeReference() {
        reference = nil
        referenceScope = nil
        referenceMessage = nil
    }
    /// Whether all of the reference is counted though the scopes are kept to skin: it shows none.
    var referenceHasNoSkin: Bool {
        guard region == .skin, let reference else { return false }
        return reference.isSearched && reference.skin == nil
    }

    /// Kept to a selection or a mask, whether the reference has none of its own and all of it is counted; and whether it alone
    /// has one still, this picture's being gone.
    var referenceIsWhole: Bool { isKeptToAPart && has(region) && reference.map { $0.kept?.region != region } == true }
    var referenceAloneIsKept: Bool { isKeptToAPart && !has(region) && reference?.kept?.region == region }
    private var isKeptToAPart: Bool { region == .selection || region == .mask }

    /// Apart from the counting, which goes on meanwhile.
    private func findSkin(in reference: Reference) {
        guard referenceSearch == nil else { return }
        let image = reference.image, find = findSkin
        referenceSearch = Task { @MainActor [weak self] in
            let found = await Task.detached(priority: .userInitiated) { (try? ScopeCoverage(find(image))).flatMap { $0.isEmpty ? nil : $0 } }.value
            guard let self else { return }
            self.referenceSearch = nil
            if self.reference?.id == reference.id {
                self.reference?.skin = found
                self.reference?.isSearched = true
            }
            self.count()
        }
    }
    @ObservationIgnored private(set) var referenceSearch: Task<Void, Never>?
    @ObservationIgnored private var referenceCounted: (id: UUID, request: ScopeRequest)?
    private func countReference() async {
        guard showsReference, let reference else { return }
        if region == .skin, !reference.isSearched { return findSkin(in: reference) }
        let coverage = region == .skin ? reference.skin : reference.kept.flatMap { $0.region == region ? $0.coverage : nil }
        let request = ScopeRequest(modes: Set(modes), zoom: zoom, coverage: coverage), image = reference.image
        if referenceScope != nil, let last = referenceCounted, last.id == reference.id, last.request == request { return }
        let made = await Task.detached(priority: .userInitiated) { CameraRawScope.make(image, step: 1, for: request) }.value
        guard self.reference?.id == reference.id else { return }
        referenceCounted = (reference.id, request)
        referenceScope = made
    }
}
