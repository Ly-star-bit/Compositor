import SwiftUI

struct CurvesControls: View {
    @Binding var settings: CurvesSettings
    @Binding var editor: CurveGraphEditor
    /// What the layer holds, per channel as Levels measures it (RGB, red, green, blue), to show behind the curve as
    /// Photoshop does; nil until measured.
    var histogram: [[Double]]? = nil
    @FocusState private var graphFocused: Bool
    @Environment(\.colorScheme) private var colorScheme
    private var palette: ToneGraph.Palette { ToneGraph.Palette(light: colorScheme == .light) }
    private var points: [CurvePoint] { settings.channels[settings.channel.index] }
    /// The untouched diagonal, from black to white.
    private static func isStraight(_ points: [CurvePoint]) -> Bool {
        points.count == 2 && points[0].x == 0 && points[0].y == 0 && points[1].x == 255 && points[1].y == 255
    }
    private func change(_ action: CurveChange) {
        let before = points
        if let after = action(&editor, before), after != before { settings.channels[settings.channel.index] = after }
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            // As in Levels: the channel over the graph, Reset across from it.
            HStack(spacing: 10) {
                Text("Channel").rowLabel(.body).frame(width: 60, alignment: .leading)
                Picker("Channel", selection: $settings.channel) {
                    ForEach(LevelsChannel.allCases, id: \.self) { Text($0.title).tag($0) }
                }.labelsHidden().fixedSize().onChange(of: settings.channel) { _, _ in editor.deselect() }
                Spacer()
                // On RGB, where the color channels show too, it resets them all; on a color channel, just that one.
                Button(settings.channel == .rgb ? "Reset all" : "Reset curve") {
                    let straight = [CurvePoint(x: 0, y: 0), CurvePoint(x: 255, y: 255)]
                    if settings.channel == .rgb {
                        for channel in settings.channels.indices { settings.channels[channel] = straight }
                    } else {
                        settings.channels[settings.channel.index] = straight
                    }
                    editor.deselect()
                }
            }
            // Ramps along the output and input axes, lined up with the plot, as in Photoshop: black to white, or on a
            // color channel from its opposite to itself.
            let ends = ToneGraph.rampEnds(channel: settings.channel.index)
            VStack(spacing: 4) {
                HStack(spacing: 4) {
                    ToneGraph.ramp(ends.0, ends.1, vertical: true).frame(width: 8)
                        .padding(.vertical, ToneGraph.inset)
                    graph.aspectRatio(1, contentMode: .fit)
                }
                .fixedSize(horizontal: false, vertical: true)
                ToneGraph.ramp(ends.0, ends.1, vertical: false).frame(height: 8)
                    .padding(.horizontal, ToneGraph.inset).padding(.leading, 12)
            }
            Text("Click to add a point. Drag to adjust, or off the graph to remove it.").noteStyle()
            CurvePointControls(editor: editor, points: points, change: change)
        }
    }

    private var graph: some View {
        Canvas { context, size in
            let plot = ToneGraph.plot(in: size)
            func position(_ p: CurvePoint) -> CGPoint { ToneGraph.location(of: CGPoint(x: p.x / 255, y: p.y / 255), in: plot) }
            let current = settings.channel.index
            if let bins = histogram?[current] {
                ToneGraph.histogramLine(context, ToneGraph.smoothed(bins), peak: LevelsHistogramDisplay.scale(for: bins), in: plot,
                                        color: palette.histogram)
            }
            ToneGraph.grid(context, in: plot, color: palette.grid)
            ToneGraph.baseline(context, in: plot, color: palette.baseline)
            func curve(_ channel: Int) -> Path {
                ToneGraph.curve((0...255).map { settings.value(Double($0), channel: channel) / 255 }, in: plot)
            }
            // On RGB, each color channel that's been changed shows behind it in its own color, as in Photoshop; a
            // channel left straight would only lie on the diagonal.
            if settings.channel == .rgb {
                for channel in 1...3 where !Self.isStraight(settings.channels[channel]) {
                    ToneGraph.strokeCurve(context, curve(channel), color: palette.channel(channel).opacity(0.85), width: 1.25)
                }
            }
            ToneGraph.strokeCurve(context, curve(current), color: palette.channel(current))
            let selected = editor.selected(in: points)
            for (i, point) in points.enumerated() {
                ToneGraph.point(context, at: position(point), color: palette.channel(current), selected: selected == i, palette: palette)
            }
        }
        .toneGraphWell(palette)
        .contentShape(Rectangle())
        .help("The gray line behind the curve is the layer's tones, measured as Levels measures them: on RGB, the mean of the three channels.")
        .overlay { GeometryReader { geometry in
            // The plot's own scale, as drawn: the well's margin reads as the ends.
            let plot = ToneGraph.plot(in: geometry.size)
            Color.clear.contentShape(Rectangle()).gesture(DragGesture(minimumDistance: 0).onChanged { event in
                graphFocused = true
                change { $0.drag(from: event.startLocation, to: event.location, in: plot, $1) }
            }.onEnded { _ in editor.release() })
        } }
        .curveKeys($graphFocused, change: change)
        .accessibilityElement()
        .accessibilityLabel("Curve, \(settings.channel.title)")
        .accessibilityValue(editor.spoken(points))
    }
}
