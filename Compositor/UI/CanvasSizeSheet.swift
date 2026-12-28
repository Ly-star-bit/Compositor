import SwiftUI

extension CanvasUnit {
    /// What stands after the number in a size's field.
    var short: String {
        switch self {
        case .pixels: "px"
        case .percent: "%"
        case .inches: String(localized: "in")
        case .centimeters: String(localized: "cm")
        }
    }
}

/// A size in its field, 1800 as elsewhere, taking 1,800 as well: a number format without grouping stops reading at the comma.
nonisolated struct SizeFormat: ParseableFormatStyle {
    var decimals = 3
    func format(_ value: Double) -> String { value.formatted(.number.grouping(.never).precision(.fractionLength(0...decimals))) }
    var parseStrategy: FloatingPointParseStrategy<FloatingPointFormatStyle<Double>> { FloatingPointFormatStyle<Double>.number.parseStrategy }
}

struct CanvasSizeSheet: View {
    let foreground: PaletteColor
    let background: PaletteColor
    let session: EditorSession
    let finish: (CanvasSizeOptions?) -> Void
    @State private var draft: CanvasSizeDraft
    @State private var anchor = 4
    @State private var extensionChoice = "Transparent"
    @State private var customColor = PaletteColor.white
    private let anchorNames = [String(localized: "Top left"), String(localized: "Top center"), String(localized: "Top right"),
                               String(localized: "Middle left"), String(localized: "Center"), String(localized: "Middle right"),
                               String(localized: "Bottom left"), String(localized: "Bottom center"), String(localized: "Bottom right")]

    init(document: CanvasDocument, session: EditorSession, finish: @escaping (CanvasSizeOptions?) -> Void) {
        self.foreground = session.foregroundColor
        self.background = session.backgroundColor
        self.session = session
        self.finish = finish
        _draft = State(initialValue: CanvasSizeDraft(width: document.width, height: document.height, resolution: document.resolution))
    }

    private func dimension(_ widthAxis: Bool) -> Binding<Double> {
        Binding(get: { draft.displayed(widthAxis: widthAxis) }, set: { draft.set($0, widthAxis: widthAxis) })
    }
    /// Up or Down in a side's field, kept within what dragging its label reaches.
    private func stepDimension(_ widthAxis: Bool, to value: Double) {
        let range = scrubRange(widthAxis)
        dimension(widthAxis).wrappedValue = min(range.upperBound, max(range.lowerBound, value))
    }
    private func scrubRange(_ widthAxis: Bool) -> ClosedRange<Double> {
        let original = Double(widthAxis ? draft.originalWidth : draft.originalHeight)
        let other = Double(widthAxis ? draft.originalHeight : draft.originalWidth)
        let lower = draft.locked ? max(1, original / other) : 1.0
        let upper = draft.locked ? min(30_000, 30_000 * original / other) : 30_000.0
        func displayed(_ pixels: Double) -> Double {
            let difference = pixels - (draft.relative ? original : 0)
            switch draft.unit {
            case .pixels: return difference
            case .percent: return difference / original * 100
            case .inches: return difference / draft.resolution
            case .centimeters: return difference / draft.resolution * 2.54
            }
        }
        return displayed(lower)...displayed(upper)
    }
    private func scrubSensitivity(_ widthAxis: Bool) -> Double {
        switch draft.unit {
        case .pixels: return 1
        case .percent: return 100 / Double(widthAxis ? draft.originalWidth : draft.originalHeight)
        case .inches: return 1 / draft.resolution
        case .centimeters: return 2.54 / draft.resolution
        }
    }
    private func bytes(_ width: Int, _ height: Int) -> String {
        ByteCountFormatter.string(fromByteCount: Int64(width) * Int64(height) * 4, countStyle: .memory)
    }
    private var fill: CanvasExtensionColor? {
        let color: NSColor
        switch extensionChoice {
        case "Transparent": return nil
        case "Black": color = .black
        case "Foreground": color = foreground.nsColor
        case "White": color = .white
        case "Background": color = background.nsColor
        default: color = customColor.nsColor
        }
        guard let rgb = color.usingColorSpace(.sRGB) else { return nil }
        return CanvasExtensionColor(red: rgb.redComponent, green: rgb.greenComponent, blue: rgb.blueComponent)
    }

    var body: some View { sheet.roundedControls().panelSurface().toggleStyle(.checkbox) }
    @ViewBuilder private var sheet: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Canvas Size").font(PanelText.heading)
                Text(String(localized: "Current: \(draft.originalWidth) × \(draft.originalHeight) pixels") + " · "
                     + String(localized: "\(bytes(draft.originalWidth, draft.originalHeight)) uncompressed RGBA canvas"))
                    .noteStyle()
            }
            HStack(spacing: 10) {
                Text("Units").rowLabel(.body).frame(width: 75, alignment: .leading)
                Picker("Units", selection: $draft.unit) {
                    ForEach(CanvasUnit.allCases, id: \.self) { Text($0.rawValue.localized).tag($0) }
                }.labelsHidden().fixedSize()
            }
            HStack(spacing: 10) {
                Text("Width").rowLabel(.body).frame(width: 75, alignment: .leading)
                    .scrubbable(sensitivity: scrubSensitivity(true), value: dimension(true), range: scrubRange(true), step: 1)
                TextField("Width", value: dimension(true), format: SizeFormat())
                    .frame(width: 140).unitSuffix(draft.unit.short)
                    .arrowSteps(value: { dimension(true).wrappedValue }, change: { stepDimension(true, to: $0) })
            }
            HStack(spacing: 10) {
                Text("Height").rowLabel(.body).frame(width: 75, alignment: .leading)
                    .scrubbable(sensitivity: scrubSensitivity(false), value: dimension(false), range: scrubRange(false), step: 1)
                TextField("Height", value: dimension(false), format: SizeFormat())
                    .frame(width: 140).unitSuffix(draft.unit.short)
                    .arrowSteps(value: { dimension(false).wrappedValue }, change: { stepDimension(false, to: $0) })
            }
            VStack(alignment: .leading, spacing: 8) {
                Toggle("Relative to current dimensions", isOn: $draft.relative)
                Toggle("Lock original aspect ratio", isOn: $draft.locked)
                    .onChange(of: draft.locked) { _, locked in
                        if locked { draft.set(draft.displayed(widthAxis: true), widthAxis: true) }
                    }
            }.padding(.leading, 85)
            HStack(alignment: .top, spacing: 10) {
                Text("Anchor").rowLabel(.body).frame(width: 75, height: 26, alignment: .leading)
                Grid(horizontalSpacing: 3, verticalSpacing: 3) {
                    ForEach(0..<3) { row in
                        GridRow {
                            ForEach(0..<3) { column in
                                let index = row * 3 + column
                                Button { anchor = index } label: {
                                    Image(systemName: index == anchor ? "circle.fill" : "circle")
                                        .frame(width: 18, height: 18)
                                }
                                .tint(index == anchor ? Color.accentColor : nil)
                                .help(anchorNames[index]).accessibilityLabel(anchorNames[index])
                                .accessibilityValue(index == anchor ? "Selected" : "")
                            }
                        }
                    }
                }
                VStack(alignment: .leading, spacing: 4) {
                    Text(anchorNames[anchor]).font(PanelText.group)
                    Text("Keeps this point fixed. Artwork is not scaled; cropped content remains outside the canvas.").noteStyle()
                }.padding(.leading, 6).padding(.top, 5)
            }
            HStack(spacing: 10) {
                Text("Canvas extension").rowLabel(.body).fixedSize(horizontal: false, vertical: true).frame(width: 75, alignment: .leading)
                Picker("Canvas extension", selection: $extensionChoice) {
                    ForEach(["Transparent", "Foreground", "Background", "Black", "White", "Custom"], id: \.self) { Text($0.localized) }
                }.labelsHidden().fixedSize()
                if extensionChoice == "Custom" {
                    DialogColorSwatch(title: "Extension Color", color: $customColor, session: session)
                        .help("Color for the added canvas")
                }
            }
            if draft.valid {
                Text("New: \(Int(draft.width.rounded())) × \(Int(draft.height.rounded())) pixels · \(bytes(Int(draft.width.rounded()), Int(draft.height.rounded()))) uncompressed")
                    .noteStyle()
            } else {
                Text("Final dimensions must be 1–\(DocumentLimits.maxSide.formatted()) pixels per side.")
                    .font(PanelText.note).foregroundStyle(.orange)
            }
            PanelFooter {
                Button { DialogColorSwatch.closePicker(session); finish(nil) } label: { Text("Cancel").footerTitle() }.configuredNativeShortcut(.escape)
                Button {
                    guard draft.valid else { return }
                    DialogColorSwatch.closePicker(session)
                    finish(CanvasSizeOptions(width: Int(draft.width.rounded()), height: Int(draft.height.rounded()), anchor: anchor, fill: fill))
                } label: { Text("OK").footerTitle() }.configuredNativeShortcut(.return).buttonStyle(.borderedProminent)
                    .disabled(!draft.valid)
            }
        }.textFieldStyle(.compositor).padding(24).frame(width: 430)
    }
}
