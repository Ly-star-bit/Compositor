import CoreGraphics
import Foundation

/// Which scope Camera Raw's panel shows and what of the photo it counts. A preview brings its count with it; a change to the
/// scope alone counts the picture that is there again.
extension EditorSession {
    func setCameraRawScope(_ mode: CameraRawScopeMode) {
        guard let edit = filterEdit, edit.cameraRawScopeMode != mode else { return }
        edit.cameraRawScopeMode = mode
        recountCameraRawScope()
    }
    func setCameraRawScopeZoom(_ zoom: Int) {
        guard let edit = filterEdit, edit.cameraRawScopeZoom != zoom else { return }
        edit.cameraRawScopeZoom = zoom
        recountCameraRawScope()
    }
    /// Chosen again, skin is looked for again.
    func setCameraRawScopeRegion(_ region: ScopeRegion) {
        guard let edit = filterEdit, edit.cameraRawScopeRegion != region || edit.scopeSkinMessage != nil else { return }
        edit.cameraRawScopeRegion = region
        edit.scopeSkinMessage = nil
        recountCameraRawScope()
    }

    /// Whether the photo has such a region to keep the scope to. Skin is looked for once it's asked for.
    func hasCameraRawScopeRegion(_ region: ScopeRegion) -> Bool {
        guard let edit = filterEdit else { return false }
        return region == .whole || region == .skin || cameraRawScopeSource(edit, region) != nil
    }
    /// The mask it is kept to when that is asked for: when it changes the scope counts again.
    var cameraRawScopeMask: ScopeCoverageSource? {
        filterEdit.flatMap { $0.cameraRawScopeRegion == .mask ? cameraRawScopeSource($0, .mask) : nil }
    }

    /// What `region` is made from now; nil for the whole picture, and where there is none.
    private func cameraRawScopeSource(_ edit: FilterEdit, _ region: ScopeRegion) -> ScopeCoverageSource? {
        switch region {
        case .whole: return nil
        case .skin: return ScopeCoverageSource(region: .skin)
        case .selection:
            guard let selection, !selection.isEmpty else { return nil }
            return ScopeCoverageSource(region: .selection, selection: selection)
        case .mask:
            guard let layer = document?.layers.first(where: { $0.id == adjustmentEditingID ?? edit.layerID }), let mask = scopeMask(of: layer) else { return nil }
            return ScopeCoverageSource(region: .mask, mask: mask.image, place: mask.transform)
        }
    }

    /// `layer`'s mask as it lies in the document: nothing past the layer counts. Nil without one, or while it's off.
    func scopeMask(of layer: ImageLayer) -> FolderMaskClip? {
        if layer.adjustment != nil {
            return displayedAdjustmentMask(for: layer, distorted: false).flatMap { mask in mask.placement.map { FolderMaskClip(image: mask.asset.image, transform: $0) } }
        }
        let transform = displayedTransform(for: layer)
        if layer.isGroup { return layer.mask?.enabledImage.map { FolderMaskClip(image: $0, transform: transform) } }
        guard let image = layer.asset?.image else { return nil }
        return layer.mask?.clipImage(placement: displayedMaskPlacement(for: layer), over: transform, width: image.width, height: image.height,
                                     limit: CGFloat(ScopeCoverage.side)).map { FolderMaskClip(image: $0, transform: transform) }
    }

    /// A count that came with a preview. One of what is no longer asked for is made again.
    func showCameraRawScope(_ scope: CameraRawScope, counted request: ScopeRequest, in edit: FilterEdit) {
        if request == edit.scopeRequest { edit.cameraRawScope = scope } else { edit.recountsScope = true }
    }

    /// Counts the picture shown again, off the main thread, for a scope, a region or a zoom just chosen. One at a time: what is
    /// asked for meanwhile is counted next.
    func recountCameraRawScope() {
        guard let edit = filterEdit, edit.kind == .cameraRaw else { return }
        edit.recountsScope = true
        guard edit.scopeTask == nil else { return }
        edit.scopeTask = Task { @MainActor [weak self, weak edit] in
            while let self, let edit, self.filterEdit === edit, edit.recountsScope {
                edit.recountsScope = false
                await self.makeScopeCoverage(edit)
                guard self.filterEdit === edit else { break }
                let request = edit.scopeRequest, (job, image, step) = self.countedPicture(edit)
                let made = await Task.detached(priority: .userInitiated) { CameraRawScope.make(image, step: step, for: request.placed(by: job)) }.value
                // A preview that has come meanwhile brought its own count.
                if let made, request == edit.scopeRequest, self.countedPicture(edit).image === image { edit.cameraRawScope = made }
            }
            edit?.scopeTask = nil
        }
    }

    /// The picture on the canvas without anything painted over it, the job that made it, and how finely it's counted: as the
    /// preview's own count is.
    private func countedPicture(_ edit: FilterEdit) -> (job: FilterJob, image: CGImage, step: Int?) {
        var job = edit.previewJob
        if let part = edit.livePart {
            job.settings = part.settings
            return (job, part.around, 2)
        }
        guard let shown = edit.unpaintedPreview ?? edit.preparedPreview else {
            job.settings.cameraRaw = CameraRawSettings()
            return (job, job.image, nil)
        }
        job.settings = edit.preparedSettings ?? job.settings
        return (job, shown, nil)
    }

    /// Has what the scope is kept to ready for the next count. Skin takes a moment to find: until then it goes on counting what
    /// it did.
    private func makeScopeCoverage(_ edit: FilterEdit) async {
        guard let source = cameraRawScopeSource(edit, edit.cameraRawScopeRegion) else { edit.scopeCoverage = nil; return }
        guard edit.scopeCoverage?.of != source else { return }
        if source.region == .skin { findScopeSkin(edit); return }
        let width = edit.previewSource.width, height = edit.previewSource.height, mapping = edit.previewMapping
        let made: ScopeCoverage?
        if let selection = source.selection {
            let kept = edit.selection, size = document?.size ?? .zero
            made = await Task.detached(priority: .userInitiated) { () -> ScopeCoverage? in
                guard let clip = try? kept ?? selection.clip(canvas: size) else { return nil }
                return try? ScopeCoverage(width: width, height: height, mapping: mapping) { clip.apply(to: $0); $0.fill(clip.rect) }
            }.value
        } else if let mask = source.mask, let place = source.place {
            made = await Task.detached(priority: .userInitiated) {
                try? ScopeCoverage(width: width, height: height, mapping: mapping) { FolderMaskClip(image: mask, transform: place).fill($0) }
            }.value
        } else { made = nil }
        edit.scopeCoverage = made.map { (source, $0) }
    }

    private func findScopeSkin(_ edit: FilterEdit) {
        guard !edit.findsScopeSkin else { return }
        guard edit.scopeSkinMessage == nil else { edit.scopeCoverage = nil; return }
        edit.findsScopeSkin = true
        // The mask section may have found it in the same picture already.
        let picture = edit.cameraRawMask.flatMap { $0.picture.image === edit.original.image ? $0.picture : nil } ?? edit.photo
        Task { @MainActor [weak self, weak edit] in
            let found = await Task.detached(priority: .userInitiated) { Result { try ScopeCoverage(picture.cutout(.skin), follows: true) } }.value
            guard let self, let edit, self.filterEdit === edit else { return }
            edit.findsScopeSkin = false
            guard edit.cameraRawScopeRegion == .skin else { return }
            switch found {
            case .success(let skin) where !skin.isEmpty: edit.scopeCoverage = (ScopeCoverageSource(region: .skin), skin)
            case .success: edit.scopeSkinMessage = String(localized: "No skin was found in the picture.")
            case .failure(let error): edit.scopeSkinMessage = error.localizedDescription
            }
            self.recountCameraRawScope()
        }
    }
}

nonisolated extension FolderMaskClip {
    /// What the mask lets through, painted.
    func fill(_ context: CGContext) {
        apply(center: transform.center, in: context)
        context.fill(CGRect(origin: transform.origin, size: transform.size).insetBy(dx: -transform.size.height, dy: -transform.size.width))
    }
}
