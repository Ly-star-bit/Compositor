import SwiftUI

/// Where a scope's parts lie in a graph `size` across, for the trace and for the marks drawn over it.
struct ScopeLayout {
    let mode: CameraRawScopeMode
    let size: CGSize
    /// Whether the clipping keys are in the upper corners: the waveforms start below them.
    var hasKeys = false
    /// The levels are written beside the waveforms where there's room for it.
    var labels: CGFloat { (mode == .waveform || mode == .parade) && size.height >= 130 && size.width >= 240 ? 26 : 0 }

    /// The plots the levels go up in: one, or the parade's three.
    var plots: [CGRect] {
        let top: CGFloat = mode == .histogram ? hasKeys ? 8 : 4 : hasKeys ? 20 : 7, bottom: CGFloat = mode == .histogram ? 0 : 7
        let area = CGRect(x: labels, y: top, width: max(1, size.width - labels), height: max(1, size.height - top - bottom))
        guard mode == .parade else { return [area] }
        let gap: CGFloat = 5, width = max(1, (area.width - gap * 2) / 3)
        return (0..<3).map { CGRect(x: area.minX + CGFloat($0) * (width + gap), y: area.minY, width: width, height: area.height) }
    }
    /// The vectorscope's square, in the middle.
    var square: CGRect {
        let side = max(1, min(size.width, size.height) - 8)
        return CGRect(x: (size.width - side) / 2, y: (size.height - side) / 2, width: side, height: side)
    }

    /// Where a color lies in the vectorscope `reach` across from its middle; `isInside` is false for one past its edge, which
    /// is put on that.
    func place(_ color: (across: Double, up: Double), reach: Double) -> (point: CGPoint, isInside: Bool) {
        let square = square, far = max(abs(color.across), abs(color.up)), factor = far > reach ? reach / far : 1
        return (CGPoint(x: square.midX + color.across * factor / reach * square.width / 2, y: square.midY - color.up * factor / reach * square.height / 2),
                far <= reach)
    }
    /// Where `level`, 0 to 1, lies up `plot`.
    func height(of level: Double, in plot: CGRect) -> CGFloat { plot.maxY - (level * 255 + 0.5) / 256 * plot.height }
}

/// The color under the pointer, for its place in each scope.
struct ScopeMark: Equatable {
    let red: Int, green: Int, blue: Int
    /// How far across the picture it is, 0 to 1.
    var column: Double?
    var brightness: Double { (0.2126 * Double(red) + 0.7152 * Double(green) + 0.0722 * Double(blue)) / 255 }
}

/// One scope: the histogram, the waveform, the RGB parade or the vectorscope, in Camera Raw's panel and in the View menu's.
struct ScopeGraph: View {
    let mode: CameraRawScopeMode
    let scope: CameraRawScope?
    /// Another picture's, to match this one by: under this one's, and over the histogram, whose fills would cover it.
    var reference: CameraRawScope?
    var showsSkinLine = true
    /// How often the histogram is evened, over a few tones each way: it reads as the picture's shape rather than each bin's
    /// own count, and one counted from a small copy, whose tones fall in clumps, as the picture's own does.
    private static let evened = 8
    /// The clipping keys lie over its upper corners.
    var hasKeys = false
    /// Whether the skin line shows, one setting for both panels.
    static let skinLineKey = "scopes.skinLine"
    @Environment(\.colorScheme) private var colorScheme
    private var palette: ToneGraph.Palette { ToneGraph.Palette(light: colorScheme == .light) }

    var body: some View {
        Canvas { context, size in
            let layout = ScopeLayout(mode: mode, size: size, hasKeys: hasKeys)
            switch mode {
            case .histogram: histogram(context, layout)
            case .waveform, .parade: waves(context, layout)
            case .vectorscope: vectorscope(context, layout)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(mode == .histogram ? String(localized: "RGB histogram") : mode.title)
    }

    private func histogram(_ context: GraphicsContext, _ layout: ScopeLayout) {
        // Five zones, as Camera Raw's: blacks, shadows, exposure, highlights, whites.
        ToneGraph.grid(context, in: CGRect(origin: .zero, size: layout.size), columns: 5, rows: 1, color: palette.grid.opacity(0.7))
        func bins(_ scope: CameraRawScope) -> (all: [[Double]], peak: Double) {
            let all = [scope.red, scope.green, scope.blue].map { (0..<Self.evened).reduce($0) { bins, _ in ToneGraph.smoothed(bins) } }
            // Evened, the tallest is lower than it was counted: it still reaches the top.
            return (all, min(scope.peak, all.compactMap { $0.max() }.max() ?? 0))
        }
        if let scope, scope.peak > 0 {
            let bins = bins(scope)
            ToneGraph.rgbFills(context, red: bins.all[0], green: bins.all[1], blue: bins.all[2], peak: bins.peak, in: layout.plots[0], palette: palette)
        }
        if let reference, reference.peak > 0 {
            let bins = bins(reference)
            ToneGraph.rgbLines(context, red: bins.all[0], green: bins.all[1], blue: bins.all[2], peak: bins.peak, in: layout.plots[0],
                               palette: palette, dash: [2, 3], opacity: 0.75)
        }
    }

    private func waves(_ context: GraphicsContext, _ layout: ScopeLayout) {
        for (index, plot) in layout.plots.enumerated() {
            for quarter in 0...4 {
                let y = layout.height(of: Double(quarter) / 4, in: plot).rounded() + 0.5
                var line = Path()
                line.move(to: CGPoint(x: plot.minX, y: y)); line.addLine(to: CGPoint(x: plot.maxX, y: y))
                context.stroke(line, with: .color(quarter % 4 == 0 ? palette.baseline : palette.grid), lineWidth: 1)
                guard index == 0, layout.labels > 0 else { continue }
                context.draw(Text(verbatim: "\(quarter * 25)").font(.system(size: 9).monospacedDigit()).foregroundStyle(palette.ink.opacity(0.45)),
                             at: CGPoint(x: plot.minX - 5, y: min(max(y, 7), layout.size.height - 7)), anchor: .trailing)
            }
            let channel = mode == .parade ? index : 3
            // Neutral where the trace has a color, a color where it has none.
            draw(reference?.waves, channel, mode == .parade ? palette.ink.opacity(0.8) : palette.reference)
            draw(scope?.waves, channel, palette.channel(mode == .parade ? index + 1 : 0))
            func draw(_ waves: ScopeWaves?, _ channel: Int, _ color: Color) {
                guard let image = waves?.image(channel, color: components(color, context)) else { return }
                var context = context
                context.opacity = Double(color.resolve(in: context.environment).opacity)
                context.draw(Image(decorative: image, scale: 1).interpolation(.high), in: plot)
            }
        }
    }

    private func vectorscope(_ context: GraphicsContext, _ layout: ScopeLayout) {
        let square = layout.square, center = CGPoint(x: square.midX, y: square.midY)
        let reach = scope?.colors?.reach ?? ScopeColors.reach, unit = square.width / 2 / reach
        func circle(_ radius: Double) -> Path { Path(ellipseIn: CGRect(x: center.x, y: center.y, width: 0, height: 0).insetBy(dx: -radius * unit, dy: -radius * unit)) }
        var guides = Path()
        for radius in [0.5, 0.25, 0.125, 0.0625] where radius <= reach && radius > reach / 5 { guides.addPath(circle(radius)) }
        let arm = min(0.5, reach) * unit
        guides.move(to: CGPoint(x: center.x - arm, y: center.y)); guides.addLine(to: CGPoint(x: center.x + arm, y: center.y))
        guides.move(to: CGPoint(x: center.x, y: center.y - arm)); guides.addLine(to: CGPoint(x: center.x, y: center.y + arm))
        context.stroke(guides, with: .color(palette.ink.opacity(0.13)), lineWidth: 1)
        if showsSkinLine {
            func ray(_ degrees: Double) -> CGPoint {
                CGPoint(x: center.x + cos(degrees * .pi / 180) * arm, y: center.y - sin(degrees * .pi / 180) * arm)
            }
            let skin = ScopeColors.skin
            var band = Path(), line = Path()
            band.move(to: center)
            band.addArc(center: center, radius: arm, startAngle: .degrees(-skin.middle - skin.spread), endAngle: .degrees(-skin.middle + skin.spread), clockwise: false)
            band.closeSubpath()
            context.fill(band, with: .color(palette.reference.opacity(palette.light ? 0.16 : 0.13)))
            line.move(to: center); line.addLine(to: ray(skin.middle))
            context.stroke(line, with: .color(palette.reference.opacity(0.7)), lineWidth: 1)
        }
        draw(reference?.colors, only: components(palette.ink, context))
        draw(scope?.colors, only: nil)
        func draw(_ colors: ScopeColors?, only: [Float]?) {
            // Counted at another zoom, it would lie in the wrong places.
            guard let colors, colors.reach == reach, let image = colors.image(brightness: palette.light ? 0.5 : 0.8, only: only) else { return }
            context.draw(Image(decorative: image, scale: 1).interpolation(.high), in: square)
        }
        // The six full colors at three quarters, as color bars have them.
        for (index, name) in ["R", "Y", "G", "C", "B", "M"].enumerated() {
            let full = [(1.0, 0.0, 0.0), (1, 1, 0), (0, 1, 0), (0, 1, 1), (0, 0, 1), (1, 0, 1)][index]
            let place = layout.place(ScopeColors.place(full.0 * 0.75, full.1 * 0.75, full.2 * 0.75), reach: reach)
            guard place.isInside else { continue }
            let color = Color(hue: Double(index) / 6, saturation: 0.75, brightness: palette.light ? 0.75 : 0.95)
            context.stroke(Path(CGRect(x: place.point.x - 4, y: place.point.y - 4, width: 8, height: 8)), with: .color(color), lineWidth: 1)
            guard square.width >= 150 else { continue }
            let far = hypot(place.point.x - center.x, place.point.y - center.y), out = (far + 11) / far
            context.draw(Text(verbatim: name).font(.system(size: 9, weight: .medium)).foregroundStyle(palette.ink.opacity(0.55)),
                         at: CGPoint(x: center.x + (place.point.x - center.x) * out, y: center.y + (place.point.y - center.y) * out))
        }
    }

    private func components(_ color: Color, _ context: GraphicsContext) -> [Float] {
        let made = color.resolve(in: context.environment)
        return [made.red, made.green, made.blue].map { min(1, max(0, $0)) }
    }
}

/// Where the color under the pointer lies in a scope. Apart from the trace, which isn't drawn again as the pointer moves.
struct ScopeMarks: View {
    let mode: CameraRawScopeMode
    let mark: ScopeMark
    var zoom = 1
    var hasKeys = false
    @Environment(\.colorScheme) private var colorScheme
    private var palette: ToneGraph.Palette { ToneGraph.Palette(light: colorScheme == .light) }

    var body: some View {
        Canvas { context, size in
            let layout = ScopeLayout(mode: mode, size: size, hasKeys: hasKeys)
            func ring(_ point: CGPoint, faint: Bool = false) {
                let circle = Path(ellipseIn: CGRect(x: point.x - 4.5, y: point.y - 4.5, width: 9, height: 9))
                context.stroke(circle, with: .color(palette.well), lineWidth: 3.5)
                context.stroke(circle, with: .color(Studio.mark.opacity(faint ? 0.5 : 1)), lineWidth: 1.5)
            }
            switch mode {
            case .histogram:
                let x = (mark.brightness * size.width).rounded()
                var line = Path()
                line.move(to: CGPoint(x: x, y: 0))
                line.addLine(to: CGPoint(x: x, y: size.height))
                context.stroke(line, with: .color(Studio.mark.opacity(0.85)), lineWidth: 1)
            case .waveform, .parade:
                let levels = mode == .waveform ? [mark.brightness] : [mark.red, mark.green, mark.blue].map { Double($0) / 255 }
                for (level, plot) in zip(levels, layout.plots) {
                    guard let column = mark.column else { continue }
                    ring(CGPoint(x: plot.minX + column * plot.width, y: layout.height(of: level, in: plot)))
                }
            case .vectorscope:
                let color = ScopeColors.place(Double(mark.red) / 255, Double(mark.green) / 255, Double(mark.blue) / 255)
                let place = layout.place(color, reach: ScopeColors.reach / Double(max(1, zoom)))
                ring(place.point, faint: !place.isInside)
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// The vectorscope's enlargement: once, twice and four times, one after another.
struct ScopeZoomButton: View {
    let zoom: Int
    let choose: (Int) -> Void

    var body: some View {
        Button { choose(zoom >= 4 ? 1 : zoom * 2) } label: {
            Text(verbatim: "\(zoom)×").font(.system(size: 11, weight: .medium).monospacedDigit())
                .frame(width: 28, height: 18)
                .background(.primary.opacity(zoom > 1 ? 0.16 : 0.08), in: RoundedRectangle(cornerRadius: 4, style: .continuous))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(6)
        .help("Enlarge the vectorscope, for quiet colors such as skin: twice, four times, then as it was.")
        .accessibilityLabel("Vectorscope zoom")
        .accessibilityValue("\(zoom)×")
    }
}

/// What of the picture a scope counts: named, and with a dot after it, when that isn't all of it.
struct ScopeRegionMenu: View {
    let region: ScopeRegion
    /// Skin is being looked for.
    let isFinding: Bool
    /// By its sign alone, where there is no room for the name.
    var isCompact = false
    let has: (ScopeRegion) -> Bool
    let choose: (ScopeRegion) -> Void

    var body: some View {
        Menu {
            ForEach(ScopeRegion.allCases, id: \.self) { other in
                Toggle(other.title, isOn: Binding(get: { region == other }, set: { _ in choose(other) })).disabled(!has(other))
            }
        } label: {
            ScopeMenuLabel {
                Group { if region == .whole || isCompact { Image(systemName: region.symbol) } else { Text(name) } }
                    .font(PanelText.row).foregroundStyle(CompositorAppearance.ink.opacity(region == .whole ? 0.72 : 0.92))
                if region != .whole { Circle().fill(Studio.mark).frame(width: 5, height: 5) }
            }
        }
        .scopeMenu().nativeMenuToggles()
        .help((isCompact && region != .whole ? name + "\n" : "") + String(localized: "What the scope counts: the whole picture, or only the skin, the selection or the layer’s mask."))
        .accessibilityLabel("Counted part of the picture")
        .accessibilityValue(name)
    }

    private var name: String { isFinding && region == .skin ? String(localized: "Finding Skin…") : region.title }
}

extension CameraRawScopeMode {
    var title: String { rawValue.localized }
    /// How to read it.
    var help: String {
        switch self {
        case .histogram: String(localized: "How much of the picture has each tone, from black on the left to white on the right.")
        case .waveform: String(localized: "Brightness across the picture: each column shows the tones found there, white at the top.")
        case .parade: String(localized: "Red, green and blue across the picture, side by side: where a gray is neutral, the three stand at the same height.")
        case .vectorscope: String(localized: "Hue around the circle, stronger colors farther out; a neutral picture stays in the middle. Skin of any depth mostly lies along the line up to the left.")
        }
    }
    /// How high the graph is in Camera Raw's panel.
    var height: CGFloat {
        switch self {
        case .histogram: 82
        case .waveform, .parade: 160
        case .vectorscope: 240
        }
    }
}
extension ScopeRegion {
    var title: String { rawValue.localized }
    var symbol: String {
        switch self {
        case .whole: "viewfinder"
        case .skin: "face.smiling"
        case .selection: "square.dashed"
        case .mask: "circle.lefthalf.filled"
        }
    }
}

nonisolated extension ScopeWaves {
    /// One channel's (0…3), in one color.
    func image(_ channel: Int, color: [Float]) -> CGImage? {
        ScopeImage.make(width: columns, height: Self.levels) { scope_paint_wave(cells, full, Int32(columns), Int32(channel), gain, color, $0) }
    }
}
nonisolated extension ScopeColors {
    /// Each in the color it stands for, or all in `only`.
    func image(brightness: Float, only: [Float]? = nil) -> CGImage? {
        ScopeImage.make(width: Self.side, height: Self.side) { pixels in
            if let only { scope_paint_colors(cells, total, reach, Int32(Self.side), brightness, only, pixels) }
            else { scope_paint_colors(cells, total, reach, Int32(Self.side), brightness, nil, pixels) }
        }
    }
}
nonisolated private enum ScopeImage {
    static func make(width: Int, height: Int, _ paint: (UnsafeMutablePointer<UInt8>) -> Void) -> CGImage? {
        guard let context = try? BrushRaster.context(width: width, height: height, mask: false), context.bytesPerRow == width * 4,
              let data = context.data else { return nil }
        paint(data.assumingMemoryBound(to: UInt8.self))
        return context.makeImage()
    }
}
