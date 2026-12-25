import CoreGraphics
import Foundation
import Observation

/// What was last applied from the Filter menu in any tab, while the app is open: the settings its filters open with, what
/// Last Filter runs again, the Camera Raw grades Last Applied and Previous Settings take from, and the pixels each grade
/// was made on, for undoing one and going on from it. The window's tabs share one; a session on its own has its own.
@MainActor @Observable
final class FilterMemory {
    /// What Filter › Last Filter runs again.
    var lastFilter: FilterKind?
    /// The settings it was applied with, all of them.
    private(set) var lastSettings: FilterSettings?
    /// The settings the filters open with; nil until one has been applied.
    @ObservationIgnored private var settings: FilterSettings?
    /// The grade last applied to each document, the newest first.
    private var grades: [(document: UUID, grade: CameraRawSettings)] = []
    /// The pixels Camera Raw was applied to and what it applied, the newest first. Weak: the document's history is what
    /// keeps the pixels, and once it lets go of them no undo brings them back.
    @ObservationIgnored private var graded: [Graded] = []
    private struct Graded {
        let layer: UUID
        weak var pixels: CGImage?
        let grade: CameraRawSettings
    }

    /// A filter was applied with these settings.
    func remember(_ kind: FilterKind, _ applied: FilterSettings, in document: UUID) {
        var applied = applied
        applied.cameraRaw = applied.cameraRaw.withoutRangeView
        if kind.repeatsAsLastFilter {
            lastFilter = kind
            lastSettings = applied
        }
        if kind == .cameraRaw {
            grades = [(document, applied.cameraRaw)] + grades.filter { $0.document != document }
        } else {
            settings = applied
        }
    }

    /// Camera Raw's settings were kept in a layer of `document`: a grade to put on another, but nothing to run again.
    func remember(_ grade: CameraRawSettings, inLayerOf document: UUID) {
        grades = [(document, grade.withoutRangeView)] + grades.filter { $0.document != document }
    }

    /// What a filter opens with in a tab whose own settings are `own`: those last used in any tab, but for what belongs to
    /// one picture and what isn't the Filter menu's.
    func opening(_ own: FilterSettings) -> FilterSettings { settings.map { $0.inPlace(of: own) } ?? own }

    /// What Last Filter applies there, to `photo`: the same settings as last time, but for what belongs to one picture.
    func repeating(_ kind: FilterKind, _ own: FilterSettings, in document: UUID, photo: LensPhoto? = nil) -> FilterSettings {
        guard let lastSettings, kind == lastFilter else { return own }
        var result = lastSettings.inPlace(of: own)
        result.faceLiquify = lastSettings.faceLiquify
        result.bodyLiquify = lastSettings.bodyLiquify
        // The same document's grade goes on whole, as it was; another photo's without its crop, geometry and lens.
        if kind == .cameraRaw {
            result.cameraRaw = grades.first?.document == document ? lastSettings.cameraRaw 
                : lastSettings.cameraRaw.onAnotherPhoto(keeping: CameraRawGeometrySettings()).withLens(of: photo)
        }
        return result
    }

    /// Camera Raw applied `grade` to `layer` while it held `pixels`; nil, it was closed there with nothing to apply.
    func remember(_ grade: CameraRawSettings?, on layer: UUID, holding pixels: CGImage) {
        let others = graded.filter { $0.pixels != nil && !($0.layer == layer && $0.pixels === pixels) }
        graded = (grade.map { [Graded(layer: layer, pixels: pixels, grade: $0.withoutRangeView)] } ?? []) + others
    }

    /// The grade that was applied to these very pixels of `layer`: it holds them again, so that grade was undone.
    func undoneGrade(on layer: UUID, holding pixels: CGImage) -> CameraRawSettings? {
        graded.first { $0.layer == layer && $0.pixels === pixels }?.grade
    }

    /// The grade last applied in `document`.
    func appliedGrade(in document: UUID) -> CameraRawSettings? { grades.first { $0.document == document }?.grade }

    /// The grade last applied to a photo other than the one in `document`.
    func previousGrade(for document: UUID) -> CameraRawSettings? { grades.first { $0.document != document }?.grade }
}

private nonisolated extension FilterSettings {
    /// These settings for the picture `own` were used on: where things stand in it, what is left out of a fill, how its
    /// subject's outline is moved, and the Image menu's and Camera Raw's, stay `own`'s. New filters' settings are carried
    /// over without a line here; what belongs to one picture needs one.
    func inPlace(of own: Self) -> Self {
        var result = self
        result.fillExclusions = own.fillExclusions
        result.progressiveStart = own.progressiveStart
        result.progressiveEnd = own.progressiveEnd
        result.rgbSplitCenter = own.rgbSplitCenter
        result.rgbSplitReach = own.rgbSplitReach
        result.volumetric.center = own.volumetric.center
        for index in result.relight.lamps.indices {
            result.relight.lamps[index].position = own.relight.lamps.indices.contains(index) ? own.relight.lamps[index].position : nil
        }
        result.relight.edge = own.relight.edge
        result.faceLiquify = own.faceLiquify
        result.bodyLiquify = own.bodyLiquify
        result.curves = own.curves
        result.exposure = own.exposure
        result.gradientMap = own.gradientMap
        result.grain = own.grain
        result.blackWhite = own.blackWhite
        result.colorBalance = own.colorBalance
        result.colorLook = own.colorLook
        result.cameraRaw = own.cameraRaw
        return result
    }
}

nonisolated extension CameraRawSettings {
    /// This grade for another photo: its crop and geometry were for the picture it was made on, so `geometry` stands. A
    /// white balance worked out from that picture goes on as the numbers it came to, and Skin Tone, of someone in it, not.
    func onAnotherPhoto(keeping geometry: CameraRawGeometrySettings) -> Self {
        var result = self
        result.geometry = geometry
        result.whiteBalance = .custom
        result.skinTone = nil
        return result
    }
}

extension EditorSession {
    /// The grade Previous Settings puts on the photo in the open Camera Raw panel, when there is one.
    var previousCameraRaw: CameraRawSettings? { document.flatMap { filterMemory.previousGrade(for: $0.id) } }

    /// Camera Raw's Previous Settings: what was last applied to another photo, in place of the panel's settings, as one
    /// step its undo takes back. Every section shows again, or part of the grade would be there unseen.
    func applyPreviousCameraRaw() {
        guard let edit = filterEdit, let previous = previousCameraRaw else { return }
        replaceCameraRaw(with: previous.onAnotherPhoto(keeping: edit.settings.cameraRaw.geometry).withLens(of: lensPhoto))
    }

    /// The grade Last Applied puts back: the last one applied in this document, which its pixels may carry already.
    var lastCameraRaw: CameraRawSettings? { document.flatMap { filterMemory.appliedGrade(in: $0.id) } }

    /// Camera Raw's Last Applied: what was last applied here, whole, in place of the panel's settings, as one step its
    /// undo takes back. A layer has no Geometry to put on.
    func applyLastCameraRaw() {
        guard let edit = filterEdit, var last = lastCameraRaw else { return }
        if editsCameraRawLayer { last.geometry = edit.settings.cameraRaw.geometry }
        replaceCameraRaw(with: last)
    }

    /// Puts `grade` in the open Camera Raw panel, with every section it could have changed shown.
    private func replaceCameraRaw(with grade: CameraRawSettings) {
        guard let edit = filterEdit, edit.kind == .cameraRaw, !edit.committing else { return }
        var settings = edit.settings
        for group in CameraRawGroup.allCases where group != .geometry || grade.geometry != settings.cameraRaw.geometry {
            edit.setShows(group, true)
        }
        // Skin Tone goes with the layer's mask, which stays.
        let tone = settings.cameraRaw.skinTone
        settings.cameraRaw = grade
        settings.cameraRaw.skinTone = tone
        edit.cameraRawPointIndex = 0
        updateFilter(settings, preview: edit.preview)
    }
}
