import CoreGraphics
import Foundation

/// The lens picked in Camera Raw's Optics, and what its measurements come to for the photo: worked out once, when it's
/// picked, so a project or a preset draws the same wherever it's opened, with or without the database it's from.
nonisolated struct CameraRawLensProfile: Codable, Equatable, Sendable {
    /// As the database has them, to find it again.
    var maker = "", model = ""
    /// As it's shown.
    var name = ""
    /// What the measurements were read at: millimeters, f-number (0: not known) and meters (0: far).
    var focal = 0.0, aperture = 0.0, distance = 0.0
    /// How much smaller than a full frame the photo's sensor is.
    var crop = 1.0
    /// The measurements themselves, by radius from the photo's center to its corners, 0–1 (`LensProfile`). An empty one:
    /// that fault wasn't measured.
    var distortion: [Double] = [], red: [Double] = [], blue: [Double] = [], vignetting: [Double] = []

    static let unreadable = CameraRawLensProfile(focal: -1)

    var isValid: Bool {
        func fits(_ terms: [Double], _ count: Int, _ limit: Double) -> Bool {
            terms.isEmpty || terms.count == count && terms.allSatisfy { $0.isFinite && abs($0) <= limit }
        }
        return [maker, model, name].allSatisfy { $0.count <= 400 } && focal.isFinite && focal > 0 && aperture.isFinite && aperture >= 0
            && distance.isFinite && distance >= 0 && crop.isFinite && crop > 0
            && fits(distortion, 4, 4) && fits(vignetting, 3, 400) && red.isEmpty == blue.isEmpty
            && [red, blue].allSatisfy { fits($0, 3, 2) && ($0.first ?? 1) > 0.5 }
    }

    /// `image` without the lens's faults, at its own depth where `sixteenBit`: `distorts` and `lightens`, 0–1, are how much
    /// of the bending and the falloff is undone. The straightened picture is enlarged just enough to leave no empty edges.
    func corrected(_ image: CGImage, distorts: Double, lightens: Double, sixteenBit: Bool) throws -> CGImage {
        var lens = LensProfile()
        lens.scale = 1
        lens.red.0 = 1; lens.blue.0 = 1
        if distortion.count == 4, distorts > 0 {
            let bend = distortion.map { $0 * distorts }
            lens.distortion = (bend[0], bend[1], bend[2], bend[3])
            if bend.contains(where: { $0 != 0 }) { lens.scale = lens_profile_scale(image.width, image.height, bend) }
        }
        if red.count == 3, blue.count == 3 { lens.red = (red[0], red[1], red[2]); lens.blue = (blue[0], blue[1], blue[2]) }
        if vignetting.count == 3 { lens.vignetting = (vignetting[0], vignetting[1], vignetting[2]); lens.lighten = lightens }
        let hdr = sixteenBit && DeepLayer.isHDR(image), width = image.width, height = image.height
        func context() throws -> CGContext {
            sixteenBit ? try DeepLayer.context(width: width, height: height, hdr: hdr) : try BrushRaster.context(width: width, height: height, mask: false)
        }
        let source = try context(), target = try context()
        BrushRaster.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height), mask: false, context: source)
        guard let pixels = source.data, let result = target.data, source.bytesPerRow == target.bytesPerRow else { throw ExportError.render }
        withExtendedLifetime(source) {
            lens_profile_correct(pixels.assumingMemoryBound(to: UInt8.self), result.assumingMemoryBound(to: UInt8.self), width, height, source.bytesPerRow,
                                 !sixteenBit ? LENS_PIXELS_8 : hdr ? LENS_PIXELS_HALF : LENS_PIXELS_16, &lens)
        }
        guard let made = target.makeImage() else { throw ExportError.render }
        return made
    }

    /// A lens with how much of it is corrected, as the settings have it.
    struct Correction: Equatable, Sendable {
        var lens: CameraRawLensProfile
        var distorts, lightens: Double
        func corrected(_ image: CGImage, sixteenBit: Bool) throws -> CGImage {
            try lens.corrected(image, distorts: distorts, lightens: lightens, sixteenBit: sixteenBit)
        }
    }
}

nonisolated extension CameraRawOpticsSettings {
    /// Whether the profile is a picked lens's rather than the generic one.
    var usesLens: Bool { enableLensProfile && lens != nil }

    /// The picked lens's correction, when it changes anything.
    var lensCorrection: CameraRawLensProfile.Correction? {
        let optics = normalized
        guard optics.usesLens, let lens = optics.lens else { return nil }
        let bends = !lens.distortion.isEmpty && optics.profileDistortion > 0, lightens = !lens.vignetting.isEmpty && optics.profileVignetting > 0
        guard bends || lightens || !lens.red.isEmpty else { return nil }
        return .init(lens: lens, distorts: optics.profileDistortion / 100, lightens: optics.profileVignetting / 100)
    }

    /// What is left to do once it's done. Its color fringing being measured, Remove Chromatic Aberration's generic
    /// shift would only bring some back.
    var withoutLens: Self {
        var result = self
        if lens?.red.isEmpty == false { result.removeChromaticAberration = false }
        result.enableLensProfile = false
        result.lens = nil
        return result
    }
}

nonisolated extension CameraRawSettings {
    /// This grade for `photo`, whose lens needn't be the one it was made with: its own, when it names one that was
    /// measured, and no correction when it names another. A photo that names none keeps the lens there is, which was picked
    /// by hand.
    func withLens(of photo: LensPhoto?) -> Self {
        guard optics.lens != nil, let photo, let profiles = LensProfiles.shared else { return self }
        let own = profiles.profile(of: photo, profiles.match(photo))
        guard own != nil || !photo.lens.isEmpty else { return self }
        var result = self
        result.optics.lens = own
        if own == nil { result.optics.enableLensProfile = false }
        return result
    }
}

/// The preview's picture with its lens's faults taken out, kept while a panel is open: the other sliders then don't bend
/// it anew.
nonisolated final class CameraRawLensCache: @unchecked Sendable {
    private let lock = NSLock()
    private var kept: (source: CGImage, correction: CameraRawLensProfile.Correction, sixteenBit: Bool, result: CGImage)?

    func corrected(_ image: CGImage, by correction: CameraRawLensProfile.Correction, sixteenBit: Bool) throws -> CGImage {
        if let kept = lock.withLock({ kept }), kept.source === image, kept.correction == correction, kept.sixteenBit == sixteenBit { return kept.result }
        let result = try correction.corrected(image, sixteenBit: sixteenBit)
        lock.withLock { kept = (image, correction, sixteenBit, result) }
        return result
    }
}

nonisolated extension LensPhoto {
    /// Whether a picture of this size can be the whole of what the camera took: a profile is measured from the frame's
    /// center to its corners, and a crop has others. `frame` is the photo's size as it was imported, `crop` its sensor's.
    static func isWhole(_ size: CGSize, frame: CGSize?, crop: Double?) -> Bool {
        func proportion(_ size: CGSize) -> Double { max(size.width, size.height) / max(1, min(size.width, size.height)) }
        let own = proportion(size)
        if let frame, abs(own / proportion(frame) - 1) > 0.015 { return false }
        // Sensors are 3:2 or, for Four Thirds and medium format, 4:3; the small ones of compacts and phones are of both.
        let sensors: [Double] = switch crop {
        case .some(0.9..<1.9): [1.5]
        case .some(..<0.9), .some(1.9..<2.1): [4 / 3.0]
        default: [1.5, 4 / 3.0]
        }
        return sensors.contains { abs(own / $0 - 1) < 0.025 }
    }
}

extension EditorSession {
    /// What the document's photo says of the camera and lens it was taken with.
    var lensPhoto: LensPhoto? { LensPhoto(document?.photo) }

    /// Whether the picture Camera Raw works on is the whole photo, for a lens on a sensor of this size.
    func isWholePhoto(crop: Double?) -> Bool {
        guard let picture = filterEdit?.previewSource else { return true }
        return LensPhoto.isWhole(CGSize(width: picture.width, height: picture.height), frame: document?.photo?.frame, crop: crop)
    }

    /// Switches the lens profile on: with the photo's own lens when it names one that was measured, or else the generic one.
    func enableLensProfile() async {
        guard let edit = filterEdit, edit.kind == .cameraRaw else { return }
        var lens: CameraRawLensProfile?
        if edit.settings.cameraRaw.optics.lens == nil, let photo = lensPhoto, let profiles = await LensProfiles.load() {
            lens = profiles.profile(of: photo, profiles.match(photo))
        }
        guard filterEdit === edit, !Task.isCancelled else { return }
        var settings = edit.settings
        settings.cameraRaw.optics.enableLensProfile = true
        if settings.cameraRaw.optics.lens == nil { settings.cameraRaw.optics.lens = lens }
        updateFilter(settings, preview: edit.preview)
    }

    /// Corrects by `lens`, or generically without one.
    func setLensProfile(_ lens: CameraRawLensProfile?) {
        guard let edit = filterEdit, edit.kind == .cameraRaw, edit.settings.cameraRaw.optics.lens != lens else { return }
        var settings = edit.settings
        settings.cameraRaw.optics.lens = lens
        updateFilter(settings, preview: edit.preview)
    }
}
