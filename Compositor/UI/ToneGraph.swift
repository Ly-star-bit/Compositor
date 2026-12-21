import SwiftUI

/// What the tone graphs share, Curves, Levels and Camera Raw's histogram and curve, so they read as one family: a
/// rounded well a shade deeper than the panel, a faint grid, the histogram as a thin line with nothing filled under it,
/// and the curve's points as rings.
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
        var histogram: Color { light ? Color(white: 0.42) : Color(white: 0.68) }
        var ink: Color { light ? Color(white: 0.1) : Color(white: 0.96) }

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

    /// Diagonal hatching over `rect`, for the tones a graph cuts off: it reads as set aside without darkening the
    /// histogram drawn under it, as a fill did.
    static func hatch(_ context: GraphicsContext, in rect: CGRect, color: Color, spacing: CGFloat = 7) {
        guard rect.width > 0, rect.height > 0 else { return }
        var path = Path()
        var x = rect.minX - rect.height
        while x < rect.maxX {
            // Each stroke climbs the rect at 45°; it starts and ends where it meets the rect's sides.
            let start = max(0, (rect.minX - x) / rect.height), end = min(1, (rect.maxX - x) / rect.height)
            if start < end {
                path.move(to: CGPoint(x: x + start * rect.height, y: rect.maxY - start * rect.height))
                path.addLine(to: CGPoint(x: x + end * rect.height, y: rect.maxY - end * rect.height))
            }
            x += spacing
        }
        context.stroke(path, with: .color(color), lineWidth: 1)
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

    /// `bins` across `columns` when a graph is narrower than the bins' count: each column takes the highest of the
    /// bins it covers, so a narrow graph loses no peak. A graph at least as wide as the bins keeps them as they are.
    static func resampled(_ bins: [Double], columns: Int) -> [Double] {
        guard columns > 0, columns < bins.count else { return bins }
        return (0..<columns).map { column in
            let lower = Int(Double(column) * Double(bins.count) / Double(columns))
            let upper = min(bins.count, max(lower + 1, Int((Double(column + 1) * Double(bins.count) / Double(columns)).rounded(.up))))
            return bins[lower..<upper].max() ?? 0
        }
    }

    /// The x of bin `index`'s center, of `count`, across `plot`.
    private static func x(_ index: Int, of count: Int, in plot: CGRect) -> CGFloat {
        plot.minX + (CGFloat(index) + 0.5) / CGFloat(max(1, count)) * plot.width
    }

    /// A histogram as a line along its top, `color` at `opacity`, with nothing filled under it: each channel's shape
    /// reads through the ones drawn over it, as Capture One's histogram shows them. Bins past `peak` draw at the top,
    /// where a spike and a full well look alike, so they are ticked along the rim: their real height is above the graph.
    static func histogramLine(_ context: GraphicsContext, _ bins: [Double], peak: Double, in plot: CGRect, color: Color,
                              width: CGFloat = 1.25, opacity: Double = 1) {
        let values = resampled(bins, columns: max(1, Int(plot.width.rounded())))
        let heights = heights(values, peak: peak)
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
        context.stroke(top, with: .color(color.opacity(opacity)),
                       style: StrokeStyle(lineWidth: width, lineCap: .round, lineJoin: .round))
        guard peak > 0 else { return }
        var marks = Path()
        for index in bins.indices where bins[index].isFinite && bins[index] > peak {
            let left = plot.minX + CGFloat(index) / CGFloat(bins.count) * plot.width
            let right = plot.minX + CGFloat(index + 1) / CGFloat(bins.count) * plot.width
            marks.move(to: CGPoint(x: left, y: plot.minY + 1))
            marks.addLine(to: CGPoint(x: max(right, left + 1), y: plot.minY + 1))
        }
        context.stroke(marks, with: .color(color.opacity(opacity)), style: StrokeStyle(lineWidth: 2, lineCap: .butt))
    }

    /// Red, green and blue as three lines over one another, blue lowest: where they cross, each keeps its own color.
    static func rgbLines(_ context: GraphicsContext, red: [Double], green: [Double], blue: [Double], peak: Double,
                         in plot: CGRect, palette: Palette) {
        histogramLine(context, blue, peak: peak, in: plot, color: palette.channel(3))
        histogramLine(context, green, peak: peak, in: plot, color: palette.channel(2))
        histogramLine(context, red, peak: peak, in: plot, color: palette.channel(1))
    }

    /// Hue around the wheel, saturation outward from the center: the vectorscope, shown in place of the histogram.
    /// The scope square sits in the middle of the strip, saturation 1 on its ring, each hue in its own color.
    static func vectorscope(_ context: GraphicsContext, in size: CGSize, scope: CameraRawScope?, palette: Palette) {
        let side = min(size.width, size.height) - 8
        // Nothing to draw in a strip too small to hold the ring.
        guard side > 0 else { return }
        let origin = CGPoint(x: (size.width - side) / 2, y: (size.height - side) / 2)
        let center = CGPoint(x: size.width / 2, y: size.height / 2), radius = side * 0.48
        var guides = Path(ellipseIn: CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2))
        guides.move(to: CGPoint(x: center.x - radius, y: center.y)); guides.addLine(to: CGPoint(x: center.x + radius, y: center.y))
        guides.move(to: CGPoint(x: center.x, y: center.y - radius)); guides.addLine(to: CGPoint(x: center.x, y: center.y + radius))
        context.stroke(guides, with: .color(palette.ink.opacity(0.14)), lineWidth: 1)
        for sixth in 0..<6 {
            let angle = Double(sixth) / 6 * 2 * .pi
            let mark = CGPoint(x: center.x + cos(angle) * radius, y: center.y - sin(angle) * radius)
            context.fill(Path(ellipseIn: CGRect(x: mark.x - 2.5, y: mark.y - 2.5, width: 5, height: 5)),
                         with: .color(Color(hue: Double(sixth) / 6, saturation: 0.85, brightness: palette.light ? 0.8 : 0.95)))
        }
        guard let scope else { return }
        let peak = scope.vectorscope.max() ?? 0
        guard peak > 0 else { return }
        let count = CameraRawScope.scopeSide
        let cell = side / CGFloat(count)
        for index in scope.vectorscope.indices where scope.vectorscope[index] > 0 {
            let column = index % count
            let row = index / count
            let amount = min(1, scope.vectorscope[index] / peak)
            let dx = (Double(column) + 0.5) / Double(count) - 0.5, dy = (Double(row) + 0.5) / Double(count) - 0.5
            var hue = atan2(dy, dx) / (2 * .pi)
            if hue < 0 { hue += 1 }
            let saturation = min(1, hypot(dx, dy) / 0.48)
            let color = Color(hue: hue, saturation: 0.2 + 0.7 * saturation, brightness: palette.light ? 0.7 : 1)
            let rect = CGRect(x: origin.x + CGFloat(column) * cell, y: origin.y + side - CGFloat(row + 1) * cell,
                              width: cell + 0.2, height: cell + 0.2)
            context.fill(Path(rect), with: .color(color.opacity(0.3 + 0.7 * sqrt(amount))))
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
