import SwiftUI

struct LassoControls: View {
    @Bindable var session: EditorSession

    var body: some View {
        StudioOptionsBar(session.tool == .marquee ? "Marquee" : session.tool == .wand ? "Magic" : "Lasso", session: session) { options } buttons: {
            if session.selection != nil {
                Button("Deselect") { session.deselect() }.disabled(!session.canEditSelection).padding(.leading, StudioOption.gap)
            }
        }
        .toolHeaderBar().releasesFocusOnCommit(session)
        .disabled(session.showsBusy || !session.hasDocument)
    }

    @StudioOptions var options: [StudioOption] {
        if session.tool == .marquee {
            StudioOption("kind", "Shape", rank: 90) {
                CompositorSegmentedPicker("Shape", selection: Binding(get: { session.marqueeKind }, set: { kind in
                    session.cancelLasso()
                    session.marqueeKind = kind
                }),
                                         options: LassoKind.marqueeChoices) {
                    Text($0.rawValue.localized)
                }.fixedSize()
                .help("Press M to switch between Rectangle and Ellipse")
            }
        }
        if session.tool == .wand {
            StudioOption("kind", "Mode", rank: 90) {
                CompositorSegmentedPicker("Mode", selection: Binding(get: { session.wandMode }, set: { mode in
                    session.cancelLasso()
                    session.wandMode = mode
                }),
                                         options: WandMode.allCases) {
                    Text($0.rawValue.localized)
                }.fixedSize()
                .help("Press Tab to switch between Wand and Object")
            }
        }
        if session.tool == .lasso {
            StudioOption("kind", "Lasso", rank: 90) {
                CompositorSegmentedPicker("Lasso", selection: Binding(get: { session.lassoKind }, set: { kind in
                    session.cancelLasso()
                    session.lassoKind = kind
                }),
                                         options: LassoKind.lassoChoices) {
                    Text($0.rawValue.localized)
                }.fixedSize()
                .help("Press L to switch between Freehand and Polygonal")
            }
        }
        // Shows held Shift/Option (or an outline's mode) live; clicking sets the choice.
        StudioOption("mode", "Selection", rank: 100) {
            CompositorSegmentedPicker("Mode", selection: Binding(get: { session.displayedSelectionMode },
                                              set: { session.selectionModeChoice = $0 }),
                                     options: SelectionMode.allCases) {
                Text($0.rawValue.localized)
            }.fixedSize()
                                              .help("Hold Shift to add or Option to subtract for one outline")
        }
        if session.tool == .wand, session.wandMode == .wand { wandOptions }
        if session.tool == .wand, session.wandMode == .object { objectSelectionOptions }
        // Rectangles snap to whole pixels, so smoothing doesn't apply (as in Photoshop); ellipses curve.
        if session.tool == .lasso || session.tool == .wand || (session.tool == .marquee && session.marqueeKind == .ellipse) {
            StudioOption("antialias", rank: 30) {
                Toggle("Anti-alias", isOn: $session.selectionAntialiased)
                    .help(session.tool == .wand && session.wandMode == .object ? "Smooth the detected object outline; turn off for the raw pixel mask" : "Smooth selection edges; turn off for hard pixel edges")
            }
        }
        modifyOption
        if session.selection?.isEmpty == true { .remark("empty", rank: 95, "Empty selection") }
    }

    /// Tolerance, sample size, which pixels to read, and whether matches must connect.
    @StudioOptions private var wandOptions: [StudioOption] {
        StudioOption("tolerance", rank: 95, naming: .inside) {
            Text("Tolerance").scrubbable(sensitivity: 1, value: $session.wandSettings.tolerance, range: 0...255)
        } content: {
            StudioBarField(24) {
                TextField("Tolerance", value: Binding(get: { session.wandSettings.tolerance },
                                                      set: { session.wandSettings.tolerance = min(255, max(0, $0)) }),
                          format: .number)
                    .arrowSteps(value: { Double(session.wandSettings.tolerance) },
                                change: { session.wandSettings.tolerance = Int(min(255, max(0, $0.rounded()))) })
            }
            .help("How far each color channel (0–255) can differ from the clicked color and still be selected")
        }
        StudioOption("sampleSize", "Sample Size", rank: 50) {
            StudioBarMenu(title: "Sample Size", shows: session.wandSettings.sampleSize.title, selection: $session.wandSettings.sampleSize) {
                ForEach(WandSampleSize.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            .help("Match the clicked pixel, or the average of the pixels around it")
        }
        StudioOption("sample", "Sample", rank: 70) {
            CompositorSegmentedPicker("Sample", selection: $session.wandSettings.sampleAllLayers,
                                     options: [false, true]) {
                $0 ? Text("All Layers") : Text("This Layer")
            }.fixedSize()
            .help("Read colors from the active layer only, or from every visible layer as shown")
        }
        StudioOption("contiguous", rank: 80) {
            Toggle("Contiguous", isOn: $session.wandSettings.contiguous)
                .help("Select only similar pixels connected to the one you click; off selects them everywhere")
        }
    }

    @StudioOptions private var objectSelectionOptions: [StudioOption] {
        StudioOption("sample", "Sample", rank: 70) {
            CompositorSegmentedPicker("Sample", selection: $session.objectSelectionSettings.sampleAllLayers,
                                     options: [false, true]) {
                $0 ? Text("All Layers") : Text("This Layer")
            }.fixedSize()
            .help("Analyze the active layer only, or every visible layer as shown")
        }
        StudioOption("edge", rank: 95, naming: .inside) {
            Text("Edge").scrubbable(sensitivity: 1, value: $session.objectSelectionSettings.edgeOffset, range: -10...10)
        } content: {
            StudioBarField(24) {
                TextField("Edge", value: Binding(get: { session.objectSelectionSettings.edgeOffset },
                                                 set: { session.objectSelectionSettings.edgeOffset = min(10, max(-10, $0)) }),
                          format: .number)
                    .arrowSteps(value: { Double(session.objectSelectionSettings.edgeOffset) },
                                change: { session.objectSelectionSettings.edgeOffset = Int(min(10, max(-10, $0.rounded()))) })
            }
            .help("Positive values tighten the detected mask inward; negative values expand it outward")
        }
    }

    /// Expand, Contract and Feather, sharing one pixel amount (1–500, default 5); all disabled without a selection.
    private var modifyOption: StudioOption {
        StudioOption("modify", rank: 60, naming: .inside) {
            Text("Size").scrubbable(sensitivity: 1, value: $session.selectionModifyAmount, range: 1...500)
        } content: {
            HStack(spacing: 8) {
                StudioBarField(38, unit: "px") {
                    TextField("Size", value: Binding(get: { session.selectionModifyAmount },
                                                     set: { session.selectionModifyAmount = min(500, max(1, $0)) }),
                              format: .number)
                        .arrowSteps(value: { Double(session.selectionModifyAmount) },
                                    change: { session.selectionModifyAmount = Int(min(500, max(1, $0.rounded()))) })
                }
                ToolHeaderPill {
                    ForEach(EditorSession.SelectionAmountOperation.allCases, id: \.self) { operation in
                        Button {
                            session.modifySelection(operation, by: session.selectionModifyAmount)
                        } label: {
                            SelectionModifyIcon(operation: operation).frame(width: 14, height: 14)
                        }
                        .accessibilityLabel(operation.rawValue.localized)
                        .help(Self.modifyHelp(operation))
                    }
                }
            }
            .help("How many pixels to expand, contract or feather the selection by")
            .disabled(!session.canModifySelection)
        }
    }

    private static func modifyHelp(_ operation: EditorSession.SelectionAmountOperation) -> String {
        switch operation {
        case .expand: String(localized: "Expand the selection by this many pixels")
        case .contract: String(localized: "Contract the selection by this many pixels")
        case .feather: String(localized: "Feather the selection by this many pixels")
        }
    }
}

/// Header icons for changing a selection. Expand is a small outline with arrows pointing out, Contract a large
/// one with arrows pointing in, and Feather a solid square whose edge fades away.
struct SelectionModifyIcon: View {
    let operation: EditorSession.SelectionAmountOperation

    var body: some View {
        Canvas { context, size in
            let unit = size.width / 18
            func point(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x * unit, y: y * unit) }
            func square(_ inset: CGFloat) -> CGRect {
                CGRect(x: inset * unit, y: inset * unit, width: (18 - inset * 2) * unit, height: (18 - inset * 2) * unit)
            }
            func stroke(_ points: [CGPoint]) {
                var path = Path()
                path.addLines(points)
                context.stroke(path, with: .foreground, style: StrokeStyle(lineWidth: 1.4 * unit, lineCap: .round, lineJoin: .round))
            }
            /// Mirrors a top-left corner's points to all four corners.
            func corners(_ draw: ((CGFloat, CGFloat) -> CGPoint) -> Void) {
                for (flipX, flipY) in [(false, false), (true, false), (false, true), (true, true)] {
                    draw { x, y in point(flipX ? 18 - x : x, flipY ? 18 - y : y) }
                }
            }
            switch operation {
            case .expand:
                context.stroke(Path(square(6.2)), with: .foreground,
                               style: StrokeStyle(lineWidth: 1.3 * unit, dash: [1.6 * unit, 1.2 * unit]))
                corners { at in
                    stroke([at(4.3, 4.3), at(1.6, 1.6)])
                    stroke([at(1.6, 4.3), at(1.6, 1.6), at(4.3, 1.6)])
                }
            case .contract:
                context.stroke(Path(square(1.4)), with: .foreground,
                               style: StrokeStyle(lineWidth: 1.3 * unit, dash: [1.8 * unit, 1.4 * unit]))
                corners { at in
                    stroke([at(4.3, 4.3), at(7.2, 7.2)])
                    stroke([at(7.2, 4.8), at(7.2, 7.2), at(4.8, 7.2)])
                }
            case .feather:
                context.fill(Path(roundedRect: square(6), cornerRadius: 1 * unit), with: .foreground)
                var middle = context
                middle.opacity = 0.6
                middle.stroke(Path(roundedRect: square(3.8), cornerRadius: 2 * unit), with: .foreground, lineWidth: 1.3 * unit)
                var outer = context
                outer.opacity = 0.28
                outer.stroke(Path(roundedRect: square(1.4), cornerRadius: 3.4 * unit), with: .foreground, lineWidth: 1.2 * unit)
            }
        }
        .accessibilityHidden(true)
    }
}

/// Tool-rail icon for the Polygonal Lasso: the lasso's loop and rope drawn as straight segments, in the
/// line weight of the SF Symbols beside it.
struct PolygonalLassoToolIcon: View {
    var body: some View {
        Canvas { context, size in
            let unit = size.width / 18
            func point(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x * unit, y: y * unit) }
            // Laid out like the SF Symbol lasso: a wide loop, a knot below its right side, a short rope.
            var loop = Path()
            loop.addLines([point(1.2, 7.0), point(4.0, 2.4), point(11.8, 1.8), point(16.8, 5.2), point(15.6, 10.4), point(7.0, 11.6)])
            loop.closeSubpath()
            var knot = Path()
            knot.addLines([point(8.9, 10.9), point(13.3, 10.5), point(11.6, 14.5)])
            knot.closeSubpath()
            var rope = Path()
            rope.addLines([point(11.6, 14.5), point(12.9, 17.3)])
            let style = StrokeStyle(lineWidth: 1.4 * unit, lineCap: .round, lineJoin: .round)
            for part in [loop, knot, rope] { context.stroke(part, with: .foreground, style: style) }
        }
        .accessibilityHidden(true)
    }
}

/// Selection modifiers share the filter panels' floating window and control layout.
struct SelectionAmountSheet: View {
    let session: EditorSession
    let operation: EditorSession.SelectionAmountOperation
    @State private var input: String
    @FocusState private var focused: Bool
    @State private var stepper = ArrowStepper()

    init(session: EditorSession, operation: EditorSession.SelectionAmountOperation) {
        self.session = session
        self.operation = operation
        // The shared amount can be more than Feather accepts.
        _input = State(initialValue: String(min(session.selectionModifyAmount, operation == .feather ? 250 : 500)))
    }

    private var maximum: Int { operation == .feather ? 250 : 500 }
    private var amount: Int? {
        guard let value = Int(input.trimmingCharacters(in: .whitespacesAndNewlines)),
              (1...maximum).contains(value) else { return nil }
        return value
    }

    var body: some View {
        PanelRows {
            HStack(spacing: 10) {
                Text("Amount").panelRowName()
                    .scrubbable(sensitivity: 1,
                                value: Binding<Int>(get: { amount ?? 1 }, set: { input = String($0) }),
                                range: 1...maximum)
                AppSlider(value: Binding(get: { Double(amount ?? 1) },
                                      set: { input = String(Int($0.rounded())) }),
                       in: 1...Double(maximum))
                    .accessibilityLabel("Amount")
                TextField("Amount", text: $input)
                    .sliderField("px").focused($focused)
                    .arrowSteps(editing: focused, stepper: stepper, value: { Double(amount ?? 1) },
                                change: { input = String(min(maximum, max(1, Int($0.rounded())))) })
            }
            PanelFooter {
                Text("Enter a whole number from 1 to \(maximum) px.").noteStyle().opacity(amount == nil ? 1 : 0)
            } buttons: {
                Button { session.selectionAmountOperation = nil } label: { Text("Cancel").footerTitle() }
                    .configuredNativeShortcut(.escape)
                Button {
                    if let amount { session.confirmSelectionAmount(amount) }
                } label: { Text("OK").footerTitle() }
                .configuredNativeShortcut(.return).buttonStyle(.studioPrimary)
                .disabled(amount == nil)
            }
            .rowGap()
        }
        .panelFrame(width: 380).fixedSize(horizontal: false, vertical: true)
        .onAppear { focused = true }
    }
}

struct ObjectSelectionToolIcon: View {
    var body: some View {
        Canvas { context, size in
            let unit = size.width / 18
            func point(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x * unit, y: y * unit) }
            let style = StrokeStyle(lineWidth: 1.6 * unit, lineCap: .round, lineJoin: .round)
            for corners in [
                [point(2, 6), point(2, 2), point(6, 2)],
                [point(12, 2), point(16, 2), point(16, 6)],
                [point(16, 12), point(16, 16), point(12, 16)],
                [point(6, 16), point(2, 16), point(2, 12)]
            ] {
                var corner = Path()
                corner.addLines(corners)
                context.stroke(corner, with: .foreground, style: style)
            }
            var cursor = Path()
            cursor.addLines([point(7, 5), point(7, 14), point(9.6, 11.7), point(11.3, 15.3),
                             point(13.2, 14.4), point(11.5, 10.9), point(14.5, 10.9)])
            cursor.closeSubpath()
            context.fill(cursor, with: .foreground)
        }
        .accessibilityHidden(true)
    }
}
