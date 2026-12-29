import Accelerate
import CoreGraphics

/// What of a picture's clipping Camera Raw's panel paints over it: the two warnings beside its scope.
nonisolated struct CameraRawClipPaint: Equatable, Sendable {
    var shadows = false, highlights = false
    var isOn: Bool { shadows || highlights }
}

/// A grade, and what is painted over it: a preview with the same of both is the same picture.
nonisolated struct CameraRawShown: Equatable {
    let settings: FilterSettings, paint: CameraRawClipPaint
}

nonisolated extension FilterJob {
    var paint: CameraRawClipPaint { CameraRawClipPaint(shadows: showsShadowClipping, highlights: showsHighlightClipping) }
    /// What it shows. Nil for a view in the grade's place, which isn't one of it at all: Option held on a slider for what that clips or
    /// masks, and a point color's range. Those have no quick pictures.
    var shown: CameraRawShown? {
        cameraRawClipping != nil || visualizesPointColor >= 0 || showsSharpenMask ? nil : CameraRawShown(settings: settings, paint: paint)
    }
}

/// How much of each of a photo's pixels is selected, as the filter's own blend has it (`PixelAdjust.blend`), for Camera Raw's quick
/// pictures. Drawn once for an open panel, whose selection stays as it is, and made smaller from that for a smaller copy of the
/// photo: drawn anew at that size, a hard edge would come out in steps.
nonisolated struct CameraRawCoverage: Sendable {
    let width: Int, height: Int
    /// 255 where it's all selected, by rows from the top.
    let values: [UInt8]

    init(_ selection: SelectionClip, width: Int, height: Int, mapping: CGAffineTransform) throws {
        let drawn = try PixelAdjust.coverage(selection, width: width, height: height, pixelToDocument: mapping), row = drawn.bytesPerRow
        guard drawn.bitsPerPixel == 8, let data = drawn.dataProvider?.data, CFDataGetLength(data) >= row * (height - 1) + width else { throw ExportError.render }
        self.init(width: width, height: height, values: withExtendedLifetime(data) {
            [UInt8](unsafeUninitializedCapacity: width * height) { to, count in
                guard let from = CFDataGetBytePtr(data), let start = to.baseAddress else { return }
                for y in 0..<height { (start + y * width).initialize(from: from + y * row, count: width) }
                count = width * height
            }
        })
    }
    /// All of a picture this size.
    init(filling width: Int, _ height: Int) { self.init(width: width, height: height, values: [UInt8](repeating: 255, count: width * height)) }
    private init(width: Int, height: Int, values: [UInt8]) {
        self.width = width; self.height = height; self.values = values
    }

    /// The same for a copy of the photo this size.
    func reduced(to width: Int, _ height: Int) throws -> Self {
        if width == self.width, height == self.height { return self }
        var made = [UInt8](repeating: 0, count: width * height)
        let error = values.withUnsafeBytes { from in
            made.withUnsafeMutableBytes { to in
                var source = vImage_Buffer(data: UnsafeMutableRawPointer(mutating: from.baseAddress), height: vImagePixelCount(self.height),
                                           width: vImagePixelCount(self.width), rowBytes: self.width)
                var small = vImage_Buffer(data: to.baseAddress, height: vImagePixelCount(height), width: vImagePixelCount(width), rowBytes: width)
                return vImageScale_Planar8(&source, &small, nil, vImage_Flags(kvImageNoFlags))
            }
        }
        guard error == kvImageNoError else { throw ExportError.render }
        return Self(width: width, height: height, values: made)
    }
}
