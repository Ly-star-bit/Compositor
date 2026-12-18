import CoreGraphics
import Foundation

/// What a look at a photo found: whether anyone's eyes seem shut, whether it is in focus, and whether the light is blown or
/// lost on the faces. It reports; it never decides to throw a photo away.
nonisolated struct PhotoReport: Equatable, Sendable {
    var faces = 0
    /// Faces with an eye that looks closed.
    var closedEyes = 0
    /// How crisp the faces are (or the picture, without one), as the lightness detail that is left after blurring it a little more:
    /// 1 is as soft as it can be, 2.5 and over is crisp.
    var sharpness = 0.0
    /// The share of the faces (or the picture) at or near white, and at or near black.
    var overexposed = 0.0, underexposed = 0.0

    var isSoft: Bool { sharpness > 0 && sharpness < PhotoCheck.softBelow }
    var hasClosedEyes: Bool { closedEyes > 0 }
    var isBlownOut: Bool { overexposed > PhotoCheck.blownAbove }
    var isTooDark: Bool { underexposed > PhotoCheck.darkAbove }

    /// What to tell the person, in a few words each.
    var notes: [String] {
        var result: [String] = []
        if hasClosedEyes { result.append(closedEyes > 1 ? String(localized: "Several people may have their eyes closed.") : String(localized: "Someone may have their eyes closed.")) }
        if isSoft { result.append(String(localized: "May be out of focus.")) }
        if isBlownOut { result.append(String(localized: "Highlights look blown out.")) }
        if isTooDark { result.append(String(localized: "Looks too dark.")) }
        return result
    }
}

nonisolated enum PhotoCheck {
    /// An eye's height over its width below this reads as shut.
    static let closedBelow = 0.16
    static let softBelow = 1.5
    static let blownAbove = 0.12, darkAbove = 0.55

    /// How open the eyes are, height over width (the narrower of the two eyes), 0.3 and over for an open one; nil without eyes.
    static func eyeOpenness(_ face: FaceLandmarks) -> Double? {
        guard let frame = FaceFrame(face) else { return nil }
        func openness(_ eye: [CGPoint]) -> Double? {
            guard eye.count >= 4 else { return nil }
            let across = eye.map { Double($0.x * frame.across.dx + $0.y * frame.across.dy) }
            let up = eye.map { Double($0.x * frame.up.dx + $0.y * frame.up.dy) }
            let width = (across.max() ?? 0) - (across.min() ?? 0), height = (up.max() ?? 0) - (up.min() ?? 0)
            return width > 1 ? height / width : nil
        }
        let both = [openness(face.leftEye), openness(face.rightEye)].compactMap { $0 }
        return both.min()
    }

    /// The lightness of `image` at 0…255, row by row, the part in `region` only, shrunk so its long side is about `side`.
    static func luma(of image: CGImage, region: CGRect?, side: Int) -> (values: [Float], width: Int, height: Int)? {
        let bounds = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        let crop = (region?.intersection(bounds)).flatMap { $0.isNull || $0.width < 16 || $0.height < 16 ? nil : $0.integral } ?? bounds
        guard let piece = image.cropping(to: crop) else { return nil }
        let factor = min(1, CGFloat(side) / CGFloat(max(piece.width, piece.height)))
        let width = max(8, Int((CGFloat(piece.width) * factor).rounded())), height = max(8, Int((CGFloat(piece.height) * factor).rounded()))
        guard let pixels = try? FaceMasks.workingPixels(piece, width: width, height: height) else { return nil }
        var values = [Float](repeating: 0, count: width * height)
        pixels.withUnsafeBufferPointer { buffer in
            for i in 0..<(width * height) { values[i] = FaceMasks.ycc(buffer.baseAddress! + i * 4).y }
        }
        return (values, width, height)
    }

    /// How crisp `luma` is: the mean strength of its fine detail (a Laplacian) over what is left of it after a further light blur.
    /// A crisp picture loses most of its detail to that blur; one already soft loses little, so the ratio tells focus from
    /// content.
    static func sharpness(luma: [Float], width: Int, height: Int) -> Double {
        guard width > 4, height > 4 else { return 0 }
        func detail(_ v: [Float]) -> Double {
            var total = 0.0
            for y in 1..<(height - 1) {
                for x in 1..<(width - 1) {
                    let i = y * width + x
                    total += Double(abs(4 * v[i] - v[i - 1] - v[i + 1] - v[i - width] - v[i + width]))
                }
            }
            return total / Double((width - 2) * (height - 2))
        }
        let blurred = FaceMasks.blurredFloat(luma, width: width, height: height, sigma: 1.2)
        let after = detail(blurred)
        return after < 1e-3 ? 1 : detail(luma) / after
    }

    /// Looks at `image`, given the faces in it: the faces' boxes are what is judged, or the whole picture when there are none.
    static func inspect(_ image: CGImage, faces: [FaceLandmarks]) -> PhotoReport {
        var report = PhotoReport(faces: faces.count)
        report.closedEyes = faces.filter { ($0.bounds.width > 24) && (eyeOpenness($0) ?? 1) < closedBelow }.count
        let region = faces.max { $0.bounds.width < $1.bounds.width }.map { $0.bounds.insetBy(dx: -$0.bounds.width * 0.15, dy: -$0.bounds.height * 0.15) }
        guard let sample = luma(of: image, region: region, side: 512) else { return report }
        report.sharpness = sharpness(luma: sample.values, width: sample.width, height: sample.height)
        let total = Double(sample.values.count)
        report.overexposed = Double(sample.values.filter { $0 >= 248 }.count) / total
        report.underexposed = Double(sample.values.filter { $0 <= 12 }.count) / total
        return report
    }
}
