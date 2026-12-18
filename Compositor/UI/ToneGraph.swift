import SwiftUI

/// What the tone graphs share, Curves, Levels and Camera Raw's histogram and curve, so they read as one family: a
/// rounded well a shade deeper than the panel, a faint grid, the histogram as a soft area under a crisp edge, and the
/// curve's points as rings.
enum ToneGraph {
    static let cornerRadius: CGFloat = 6
    /// How far a curve's plot sits inside its well: a point at either end draws whole, not cut in half by the edge.
    static let inset: CGFloat = 6

    /// The plot inside a graph `size` across, `inset` in from each side and `bottom` more from the foot.
    static func plot(in size: CGSize, inset: CGFloat = inset, bottom: CGFloat = 0) -> CGRect {
        CGRect(x: inset, y: inset, width: max(1, size.width - inset * 2), height: max(1, size.height - inset * 2 - bottom))
    }

    /// Where a level (`x` in, `y` out, each from 0 to 1) lies in `plot`.
    static func location(of level: CGPoint, in plot: CGRect) -> CGPoint {
        CGPoint(x: plot.minX + level.x * plot.width, y: plot.maxY - level.y * plot.height)
    }

    /// The level at `location` in `plot`, unclamped: what a drag there means, the inverse of `location(of:in:)`.
    static func level(at location: CGPoint, in plot: CGRect) -> CGPoint {
        CGPoint(x: (location.x - plot.minX) / plot.width, y: (plot.maxY - location.y) / plot.height)
    }

    /// Colors for Dark or Light.
    struct Palette {
        let light: Bool
        var well: Color { light ? Color(white: 0.985) : Color(white: 0.085) }
        var rim: Color { light ? .black.opacity(0.14) : .white.opacity(0.1) }
        var grid: Color { light ? .black.opacity(0.075) : .white.opacity(0.07) }
        /// The straight line a curve starts as.
        var baseline: Color { light ? .black.opacity(0.2) : .white.opacity(0.2) }
        /// A histogram behind a curve, or Levels' on RGB.
        var histogram: Color { light ? Color(white: 0.5) : Color(white: 0.68) }
        var ink: Color { light ? Color(white: 0.1) : Color(white: 0.96) }
        /// The tones Levels clips, dimmed.
        var clipped: Color { light ? .white.opacity(0.6) : .black.opacity(0.5) }

        /// A channel's color: RGB in ink, then red, green and blue, deeper in Light to stand out on its paler well.
        func channel(_ index: Int) -> Color {
            switch index {
            case 1: light ? Color(red: 0.86, green: 0.17, blue: 0.15) : Color(red: 1, green: 0.36, blue: 0.32)
            case 2: light ? Color(red: 0.1, green: 0.58, blue: 0.22) : Color(red: 0.32, green: 0.86, blue: 0.4)
            case 3: light ? Color(red: 0.14, green: 0.4, blue: 0.92) : Color(red: 0.36, green: 0.58, blue: 1)
            default: ink
            }
        }
    }

    /// Lines dividing the plot into `columns` by `rows`.
    static func grid(_ context: GraphicsContext, in plot: CGRect, columns: Int = 4, rows: Int = 4, color: Color) {
        var path = Path()
        for i in 1..<max(1, columns) {
            let x = (plot.minX + plot.width * CGFloat(i) / CGFloat(columns)).rounded()
            path.move(to: CGPoint(x: x, y: plot.minY)); path.addLine(to: CGPoint(x: x, y: plot.maxY))
        }
        for i in 1..<max(1, rows) {
            let y = (plot.minY + plot.height * CGFloat(i) / CGFloat(rows)).rounded()
            path.move(to: CGPoint(x: plot.minX, y: y)); path.addLine(to: CGPoint(x: plot.maxX, y: y))
        }
        context.stroke(path, with: .color(color), lineWidth: 1)
    }

    /// The diagonal from black to white, dashed: where a curve lies untouched.
    static func baseline(_ context: GraphicsContext, in plot: CGRect, color: Color) {
        var path = Path()
        path.move(to: CGPoint(x: plot.minX, y: plot.maxY)); path.addLine(to: CGPoint(x: plot.maxX, y: plot.minY))
        context.stroke(path, with: .color(color), style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
    }

    /// Each bin evened with its neighbors, for a histogram drawn behind something else, where its shape matters more
    /// than any one level.
    static func smoothed(_ bins: [Double]) -> [Double] {
        guard bins.count > 2 else { return bins }
        return bins.indices.map { i in
            let a = bins[max(0, i - 1)], b = bins[i], c = bins[min(bins.count - 1, i + 1)]
            return (a + b * 2 + c) / 4
        }
    }

    /// The height, from 0 to 1, of each bin against `peak`, spikes past it cut off at the top.
    static func heights(_ bins: [Double], peak: Double) -> [CGFloat] {
        bins.map { peak > 0 && $0.isFinite ? CGFloat(min(1, max(0, $0 / peak))) : 0 }
    }

    /// The x of bin `index`'s center, of `count`, across `plot`.
    private static func x(_ index: Int, of count: Int, in plot: CGRect) -> CGFloat {
        plot.minX + (CGFloat(index) + 0.5) / CGFloat(max(1, count)) * plot.width
    }

    /// A histogram as an area, filled in `color` fading toward the foot, under a line along its top.
    static func histogram(_ context: GraphicsContext, _ bins: [Double], peak: Double, in plot: CGRect, color: Color,
                          fill: Double = 0.5, edge: Double = 0.9) {
        let heights = heights(bins, peak: peak)
        guard !heights.isEmpty, heights.contains(where: { $0 > 0 }) else { return }
        var top = Path()
        for (index, height) in heights.enumerated() {
            let point = CGPoint(x: x(index, of: heights.count, in: plot), y: plot.maxY - height * plot.height)
            if index == 0 {
                top.move(to: CGPoint(x: plot.minX, y: point.y))
            }
            top.addLine(to: point)
        }
        top.addLine(to: CGPoint(x: plot.maxX, y: plot.maxY - (heights.last ?? 0) * plot.height))
        var area = top
        area.addLine(to: CGPoint(x: plot.maxX, y: plot.maxY))
        area.addLine(to: CGPoint(x: plot.minX, y: plot.maxY))
        area.closeSubpath()
        context.fill(area, with: .linearGradient(Gradient(colors: [color.opacity(fill), color.opacity(fill * 0.45)]),
                                                 startPoint: CGPoint(x: 0, y: plot.minY), endPoint: CGPoint(x: 0, y: plot.maxY)))
        if edge > 0 { context.stroke(top, with: .color(color.opacity(edge)), lineWidth: 1) }
    }

    /// Red, green and blue histograms together, as Camera Raw and Lightroom show them: where two overlap, their mix
    /// (yellow, cyan or magenta), and where all three do, gray, rather than three colors muddied over one another.
    static func rgbHistogram(_ context: GraphicsContext, red: [Double], green: [Double], blue: [Double], peak: Double,
                             in plot: CGRect, light: Bool) {
        let regions = overlaps([heights(red, peak: peak), heights(green, peak: peak), heights(blue, peak: peak)])
        // From the foot up, each region reaching a little down over the one below where it shows, so no seam of the
        // background shows between them.
        for mask in [7, 3, 5, 6, 1, 2, 4] {
            guard let region = regions[mask] else { continue }
            let count = region.lower.count
            var path = Path()
            for index in 0..<count {
                let point = CGPoint(x: x(index, of: count, in: plot), y: plot.maxY - region.upper[index] * plot.height)
                if index == 0 { path.move(to: point) } else { path.addLine(to: point) }
            }
            for index in (0..<count).reversed() {
                let overlap: CGFloat = mask != 7 && region.upper[index] > region.lower[index] ? 0.75 : 0
                path.addLine(to: CGPoint(x: x(index, of: count, in: plot), y: plot.maxY - region.lower[index] * plot.height + overlap))
            }
            path.closeSubpath()
            context.fill(path, with: .color(mix(mask, light: light)))
        }
    }

    /// How three histograms' heights stack, bin by bin, keyed by which channels show there (bits 1, 2, 4: red, green,
    /// blue): all three from the foot up to the lowest; the two highest from there up to the middle one; the highest
    /// alone from there up to itself. A region absent from a bin has its foot and top together; one absent from every
    /// bin is left out.
    static func overlaps(_ channels: [[CGFloat]]) -> [Int: (lower: [CGFloat], upper: [CGFloat])] {
        let count = channels.count == 3 ? channels.map(\.count).min() ?? 0 : 0
        guard count > 0 else { return [:] }
        var lower = [Int: [CGFloat]](), upper = [Int: [CGFloat]]()
        for mask in [1, 2, 3, 4, 5, 6, 7] {
            lower[mask] = [CGFloat](repeating: 0, count: count); upper[mask] = lower[mask]
        }
        for index in 0..<count {
            let values = (0..<3).map { channels[$0][index] }
            let order = (0..<3).sorted { values[$0] < values[$1] }
            let low = values[order[0]], middle = values[order[1]], high = values[order[2]]
            let pair = (1 << order[1]) | (1 << order[2]), single = 1 << order[2]
            for mask in 1...7 {
                let (foot, top): (CGFloat, CGFloat) = mask == 7 ? (0, low) : mask == pair ? (low, middle)
                    : mask == single ? (middle, high) : (middle, middle)
                lower[mask]![index] = foot; upper[mask]![index] = top
            }
        }
        var regions = [Int: (lower: [CGFloat], upper: [CGFloat])]()
        for mask in 1...7 where zip(lower[mask]!, upper[mask]!).contains(where: { $1 > $0 }) {
            regions[mask] = (lower[mask]!, upper[mask]!)
        }
        return regions
    }

    /// The color for the channels in `mask` (bits 1, 2, 4: red, green, blue) seen together.
    private static func mix(_ mask: Int, light: Bool) -> Color {
        switch (mask, light) {
        case (1, false): Color(red: 0.92, green: 0.29, blue: 0.27)
        case (2, false): Color(red: 0.3, green: 0.78, blue: 0.36)
        case (4, false): Color(red: 0.3, green: 0.5, blue: 1)
        case (3, false): Color(red: 0.9, green: 0.82, blue: 0.3)
        case (6, false): Color(red: 0.3, green: 0.78, blue: 0.86)
        case (5, false): Color(red: 0.78, green: 0.4, blue: 0.92)
        case (_, false): Color(white: 0.72)
        case (1, true): Color(red: 0.9, green: 0.3, blue: 0.28)
        case (2, true): Color(red: 0.25, green: 0.68, blue: 0.32)
        case (4, true): Color(red: 0.25, green: 0.45, blue: 0.95)
        case (3, true): Color(red: 0.88, green: 0.74, blue: 0.18)
        case (6, true): Color(red: 0.2, green: 0.66, blue: 0.78)
        case (5, true): Color(red: 0.7, green: 0.32, blue: 0.84)
        case (_, true): Color(white: 0.58)
        }
    }

    /// `samples`, from 0 to 1 at evenly spaced inputs, as a line across `plot`.
    static func curve(_ samples: [Double], in plot: CGRect) -> Path {
        var path = Path()
        for (index, sample) in samples.enumerated() {
            let point = location(of: CGPoint(x: CGFloat(index) / CGFloat(max(1, samples.count - 1)), y: CGFloat(min(1, max(0, sample)))),
                                 in: plot)
            if index == 0 { path.move(to: point) } else { path.addLine(to: point) }
        }
        return path
    }

    static func strokeCurve(_ context: GraphicsContext, _ path: Path, color: Color, width: CGFloat = 2) {
        context.stroke(path, with: .color(color), style: StrokeStyle(lineWidth: width, lineCap: .round, lineJoin: .round))
    }

    /// A curve's point: a ring, or filled with a soft halo when it's the one selected.
    static func point(_ context: GraphicsContext, at center: CGPoint, color: Color, selected: Bool, palette: Palette) {
        func circle(_ radius: CGFloat) -> Path {
            Path(ellipseIn: CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2))
        }
        if selected {
            context.fill(circle(8), with: .color(color.opacity(0.22)))
            context.fill(circle(4.5), with: .color(color))
            context.stroke(circle(4.5), with: .color(palette.well), lineWidth: 1)
        } else {
            context.fill(circle(4), with: .color(palette.well))
            context.stroke(circle(4), with: .color(color), lineWidth: 1.5)
        }
    }

    /// A bar from `from` to `to`, along an axis of a graph: what each input or output level looks like.
    static func ramp(_ from: Color, _ to: Color, vertical: Bool) -> some View {
        RoundedRectangle(cornerRadius: 2, style: .continuous)
            .fill(LinearGradient(colors: [from, to], startPoint: vertical ? .bottom : .leading, endPoint: vertical ? .top : .trailing))
            .overlay(RoundedRectangle(cornerRadius: 2, style: .continuous).strokeBorder(.primary.opacity(0.14), lineWidth: 0.5))
    }

    /// The ends of a channel's ramp: black to white for RGB; for a color channel, from its opposite to itself, as
    /// raising its curve adds the color and lowering it adds the opposite (red and cyan, green and magenta, blue and
    /// yellow).
    static func rampEnds(channel index: Int) -> (Color, Color) {
        switch index {
        case 1: (Color(red: 0.1, green: 0.66, blue: 0.7), Color(red: 0.95, green: 0.2, blue: 0.18))
        case 2: (Color(red: 0.78, green: 0.22, blue: 0.7), Color(red: 0.2, green: 0.78, blue: 0.3))
        case 3: (Color(red: 0.9, green: 0.78, blue: 0.16), Color(red: 0.2, green: 0.42, blue: 0.98))
        default: (.black, .white)
        }
    }
}

extension View {
    /// The tone graphs' well: rounded, a shade deeper than the panel, edged with a hairline; anything drawn past its
    /// corners is cut off.
    func toneGraphWell(_ palette: ToneGraph.Palette) -> some View {
        let shape = RoundedRectangle(cornerRadius: ToneGraph.cornerRadius, style: .continuous)
        return background(palette.well, in: shape).clipShape(shape)
            .overlay(shape.strokeBorder(palette.rim, lineWidth: 1))
    }
}
