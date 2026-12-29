import AppKit
import CoreImage

/// Where an AI result goes back: the area of the document it covers, the mask that blends it in there, and what has
/// to happen to the canvas first.
nonisolated struct AIJob: @unchecked Sendable {
    let task: AIImageTask
    let documentID: UUID
    /// The document area sent and filled, in document pixels (for Expand, in the grown canvas's).
    let region: CGRect
    /// `region`-sized gray: where the result shows, white, softened at its edge so it blends into what's there.
    let mask: CGImage
    /// Expand: the canvas to grow to before the result goes in.
    let canvas: CanvasSizeOptions?
    /// The canvas the picture was sent from, and where it had come by then: it may have changed by the time a result is
    /// put in.
    let sentFrom: CGSize
    let place: CanvasPlace
    /// The layer the result goes above; nil for the top of the document.
    let anchor: UUID?
    let name: String
    /// What it was asked for with, to tell the same thing asked for again.
    var selection: DocumentSelection?
    var expansion: AIEdges?
    /// Asked for again: the result was made without the last one, and goes in its place.
    var isRetry = false
    /// The picture as it was where the result goes, `region`-sized, for matching a fill or a removal to it.
    var surroundings: CGImage?
    let id = UUID()
}

/// What the AI panel sends off, what came back, and the layer a chosen result went into. One for the app: the panel
/// shows it whichever project is in front, and a result goes back only to the document it came from.
@MainActor @Observable final class AIGeneration {
    static let shared = AIGeneration()

    private(set) var isRunning = false
    /// Until the results asked for are here.
    @ObservationIgnored private var isWaiting = false
    private(set) var status = ""
    private(set) var error: String?
    /// The results, each the size of the area they fill, and small copies for the panel.
    private(set) var candidates: [CGImage] = []
    private(set) var thumbnails: [CGImage] = []
    /// The result in the document now, if one has been put in.
    private(set) var chosen: Int?
    @ObservationIgnored private var job: AIJob?
    @ObservationIgnored private var layerID: UUID?
    /// That layer as each of these results left it, and as the last run's did where these go in its place: anything else
    /// is the person's own work on it.
    @ObservationIgnored private var placed: [ImageLayer] = []
    @ObservationIgnored private var replaced: ImageLayer?
    @ObservationIgnored private(set) var running: Task<Void, Never>?

    typealias Service = @Sendable (AIImageRequest, AIProviderConfig, @escaping @Sendable (String) -> Void) async throws -> [CGImage]
    @ObservationIgnored private let service: Service
    @ObservationIgnored private let providers: AIProviderStore

    init() {
        providers = .shared
        service = { try await AIImageService.generate($0, with: $1, progress: $2) }
    }

    /// For tests, which answer for the service themselves.
    init(providers: AIProviderStore, service: @escaping Service) {
        self.providers = providers
        self.service = service
    }

    /// The fewest pixels across the area sent with a selection, what these models work at: a smaller selection goes at the
    /// picture's own size, where a wider area would be shrunk to send it and the result stretched back soft.
    nonisolated static let leastSide: CGFloat = 1024

    /// The area to send with a selection bounded by `bounds`: a third of its size around it, for the model to continue
    /// from, and at least `leastSide` each way where the canvas has it.
    nonisolated static func area(around bounds: CGRect, on canvas: CGRect) -> CGRect {
        let margin = max(max(bounds.width, bounds.height) / 3, 32)
        var area = bounds.insetBy(dx: -margin, dy: -margin)
        area = area.insetBy(dx: min(0, (area.width - leastSide) / 2), dy: min(0, (area.height - leastSide) / 2))
        // Moved back inside before it's cut to the canvas, so a selection by an edge keeps as much around it.
        area.origin.x = max(canvas.minX, min(area.minX, canvas.maxX - area.width))
        area.origin.y = max(canvas.minY, min(area.minY, canvas.maxY - area.height))
        return area.integral.intersection(canvas)
    }

    func stop() {
        running?.cancel()
    }

    /// Why `task` can't run on `session` now, or nil when it can.
    func refusal(_ task: AIImageTask, session: EditorSession, prompt: String) -> String? {
        guard session.document != nil else { return String(localized: "Open or create a project first.") }
        guard providers.selected != nil else { return String(localized: "Add an AI service in Settings › AI first.") }
        switch task {
        case .remove:
            if session.selection == nil || session.selection?.isEmpty == true {
                return String(localized: "Select what to remove first: draw around it with the Lasso, or click it with the Magic tool’s Object mode.")
            }
        case .fill:
            if session.selection == nil || session.selection?.isEmpty == true {
                return String(localized: "Select where to generate first.")
            }
            if prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return String(localized: "Describe what to generate.") }
        case .background:
            if prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return String(localized: "Describe the new background.") }
        case .expand: break
        }
        return nil
    }

    /// Whether `task` is the last run's asked for again: its result is still the active layer and as it was put in, and the
    /// selection, or Expand's sides, are the same. Anything else is a next step, made from what shows.
    private func isRetry(_ task: AIImageTask, expansion: AIEdges, session: EditorSession) -> Bool {
        guard let job, job.task == task, let document = session.document, document.id == job.documentID,
              let layer = session.activeLayer, layer.id == layerID, layer == replaced || placed.contains(layer) else { return false }
        guard task == .expand else {
            return (session.selection.flatMap { $0.isEmpty ? nil : $0 }) == job.selection
        }
        // The canvas is as that run grew it, so the picture it grew is still to be found in it.
        guard job.expansion == expansion.grown, let canvas = job.canvas, let offset = canvas.contentOffset else { return false }
        return document.size == CGSize(width: canvas.width, height: canvas.height)
            && document.place.move(since: job.place)?.rectangular == CGAffineTransform(translationX: offset.x, y: offset.y)
    }

    /// Sends `task` to the chosen provider and collects `count` results for the panel to show. The last run's stay, and can
    /// still be put in, until these are here.
    func start(_ task: AIImageTask, prompt: String, count: Int, expansion: AIEdges, session: EditorSession) {
        guard !isRunning else { return }
        if let reason = refusal(task, session: session, prompt: prompt) { error = reason; return }
        guard let config = providers.selected, let document = session.document else { return }
        let limit = providers.sendsLargeImages ? AIImageService.largestPicture(for: config, task: task) : .standard
        let matches = providers.matchesResults
        error = nil
        isRunning = true
        isWaiting = true
        status = String(localized: "Preparing…")
        let prompt = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        running = Task {
            defer { isRunning = false; isWaiting = false; running = nil }
            do {
                var prepared = try prepare(task, prompt: prompt, expansion: expansion, session: session, document: document)
                prepared.limit = limit
                let request = try await Task.detached(priority: .userInitiated) { [prepared] in
                    try AIGeneration.request(task, prompt: prompt, count: count, prepared: prepared)
                }.value
                let images = try await service(request.request, config) { [weak self] line in
                    Task { @MainActor [weak self] in self?.status = line }
                }
                try Task.checkCancellation()
                guard !images.isEmpty else { throw AIImageError(errorDescription: String(localized: "The service sent back no image.")) }
                let job = request.job, surroundings = matches ? job.surroundings : nil
                let results = try await Task.detached(priority: .userInitiated) {
                    Images(all: try images.map {
                        let result = try AIGeneration.resized($0, to: job.region.size)
                        guard let surroundings else { return result }
                        return try AIResultMatch.matched(result, to: surroundings, mask: job.mask)
                    })
                }.value.all
                try Task.checkCancellation()
                offer(results, for: request.job, session: session)
                // The first goes straight in, as Photoshop's Generative Fill does; the others are a click away.
                await choose(0, session: session)
            } catch is CancellationError {
                status = String(localized: "Stopped.")
            } catch let failure as URLError where failure.code == .cancelled {
                status = String(localized: "Stopped.")
            } catch {
                status = ""
                self.error = error.localizedDescription
            }
        }
    }

    /// Shows `results` in the panel, for `job`'s place in its document: a retry's go in place of the last ones', in `session`.
    func offer(_ results: [CGImage], for job: AIJob, session: EditorSession? = nil) {
        let last = job.isRetry && session?.document?.id == job.documentID ? session?.document?.layers.first { $0.id == layerID } : nil
        replaced = last.flatMap { $0 == replaced || placed.contains($0) ? $0 : nil }
        placed = []
        layerID = last?.id
        isWaiting = false
        candidates = results
        // One for each result, in its place, so the panel's slots and the results never part.
        thumbnails = results.map { (try? PixelAdjust.thumbnail(of: $0)) ?? $0 }
        chosen = nil
        self.job = job
        status = String(localized: "Pick a result to put it in.")
    }

    /// Where `job`'s result lies on the canvas as it is now, and, for Expand, what the canvas has to grow to first. The
    /// picture may have been cropped, resized, turned or mirrored since it was sent: the result goes where what it was
    /// made for has gone. Throws when that is nowhere it could go.
    nonisolated static func placement(of job: AIJob, in document: CanvasDocument) throws -> (transform: LayerTransform, canvas: CanvasSizeOptions?) {
        // Opened again since, it can only be told by its size.
        let sizes = [job.sentFrom] + (job.canvas.map { [CGSize(width: $0.width, height: $0.height)] } ?? [])
        guard let move = document.place.move(since: job.place) ?? (sizes.contains(document.size) ? CanvasMove.none : nil) else {
            throw AIImageError(errorDescription: String(localized: "The canvas has changed since this result was asked for, so it no longer fits."))
        }
        guard let map = move.rectangular else {
            throw AIImageError(errorDescription: String(localized: "The canvas was straightened after this result was asked for, so it no longer fits. Undo that to put it in."))
        }
        // In the canvas it was sent from.
        let offset = job.canvas?.contentOffset ?? .zero
        let area = LayerTransform(origin: CGPoint(x: job.region.minX - offset.x, y: job.region.minY - offset.y), size: job.region.size)
        var transform = area
        if !map.isIdentity {
            // Mirrored left to right, not turned half round and mirrored top to bottom.
            transform.flipX = map.a < 0 && map.d > 0
            transform = transform.placing(area.unitToDocument.concatenating(map))
        }
        let now = CGRect(origin: .zero, size: document.size)
        if let grown = job.canvas {
            let picture = CGRect(origin: .zero, size: job.sentFrom).applying(map)
            let whole = CGRect(x: -offset.x, y: -offset.y, width: CGFloat(grown.width), height: CGFloat(grown.height)).applying(map)
            // Resized, its sides are only near whole pixels.
            if now.insetBy(dx: -1, dy: -1).contains(whole) { return (transform, nil) }
            guard abs(picture.minX) < 1, abs(picture.minY) < 1, abs(picture.maxX - now.maxX) < 1, abs(picture.maxY - now.maxY) < 1 else {
                throw AIImageError(errorDescription: String(localized: "The canvas was cropped or extended after this result was asked for, so it no longer fits. Undo that to put it in."))
            }
            let left = max(0, -whole.minX).rounded(), top = max(0, -whole.minY).rounded()
            return (transform, CanvasSizeOptions(width: Int(left + now.width + max(0, whole.maxX - now.maxX).rounded()),
                                                 height: Int(top + now.height + max(0, whole.maxY - now.maxY).rounded()),
                                                 contentOffset: CGPoint(x: left, y: top)))
        }
        let seen = job.region.applying(map).intersection(now)
        guard seen.width >= 1, seen.height >= 1 else {
            throw AIImageError(errorDescription: String(localized: "The part of the picture this result fills has been cropped away. Undo that to put it in."))
        }
        return (transform, nil)
    }

    /// Puts result `index` into the document: as a new layer the first time, its mask showing it only where it belongs,
    /// and in place of the result there after that. A retry's goes in place of the last run's from the start, unless that has
    /// been worked on since: then it goes over it.
    func choose(_ index: Int, session: EditorSession) async {
        guard let job, candidates.indices.contains(index), session.document?.id == job.documentID, session.canEditLayers else {
            NSSound.beep()
            return
        }
        let image = candidates[index]
        guard let thumbnail = try? PixelAdjust.thumbnail(of: image) else { return }
        let asset = ImportedImage(image: image, thumbnail: thumbnail, name: job.name)
        let last = session.document?.layers.first { $0.id == layerID }
        // Put in anew while others are on their way, one of the last run's would lie over them.
        if isWaiting, last == nil { NSSound.beep(); return }
        error = nil
        // The last run's result, still there or put back by Undo. Its place and mask were that run's own.
        let isReplacing = last != nil && last == replaced
        if chosen != nil, !isReplacing, let document = session.document, let position = document.layers.firstIndex(where: { $0.id == layerID }) {
            let move = document.place.move(since: job.place) ?? .none
            guard let map = move.rectangular else {
                do { _ = try Self.placement(of: job, in: document) } catch { self.error = error.localizedDescription }
                return
            }
            // One worked on since stays known as that, whichever result is in it.
            let isAsPlaced = last.map(self.placed.contains) == true
            session.beginEdit(String(localized: "AI Result"))
            session.document?.layers[position].asset = asset
            // Image Size drew the layer's pixels anew, upright: this one, fresh from the service, isn't turned as they are.
            if let old = document.layers[position].asset?.image, old.width != image.width || old.height != image.height,
               map.a <= 0 || map.d <= 0, let mask = try? LayerMask.asset(from: job.mask), let placed = try? Self.placement(of: job, in: document) {
                session.document?.layers[position].transform = placed.transform
                session.document?.layers[position].mask = LayerMask(asset: mask)
            }
            session.endEdit()
            session.brushRevision += 1
            if isAsPlaced { keepPlaced(session) }
            chosen = index
            return
        }
        guard let mask = try? LayerMask.asset(from: job.mask) else { return }
        guard let document = session.document else { return }
        var placed: (transform: LayerTransform, canvas: CanvasSizeOptions?)
        do { placed = try Self.placement(of: job, in: document) } catch { self.error = error.localizedDescription; return }
        // Grown only now, so a run that's stopped or fails leaves the canvas as it was; and only once, though the
        // result's layer has since been deleted and another is chosen.
        var grown: ProjectSnapshot?
        if let canvas = placed.canvas {
            guard let snapshot = session.projectSnapshot() else { return }
            // Nothing can be edited while the canvas grows: the grown copy of this snapshot replaces the document.
            session.isProjectBusy = true
            do { grown = try await CanvasResizer.shared.resize(snapshot, to: canvas) }
            catch is CancellationError { session.isProjectBusy = false; status = String(localized: "Stopped."); return }
            catch { session.isProjectBusy = false; self.error = error.localizedDescription; return }
            session.isProjectBusy = false
            guard self.job?.id == job.id, session.document?.id == job.documentID, session.canEditLayers else { return }
            placed.transform.origin.x += canvas.contentOffset?.x ?? 0
            placed.transform.origin.y += canvas.contentOffset?.y ?? 0
        }
        session.finishOpacityEdit()
        let title = String(localized: "AI \(job.task.title)")
        session.beginEdit(title)
        defer {
            session.endEdit()
            keepPlaced(session)
        }
        if let grown { session.applyDocumentSize(grown, actionName: title, keepingZoom: true) }
        guard var layers = session.document?.layers else { return }
        if isReplacing, let position = layers.firstIndex(where: { $0.id == layerID }) {
            layers[position].asset = asset
            layers[position].name = job.name
            layers[position].transform = placed.transform
            layers[position].mask = LayerMask(asset: mask)
            session.document?.layers = layers
            session.brushRevision += 1
            chosen = index
            return
        }
        var layer = ImageLayer(id: UUID(), asset: asset, name: job.name, isVisible: true,
                               transform: placed.transform,
                               mask: LayerMask(asset: mask))
        let anchor = (last?.id ?? job.anchor).flatMap { id in layers.first { $0.id == id } }
        layer.parentID = anchor?.parentID
        let inside = anchor.map { session.descendantIDs(of: $0.id) } ?? []
        let position = anchor.map { anchor in (layers.lastIndex { $0.id == anchor.id || inside.contains($0.id) } ?? 0) + 1 }
            ?? layers.count
        layers.insert(layer, at: position)
        session.document?.layers = layers
        session.activeLayerID = layer.id
        layerID = layer.id
        chosen = index
    }

    /// Notes the result's layer as it is now, just put in.
    private func keepPlaced(_ session: EditorSession) {
        guard let layer = session.document?.layers.first(where: { $0.id == layerID }), !placed.contains(layer) else { return }
        placed.append(layer)
    }

    /// The work done on the main thread: the layers as they show below where the result will go, the area to send and
    /// the mask of what to change, in document pixels.
    nonisolated struct Prepared: @unchecked Sendable {
        let task: AIImageTask
        let documentID: UUID
        /// The layers of the picture to send, still to be composited.
        let layers: ProjectSnapshot
        /// What to change, the picture's size; nil when Vision is to find the background.
        let mask: CGImage?
        /// The area of the picture to send.
        let region: CGRect
        /// The length the mask's growth and softening are measured against.
        let span: CGFloat
        let canvas: CanvasSizeOptions?
        let sentFrom: CGSize
        let place: CanvasPlace
        let expansion: AIEdges?
        let anchor: UUID?
        let name: String
        var selection: DocumentSelection?
        var isRetry = false
        /// Expand asked for again: where the picture lies in the canvas the last run grew, which `layers` are on.
        var picture: CGRect?
        /// The largest picture to send.
        var limit = AIImageLimit.standard
    }

    func prepare(_ task: AIImageTask, prompt: String, expansion: AIEdges, session: EditorSession,
                         document: CanvasDocument) throws -> Prepared {
        // The result goes over the active layer, so it's made from what's under it there: the layers over it would
        // otherwise show twice, once in the result and again on top of it.
        let active = session.activeLayer
        var anchor: UUID? = active?.id
        var below = document
        if let active {
            let own = active.isGroup ? session.descendantIDs(of: active.id) : [active.id]
            if let through = document.layers(through: own) { below.layers = through } else { anchor = nil }
        }
        // Expand works on the whole picture and goes on top: the new border is empty in every layer.
        if task == .expand { below = document; anchor = nil }
        // Asked for again, it's made from what the last result was: that one is left out, to be replaced.
        let retry = isRetry(task, expansion: expansion, session: session)
        if retry, let position = below.layers.firstIndex(where: { $0.id == layerID }) {
            below.layers[position].isVisible = false
            anchor = job?.anchor
        }
        let canvas = CGRect(origin: .zero, size: document.size)
        let name = "✨ AI · " + task.title + (prompt.isEmpty ? "" : " · " + String(prompt.prefix(32)))

        if task == .expand {
            let edges = expansion.grown
            guard edges.top + edges.left + edges.bottom + edges.right > 0 else {
                throw AIImageError(errorDescription: String(localized: "Give at least one side some room to grow."))
            }
            // The canvas as it was before the last run grew it, when this is that run again.
            let last = retry ? job : nil
            let size = last?.sentFrom ?? document.size
            let width = Int(size.width) + edges.left + edges.right, height = Int(size.height) + edges.top + edges.bottom
            // Checked before anything is sent (and paid for), not only once the results are in.
            guard width <= DocumentLimits.maxSide, height <= DocumentLimits.maxSide,
                  width * height <= DocumentLimits.maxSurfacePixels else { throw ProjectError.tooLarge }
            guard let layers = session.shownSnapshot(of: below.layers) else { throw ExportError.render }
            let options = CanvasSizeOptions(width: width, height: height,
                                            contentOffset: CGPoint(x: edges.left, y: edges.top))
            return Prepared(task: task, documentID: document.id, layers: layers, mask: nil,
                            region: CGRect(x: 0, y: 0, width: width, height: height), span: CGFloat(max(width, height)), canvas: options, sentFrom: size, place: last?.place ?? document.place, expansion: edges,
                            anchor: nil, name: name, isRetry: retry,
                            picture: retry ? CGRect(origin: CGPoint(x: edges.left, y: edges.top), size: size) : nil)
        }
        guard let layers = session.shownSnapshot(of: below.layers) else { throw ExportError.render }
        var mask: CGImage?
        var region = canvas
        var span = max(canvas.width, canvas.height)
        if let selection = session.selection, !selection.isEmpty {
            let clip = try selection.clip(canvas: document.size)
            guard clip.coverage != nil, !clip.rect.isEmpty else {
                throw AIImageError(errorDescription: String(localized: "The selection is empty."))
            }
            let context = try BrushRaster.context(width: document.width, height: document.height, mask: true)
            clip.apply(to: context)
            context.setFillColor(gray: 1, alpha: 1)
            context.fill(clip.rect)
            mask = context.makeImage()
            if task != .background {
                region = Self.area(around: clip.rect, on: canvas)
                // How far the selection is grown and softened goes by the selection and the picture, not by how much is
                // sent: a third of the selection, or a fifth of the picture if that's more, on each side.
                let reach = max(max(clip.rect.width, clip.rect.height) / 3, max(document.size.width, document.size.height) / 5, 32)
                let wide = clip.rect.insetBy(dx: -reach, dy: -reach).integral.intersection(canvas)
                span = max(wide.width, wide.height)
            }
        } else if task != .background {
            throw AIImageError(errorDescription: String(localized: "Make a selection first."))
        }
        return Prepared(task: task, documentID: document.id, layers: layers, mask: mask, region: region, span: span, canvas: nil,
                        sentFrom: document.size, place: document.place, expansion: nil, anchor: anchor, name: name,
                        selection: session.selection.flatMap { $0.isEmpty ? nil : $0 }, isRetry: retry)
    }

    /// The request, sized for the provider, and the job its results go back with. Off the main thread: compositing the
    /// layers, Vision, scaling and blurs.
    nonisolated static func request(_ task: AIImageTask, prompt: String, count: Int,
                                            prepared: Prepared) throws -> (request: AIImageRequest, job: AIJob) {
        var composite = try SnapshotCompositor.composite(prepared.layers)
        if let picture = prepared.picture { composite = try cropped(composite, to: picture) }
        var region = prepared.region
        var scale: CGFloat {
            // A shade under the most pixels, so rounding the sides can't pass it.
            min(1, prepared.limit.side / max(region.width, region.height), (prepared.limit.pixels / (region.width * region.height)).squareRoot() * 0.999)
        }
        var size: CGSize { CGSize(width: max(8, (region.width * scale).rounded()), height: max(8, (region.height * scale).rounded())) }
        var expansion: AIEdges?
        var surroundings: CGImage?
        let image: CGImage, modelMask: CGImage, blendMask: CGImage
        if let edges = prepared.expansion {
            // The picture in the middle of the grown canvas, its edge pixels drawn out into the border as a start the
            // model continues from; the mask is the border and a few pixels into the picture, where they blend.
            let canvas = region
            let inner = CGRect(x: CGFloat(edges.left), y: CGFloat(edges.top), width: CGFloat(composite.width),
                               height: CGFloat(composite.height))
            let source = CIImage(cgImage: composite)
            // Core Image's y runs up: the picture's top sits `edges.top` below the grown canvas's top.
            let placed = source.clampedToExtent()
                .transformed(by: CGAffineTransform(translationX: CGFloat(edges.left), y: CGFloat(edges.bottom)))
                .cropped(to: CGRect(origin: .zero, size: canvas.size))
            let full = try PixelAdjust.render(placed, width: Int(canvas.width), height: Int(canvas.height), isMask: false)
            let overlap = max(4, min(inner.width, inner.height) * 0.01)
            let border = try BrushRaster.context(width: Int(canvas.width), height: Int(canvas.height), mask: true)
            border.setFillColor(gray: 1, alpha: 1)
            border.fill(CGRect(origin: .zero, size: canvas.size))
            border.setFillColor(gray: 0, alpha: 1)
            border.fill(inner.insetBy(dx: overlap * 2, dy: overlap * 2))
            guard let whole = border.makeImage() else { throw ExportError.render }
            // Only the new border and as much of the picture beside it as it's wide: a model makes one or two
            // megapixels, which a whole large canvas would spread thinly over its border. Growing one side, or two
            // facing ones, sends a band that much sharper.
            let reach = CGFloat(max(edges.top, edges.left, edges.bottom, edges.right))
            var band = CGRect.null
            if edges.left > 0 { band = band.union(CGRect(x: 0, y: 0, width: CGFloat(edges.left) + reach, height: canvas.height)) }
            if edges.right > 0 {
                band = band.union(CGRect(x: canvas.width - CGFloat(edges.right) - reach, y: 0,
                                         width: CGFloat(edges.right) + reach, height: canvas.height))
            }
            if edges.top > 0 { band = band.union(CGRect(x: 0, y: 0, width: canvas.width, height: CGFloat(edges.top) + reach)) }
            if edges.bottom > 0 {
                band = band.union(CGRect(x: 0, y: canvas.height - CGFloat(edges.bottom) - reach,
                                         width: canvas.width, height: CGFloat(edges.bottom) + reach))
            }
            region = band.intersection(canvas).integral
            image = try scaled(try cropped(full, to: region), to: size, mask: false)
            let hard = try cropped(whole, to: region)
            modelMask = try scaled(hard, to: size, mask: true)
            // The result fades in across the overlap, so no seam shows where the picture ends.
            blendMask = try softened(hard, by: overlap)
            // The border's widths within the band sent, at the size sent.
            func within(_ width: Int, _ reaches: Bool) -> Int { reaches ? Int((CGFloat(width) * scale).rounded()) : 0 }
            expansion = AIEdges(top: within(edges.top, region.minY <= 0), left: within(edges.left, region.minX <= 0),
                                bottom: within(edges.bottom, region.maxY >= canvas.height),
                                right: within(edges.right, region.maxX >= canvas.width))
        } else {
            let crop = try cropped(composite, to: region)
            image = try scaled(crop, to: size, mask: false)
            // A new background is a picture of its own, and Expand's border has nothing under it to match.
            if task == .fill || task == .remove { surroundings = crop }
            var hard: CGImage
            if let mask = prepared.mask {
                hard = try cropped(mask, to: region)
            } else {
                // The background: everything but what Vision takes for the subject.
                let subject = try SubjectRemoval.subjectMask(crop)
                hard = try PixelAdjust.render(CIImage(cgImage: subject).applyingFilter("CIColorInvert"),
                                              width: subject.width, height: subject.height, isMask: true)
            }
            let side = prepared.span
            switch prepared.task {
            case .remove:
                // A little past the selection, so the model also takes the object's soft edge and the shadow at its rim.
                hard = try grown(hard, by: max(3, side * 0.008))
                modelMask = try scaled(hard, to: size, mask: true)
                blendMask = try softened(hard, by: max(2, side * 0.004))
            case .fill:
                modelMask = try scaled(hard, to: size, mask: true)
                blendMask = try softened(try grown(hard, by: max(2, side * 0.003)), by: max(2, side * 0.004))
            default:
                modelMask = try scaled(hard, to: size, mask: true)
                // The subject's outline as Vision drew it, softened only a little: hair keeps its own edge.
                blendMask = try softened(hard, by: max(1, side * 0.0015))
            }
        }
        let request = AIImageRequest(task: task, image: image, mask: modelMask, prompt: prompt, count: min(4, max(1, count)),
                                     expansion: expansion)
        let job = AIJob(task: task, documentID: prepared.documentID, region: region, mask: blendMask,
                        canvas: prepared.canvas, sentFrom: prepared.sentFrom, place: prepared.place, anchor: prepared.anchor, name: prepared.name,
                        selection: prepared.selection, expansion: prepared.expansion, isRetry: prepared.isRetry, surroundings: surroundings)
        return (request, job)
    }

    private nonisolated static func cropped(_ image: CGImage, to region: CGRect) throws -> CGImage {
        guard let crop = image.cropping(to: region.integral) else { throw ExportError.render }
        return crop
    }

    private nonisolated static func scaled(_ image: CGImage, to size: CGSize, mask: Bool) throws -> CGImage {
        guard image.width != Int(size.width) || image.height != Int(size.height) else { return image }
        let context = try BrushRaster.context(width: Int(size.width), height: Int(size.height), mask: mask)
        context.interpolationQuality = .high
        BrushRaster.draw(image, in: CGRect(origin: .zero, size: size), mask: mask, context: context)
        guard let result = context.makeImage() else { throw ExportError.render }
        return result
    }

    /// A result brought back to the size of the area it fills.
    nonisolated static func resized(_ image: CGImage, to size: CGSize) throws -> CGImage {
        try scaled(image, to: size, mask: false)
    }

    /// The mask grown by `amount` pixels.
    private nonisolated static func grown(_ mask: CGImage, by amount: CGFloat) throws -> CGImage {
        let source = CIImage(cgImage: mask)
        let result = source.applyingFilter("CIMorphologyMaximum", parameters: [kCIInputRadiusKey: amount]).cropped(to: source.extent)
        return try PixelAdjust.render(result, width: mask.width, height: mask.height, isMask: true)
    }

    /// The mask's edge softened over about `amount` pixels.
    private nonisolated static func softened(_ mask: CGImage, by amount: CGFloat) throws -> CGImage {
        let source = CIImage(cgImage: mask)
        let result = source.clampedToExtent().applyingGaussianBlur(sigma: amount / 2).cropped(to: source.extent)
        return try PixelAdjust.render(result, width: mask.width, height: mask.height, isMask: true)
    }
}

private nonisolated extension AIEdges {
    /// What the canvas grows by: a side never shrinks it.
    var grown: AIEdges { AIEdges(top: max(0, top), left: max(0, left), bottom: max(0, bottom), right: max(0, right)) }
}

/// Results carried back from `Task.detached`.
private nonisolated struct Images: @unchecked Sendable {
    let all: [CGImage]
}
