import CoreGraphics
import Foundation

/// Where a mask lets anything through: the part of it that isn't black. A retouch's masks cover a lip or an eye as often
/// as the whole picture, and what is drawn or adjusted behind one need only be worked out there. Outside it nothing
/// shows, so the picture comes out the same, pixel for pixel, many times sooner.
nonisolated enum MaskExtent {
    /// Off, what is drawn or adjusted behind a mask is worked out over the whole of its place, as it was before masks
    /// were measured: for the tests that check the two come out alike.
    nonisolated(unsafe) static var isEnabled = true

    /// How far past its last pixel that isn't black a mask can reach once resampled: this many of its own pixels and as
    /// many of the pixels it is drawn into.
    static let margin: CGFloat = 4

    private final class Entry {
        weak var image: CGImage?
        let extent: CGRect
        init(_ image: CGImage, _ extent: CGRect) { self.image = image; self.extent = extent }
    }
    private static let lock = NSLock()
    nonisolated(unsafe) private static var entries: [ObjectIdentifier: Entry] = [:]

    /// The part of `mask` that isn't black, in its pixels (the first row at the top); empty when all of it is black. All
    /// of it for a mask this doesn't read: anything but plain 8-bit gray. Worked out once for each mask.
    static func extent(of mask: CGImage) -> CGRect {
        let whole = CGRect(x: 0, y: 0, width: mask.width, height: mask.height)
        guard mask.bitsPerComponent == 8, mask.bitsPerPixel == 8, mask.alphaInfo == .none, !mask.isMask, mask.decode == nil,
              mask.colorSpace?.model == .monochrome else { return whole }
        let key = ObjectIdentifier(mask)
        if let known = lock.withLock({ entries[key] }), known.image === mask { return known.extent }
        guard let data = mask.dataProvider?.data, let bytes = CFDataGetBytePtr(data),
              CFDataGetLength(data) >= mask.bytesPerRow * (mask.height - 1) + mask.width else { return whole }
        // Held to the end: a painted mask's bytes stay only while its data does.
        defer { withExtendedLifetime(data) {} }
        var top = mask.height, bottom = -1, left = mask.width, right = -1
        for row in 0..<mask.height {
            let line = bytes + row * mask.bytesPerRow
            var first = 0
            while first < mask.width, line[first] == 0 { first += 1 }
            guard first < mask.width else { continue }
            var last = mask.width - 1
            while line[last] == 0 { last -= 1 }
            top = min(top, row)
            bottom = row
            left = min(left, first)
            right = max(right, last)
        }
        let extent = bottom < 0 ? CGRect.zero : CGRect(x: left, y: top, width: right - left + 1, height: bottom - top + 1)
        lock.withLock {
            // The masks of layers since deleted go.
            if entries.count > 256 { entries = entries.filter { $0.value.image != nil } }
            entries[key] = Entry(mask, extent)
        }
        return extent
    }

    /// Where `mask` lets anything through when Core Graphics draws it, or clips with it, into `rect`, its first row at
    /// `rect.maxY` as images go: `extent(of:)` there, grown by `margin`. `unitsPerPixel`: the
    /// drawing's units to a pixel of what it is drawn into. Empty when the mask lets nothing through.
    static func area(of mask: CGImage, drawnIn rect: CGRect, unitsPerPixel: CGFloat = 1) -> CGRect {
        let extent = extent(of: mask)
        guard !extent.isEmpty, mask.width > 0, mask.height > 0 else { return .zero }
        let across = rect.width / CGFloat(mask.width), down = rect.height / CGFloat(mask.height)
        let placed = CGRect(x: rect.minX + extent.minX * across, y: rect.maxY - extent.maxY * down,
                            width: extent.width * across, height: extent.height * down)
        // Not kept within `rect`: a clip's edge at the mask's own, between pixels, would soften that edge a second time.
        let reach = margin * (max(abs(across), abs(down)) + unitsPerPixel)
        return placed.insetBy(dx: -reach, dy: -reach)
    }
}
