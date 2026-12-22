import Foundation
import Observation

/// What was last applied from the Filter menu in any tab, while the app is open: the settings its filters open with, what
/// Last Filter runs again, and the Camera Raw grades Previous Settings takes from. The window's tabs share one; a session
/// on its own has its own.
@MainActor @Observable
final class FilterMemory {
    /// What Filter › Last Filter runs again.
    var lastFilter: FilterKind?
    /// The settings it was applied with, all of them.
    private(set) var lastSettings: FilterSettings?
    /// The settings the filters open with; nil until one has been applied.
    @ObservationIgnored private var settings: FilterSettings?
    /// The grades last applied to two different documents, the newest first: one of them is always another photo's.
    private var grades: [(document: UUID, grade: CameraRawSettings)] = []

    /// A filter was applied with these settings.
    func remember(_ kind: FilterKind, _ applied: FilterSettings, in document: UUID) {
        if kind.repeatsAsLastFilter {
            lastFilter = kind
            lastSettings = applied
        }
        if kind == .cameraRaw {
            grades = [(document, applied.cameraRaw)] + grades.filter { $0.document != document }.prefix(1)
        } else {
            settings = applied
        }
    }

    /// What a filter opens with in a tab whose own settings are `own`: those last used in any tab, but for what belongs to
    /// one picture and what isn't the Filter menu's.
    func opening(_ own: FilterSettings) -> FilterSettings { settings.map { $0.inPlace(of: own) } ?? own }

    /// What Last Filter applies there: the same settings as last time, but for what belongs to one picture.
    func repeating(_ kind: FilterKind, _ own: FilterSettings, in document: UUID) -> FilterSettings {
        guard let lastSettings, kind == lastFilter else { return own }
        var result = lastSettings.inPlace(of: own)
        result.faceLiquify = lastSettings.faceLiquify
        result.bodyLiquify = lastSettings.bodyLiquify
        // The same document's grade goes on whole, as it was; another photo's without its crop and geometry.
        if kind == .cameraRaw {
            result.cameraRaw = grades.first?.document == document ? lastSettings.cameraRaw : lastSettings.cameraRaw.onAnotherPhoto(keeping: CameraRawGeometrySettings())
        }
        return result
    }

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
    /// white balance worked out from that picture goes on as the numbers it came to.
    func onAnotherPhoto(keeping geometry: CameraRawGeometrySettings) -> Self {
        var result = self
        result.geometry = geometry
        result.whiteBalance = .custom
        return result
    }
}

extension EditorSession {
    /// The grade Previous Settings puts on the photo in the open Camera Raw panel, when there is one.
    var previousCameraRaw: CameraRawSettings? { document.flatMap { filterMemory.previousGrade(for: $0.id) } }

    /// Camera Raw's Previous Settings: what was last applied to another photo, in place of the panel's settings, as one
    /// step its undo takes back. Every section shows again, or part of the grade would be there unseen.
    func applyPreviousCameraRaw() {
        guard let edit = filterEdit, edit.kind == .cameraRaw, !edit.committing, let previous = previousCameraRaw else { return }
        var settings = edit.settings
        settings.cameraRaw = previous.onAnotherPhoto(keeping: settings.cameraRaw.geometry)
        for group in CameraRawGroup.allCases where group != .geometry { edit.setShows(group, true) }
        edit.cameraRawPointIndex = 0
        updateFilter(settings, preview: edit.preview)
    }
}
