import SwiftUI

/// The scopes' histogram, drawn as light: red, green and blue each a soft fill, brighter where they lie over one another, to
/// gray where all three do.
extension ToneGraph {
    /// Each with a fine line along its top in its own color.
    static func rgbFills(_ context: GraphicsContext, red: [Double], green: [Double], blue: [Double], peak: Double, in plot: CGRect, palette: Palette) {
        let channels = [(blue, 3), (green, 2), (red, 1)].map { bins, index in (bins: bins, line: histogramTop(bins, peak: peak, in: plot), color: palette.fill(index)) }
        // Added up on their own first, or the well's gray would count as well. In Light they take light away instead.
        context.drawLayer { context in
            context.blendMode = palette.light ? .multiply : .plusLighter
            for channel in channels {
                var area = channel.line
                area.addLine(to: CGPoint(x: plot.maxX, y: plot.maxY)); area.addLine(to: CGPoint(x: plot.minX, y: plot.maxY))
                area.closeSubpath()
                context.fill(area, with: .color(channel.color))
            }
            for channel in channels { context.stroke(channel.line, with: .color(channel.color), style: StrokeStyle(lineWidth: 1, lineJoin: .round)) }
        }
    }

    /// Along the tops of a histogram's bins, from one side of the plot to the other.
    private static func histogramTop(_ bins: [Double], peak: Double, in plot: CGRect) -> Path {
        let heights = heights(resampled(bins, columns: max(1, Int(plot.width.rounded()))), peak: peak)
        guard let first = heights.first, let last = heights.last else { return Path() }
        var path = Path()
        path.move(to: CGPoint(x: plot.minX, y: plot.maxY - first * plot.height))
        for (index, height) in heights.enumerated() {
            path.addLine(to: CGPoint(x: plot.minX + (CGFloat(index) + 0.5) / CGFloat(heights.count) * plot.width, y: plot.maxY - height * plot.height))
        }
        path.addLine(to: CGPoint(x: plot.maxX, y: plot.maxY - last * plot.height))
        return path
    }
}

extension ToneGraph.Palette {
    /// What a channel adds to the scopes' histogram: a third of a gray, so that all three make one. In Light, what it leaves.
    func fill(_ index: Int) -> Color {
        switch index {
        case 1: light ? Color(red: 0.95, green: 0.72, blue: 0.70) : Color(red: 0.36, green: 0.105, blue: 0.095)
        case 2: light ? Color(red: 0.72, green: 0.90, blue: 0.74) : Color(red: 0.095, green: 0.285, blue: 0.115)
        default: light ? Color(red: 0.72, green: 0.80, blue: 0.97) : Color(red: 0.095, green: 0.16, blue: 0.34)
        }
    }
    /// Red's, green's and blue's letters before their numbers.
    func letter(_ index: Int) -> Color {
        switch index {
        case 1: light ? Color(red: 0.70, green: 0.27, blue: 0.24) : Color(red: 0.85, green: 0.47, blue: 0.44)
        case 2: light ? Color(red: 0.18, green: 0.48, blue: 0.25) : Color(red: 0.48, green: 0.72, blue: 0.52)
        default: light ? Color(red: 0.23, green: 0.40, blue: 0.70) : Color(red: 0.50, green: 0.64, blue: 0.88)
        }
    }
}

/// A scope's head: a menu by its name or sign alone, a small chevron after it and no button round it.
struct ScopeMenuLabel<Name: View>: View {
    @ViewBuilder let name: Name
    var body: some View {
        HStack(spacing: 5) {
            name
            Image(systemName: "chevron.down").font(.system(size: 8, weight: .semibold)).foregroundStyle(CompositorAppearance.secondaryText).accessibilityHidden(true)
        }
        .frame(height: 22).contentShape(Rectangle())
    }
}

extension View {
    /// The well a scope is drawn in: in Dark it stands out from the panel by itself, in Light a line does that.
    func scopeWell(_ palette: ToneGraph.Palette) -> some View {
        let shape = RoundedRectangle(cornerRadius: ToneGraph.cornerRadius, style: .continuous)
        return background(palette.well, in: shape).clipShape(shape)
            .overlay { if palette.light { shape.strokeBorder(palette.rim, lineWidth: 1).allowsHitTesting(false) } }
    }

    func scopeMenu() -> some View { menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize() }
}

/// Red, green and blue under the pointer, each number in a place of its own, so the row keeps its shape as they change.
struct ScopeReadout: View {
    let red: Int?, green: Int?, blue: Int?
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let palette = ToneGraph.Palette(light: colorScheme == .light)
        HStack(spacing: 9) {
            ForEach(1...3, id: \.self) { index in
                let value = [red, green, blue][index - 1]
                HStack(spacing: 4) {
                    Text(verbatim: ["R", "G", "B"][index - 1]).font(PanelText.note.weight(.semibold)).foregroundStyle(palette.letter(index))
                    Text(verbatim: value.map(String.init) ?? "–").font(PanelText.note.monospacedDigit())
                        .foregroundStyle(value == nil ? CompositorAppearance.secondaryText : CompositorAppearance.rowText)
                        .frame(width: 22, alignment: value == nil ? .center : .trailing)
                }
            }
        }
        .fixedSize()
        .accessibilityElement(children: .combine)
    }
}
