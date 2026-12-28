import SwiftUI
import UniformTypeIdentifiers

/// Export As's rows for the watermark: what is written or stamped. Its size, place and tiling are in a popover beside them,
/// so the preview they change stays in sight and the dialog stays short.
struct WatermarkRows: View {
    @Binding var watermark: ExportWatermark
    let session: EditorSession
    /// Says why a chosen file couldn't be used, in the dialog's own line for it.
    let report: (String?) -> Void
    @State private var placing = false

    var body: some View {
        GridRow {
            Text("Watermark").rowLabel().frame(minHeight: 25)
            HStack(spacing: 8) {
                CompositorSegmentedPicker("Watermark", selection: $watermark.kind, options: ExportWatermark.Kind.allCases) {
                    Text($0.rawValue.localized)
                }.fixedSize()
                    .help("A name or a logo drawn over the exported file. The document stays as it is.")
                switch watermark.kind {
                case .none: EmptyView()
                case .text:
                    TextField("© Your Name", text: $watermark.text).frame(width: 160)
                        .accessibilityLabel("Watermark Text")
                case .picture:
                    Text(watermark.picture?.name ?? String(localized: "No picture chosen")).foregroundStyle(.secondary)
                        .lineLimit(1).truncationMode(.middle).frame(maxWidth: 160, alignment: .leading)
                    Button("Choose…") { choose() }
                        .help("Choose a logo, best a PNG with a transparent background. A copy of it is kept, so presets go on working if the file is moved.")
                }
            }
        }
        if watermark.kind != .none {
            GridRow {
                Text(verbatim: "")
                HStack(spacing: 8) {
                    if watermark.kind == .text {
                        TypeFontPicker(fontName: $watermark.fontName).frame(width: 190).help("Font face, including bold and italic variants")
                        DialogColorSwatch(title: "Watermark Color", color: color, session: session).help("The watermark’s color")
                    }
                    Button("Size and Position…") { placing.toggle() }
                        .popover(isPresented: $placing, arrowEdge: .trailing) { WatermarkPlacing(watermark: $watermark) }
                }
            }
        }
    }

    private var color: Binding<PaletteColor> {
        Binding(get: { PaletteColor(red: watermark.red, green: watermark.green, blue: watermark.blue) },
                set: { watermark.red = $0.red; watermark.green = $0.green; watermark.blue = $0.blue })
    }

    private func choose() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.png, .image]
        panel.message = String(localized: "Choose a logo, best a PNG with a transparent background.")
        panel.prompt = String(localized: "Choose")
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do { watermark.picture = try WatermarkPicture.keep(url); report(nil) }
        catch { report(error.localizedDescription) }
    }
}

/// How large the watermark is, how strong, and where it goes: one mark in one of nine places, or many over all of it.
struct WatermarkPlacing: View {
    @Binding var watermark: ExportWatermark
    private let names = [String(localized: "Top left"), String(localized: "Top center"), String(localized: "Top right"),
                         String(localized: "Middle left"), String(localized: "Center"), String(localized: "Middle right"),
                         String(localized: "Bottom left"), String(localized: "Bottom center"), String(localized: "Bottom right")]

    var body: some View {
        Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 12, verticalSpacing: 6) {
            share("Size", $watermark.size, ExportWatermark.sizes)
                .help("The watermark’s longer side, measured against the picture’s shorter side, so it looks the same on pictures of any size")
            share("Opacity", $watermark.opacity, 0.05...1)
            GridRow {
                Text("Arrange").rowLabel().frame(minHeight: 25)
                CompositorSegmentedPicker("Arrange", selection: $watermark.tiles, options: [false, true]) {
                    $0 ? Text("Tiled") : Text("Single")
                }.fixedSize()
            }
            if watermark.tiles {
                slider("Angle", $watermark.angle, ExportWatermark.angles, step: 1) { "\(Int($0.rounded()))°" }
                share("Spacing", $watermark.spacing, ExportWatermark.spacings)
            } else {
                GridRow {
                    Text("Position").rowLabel().frame(minHeight: 25)
                    Grid(horizontalSpacing: 3, verticalSpacing: 3) {
                        ForEach(0..<3) { row in
                            GridRow {
                                ForEach(0..<3) { column in place(row * 3 + column) }
                            }
                        }
                    }
                }
                share("Margin", $watermark.margin, ExportWatermark.margins)
            }
        }
        .padding(16).frame(width: 320)
    }

    private func place(_ index: Int) -> some View {
        let chosen = index == watermark.position
        return Button { watermark.position = index } label: {
            Image(systemName: chosen ? "circle.fill" : "circle").frame(width: 18, height: 18)
        }
        .buttonStyle(StudioButtonStyle(on: chosen))
        .help(names[index]).accessibilityLabel(names[index])
        .accessibilityValue(chosen ? "Selected" : "")
    }

    private func share(_ title: LocalizedStringKey, _ value: Binding<Double>, _ range: ClosedRange<Double>) -> some View {
        slider(title, value, range, step: 0.01) { "\(Int(($0 * 100).rounded()))%" }
    }
    private func slider(_ title: LocalizedStringKey, _ value: Binding<Double>, _ range: ClosedRange<Double>, step: Double,
                        shown: @escaping (Double) -> String) -> some View {
        GridRow {
            Text(title).rowLabel().frame(minHeight: 25)
            HStack {
                AppSlider(value: value, in: range, step: step).accessibilityLabel(Text(title))
                Text(shown(value.wrappedValue)).font(PanelText.row.monospacedDigit()).frame(width: 42, alignment: .trailing)
            }
        }
    }
}
