import SwiftUI

struct TransformInspector: View {
    @Bindable var session: EditorSession
    /// The controls the bar has no room for: sampling and the flips, behind one button.
    @State private var showingMore = false
    private var value: LayerTransform {
        session.transformEdit?.draft ?? session.activeLayer.map { session.editedTransform(for: $0) }
            ?? LayerTransform(origin: .zero, size: CGSize(width: 1, height: 1))
    }
    var body: some View {
        HStack(spacing: 12) {
          Text(session.transformTargetsMask ? "Transform Mask" : "Transform").font(ToolHeaderStyle.titleFont)
              .padding(.leading, 18)
          if session.transformEdit?.mesh != nil {
              let puppet = session.transformEdit?.mesh?.usesPuppet == true
              ToolHeaderPill(segmentWidth: 34) {
                  // With pins placed the grid's handles would no longer sit on the picture: Reset first, to go back to it.
                  Button { session.transformEdit?.mesh?.usesPuppet = false } label: { Image(systemName: "square.grid.3x3") }
                      .help("Mesh: drag the grid’s squares, its round handles and the picture itself").accessibilityLabel("Mesh")
                      .foregroundStyle(puppet ? Color.secondary : Color.accentColor)
                      .disabled(session.transformEdit?.mesh?.puppet.isEmpty == false)
                  Button { session.transformEdit?.mesh?.usesPuppet = true } label: { Image(systemName: "pin") }
                      .help("Puppet: place pins and drag them; the other pins hold their places").accessibilityLabel("Puppet")
                      .foregroundStyle(puppet ? Color.accentColor : Color.secondary)
                  Button {
                      var fresh = WarpMesh()
                      fresh.usesPuppet = puppet
                      session.transformEdit?.mesh = fresh
                  } label: {
                      Image(systemName: "arrow.counterclockwise")
                  }
                  .help("Reset Warp").accessibilityLabel("Reset Warp")
              }
              Text(puppet ? "Click to place pins where the picture should hold or move, then drag a pin. Option-click a pin to remove it."
                          : "Drag squares to move points, round handles to bend the lines through them, or the picture itself. Option-drag a handle to bend one side only; Option-click a square to pin or release it.")
                  .foregroundStyle(.secondary).lineLimit(2)
              Spacer(minLength: 0)
          } else {
          // Command flips Auto Select while it's held, and the box shows it flipped (see HeldModifiers).
          Toggle("Auto Select", isOn: Binding(get: { session.transformAutoSelect != held.contains(.command) },
                                              set: { session.transformAutoSelect = $0 != held.contains(.command) }))
              .help("Select layers by clicking the canvas. Hold Command to turn it the other way while you click.")
              .accessibilityIdentifier("transformAutoSelect")
              .padding(.trailing, 4)
          Toggle("Show Controls", isOn: $session.showsTransformControls)
              .help("Show the transform box and handles (⌘H). When hidden, drag anywhere to move the layer.")
              .padding(.trailing, 4)
          ScrollView(.horizontal) {
            // What belongs together is closer: the two halves of a place or a size, then the next.
            HStack(spacing: 12) {
            HStack(spacing: 8) {
                // X and Y are the reference point's place on the document, as Photoshop's options bar shows them.
                field("X", value: pivotPoint.x) { value, number in value.origin.x += number - value.point(pivot).x }.fixedSize()
                field("Y", value: pivotPoint.y) { value, number in value.origin.y += number - value.point(pivot).y }.fixedSize()
                    .padding(.trailing, 4)
                TransformValueField(layerID: session.activeLayerID, label: "W", suffix: "%", fieldWidth: Self.scaleField, value: percent(value.size.width, of: pixelSize.width), range: 0.1...30_000, finish: finish, returned: releaseFocus) { resize(toPercent: $0, width: true) }.fixedSize()
                TransformValueField(layerID: session.activeLayerID, label: "H", suffix: "%", fieldWidth: Self.scaleField, value: percent(value.size.height, of: pixelSize.height), range: 0.1...30_000, finish: finish, returned: releaseFocus) { resize(toPercent: $0, width: false) }.fixedSize()
                // Shift flips the lock while dragging a handle, and the button shows it flipped.
                Toggle(isOn: Binding(get: { session.locksTransformRatio != held.contains(.shift) },
                                     set: { session.locksTransformRatio = $0 != held.contains(.shift) })) { Image(systemName: "link") }
                    .toggleStyle(PillToggleStyle()).help("Lock aspect ratio. Hold Shift while dragging a handle to turn it the other way.")
                    .padding(.trailing, 4)
                TransformValueField(layerID: session.activeLayerID, label: "Scale", suffix: "%", fieldWidth: Self.scaleField, value: value.scalePercent(pixelSize: pixelSize), range: 0.1...30_000, finish: finish, returned: releaseFocus) { number in
                    change("Scale") { value in
                        guard number > 0 else { return }
                        let factor = number / max(0.0001, value.scalePercent(pixelSize: pixelSize))
                        value = value.scaled(width: factor, height: factor, about: pivot)
                    }
                }.fixedSize().help("Scale width and height together, about the reference point")
                    .padding(.trailing, 4)
                TransformValueField(layerID: session.activeLayerID, label: "°", symbol: "angle", suffix: "°", fieldWidth: Self.shortField, value: value.rotation, range: -360...360, finish: finish, returned: releaseFocus) { number in
                    // About the reference point, as a drag on the box turns it.
                    change("°") { value in value = value.rotated(by: number.truncatingRemainder(dividingBy: 360) - value.rotation, about: pivot) }
                }.fixedSize()

            // Numbers describe an ordinary transform; while distorted, the corners are the controls.
            }.disabled((!session.canTransform && session.transformEdit == nil) || session.transformEdit?.corners != nil)
            HStack(spacing: 8) {
                Divider().frame(height: 16).padding(.trailing, 4)
                // One word for both fields, as the bar is crowded: H leans the box sideways, V up and down.
                Text("Skew").rowLabel()
                TransformValueField(layerID: session.activeLayerID, label: "H", suffix: "°", fieldWidth: Self.shortField, value: session.transformEdit?.skew.x ?? 0, range: -89...89, finish: finish, returned: releaseFocus) { skew(horizontal: $0) }.fixedSize()
                    .help("Skew the box sideways by an angle, as Command-Shift dragging a side handle does")
                TransformValueField(layerID: session.activeLayerID, label: "V", suffix: "°", fieldWidth: Self.shortField, value: session.transformEdit?.skew.y ?? 0, range: -89...89, finish: finish, returned: releaseFocus) { skew(vertical: $0) }.fixedSize()
                    .help("Skew the box up and down by an angle, as Command-Shift dragging a side handle does")
                ReferencePointLocator(session: session).padding(.leading, 4)
            }.disabled(!session.canTransform && session.transformEdit == nil)
            // Sampling and the flips sit behind one button: the bar has to leave room for Warp at its end.
            Button { showingMore.toggle() } label: { Image(systemName: "ellipsis.circle") }
                .help("Sampling and flips")
                .accessibilityLabel("More transform options")
                .onChange(of: session.activeLayerID) { showingMore = false }
                .popover(isPresented: $showingMore, arrowEdge: .bottom) {
                    VStack(alignment: .leading, spacing: 10) {
                        Picker("Sampling", selection: Binding(get: { value.sampling }, set: { sampling in
                            // A pick is a step of its own each time.
                            change(nil) { $0.sampling = sampling }
                        })) {
                            ForEach(LayerSampling.allCases, id: \.self) { Text($0.rawValue.localized).tag($0) }
                        }
                        .frame(width: 170)
                        .disabled((!session.canTransform && session.transformEdit == nil) || session.transformEdit?.corners != nil)
                        HStack(spacing: 8) {
                            Text("Flip").rowLabel()
                            ToolHeaderPill(segmentWidth: 34) {
                                Button { flip(horizontal: true) } label: {
                                    Image(systemName: "arrow.left.and.right.righttriangle.left.righttriangle.right")
                                }
                                .help("Flip Horizontal").accessibilityLabel("Flip Horizontal")
                                Button { flip(horizontal: false) } label: {
                                    Image(systemName: "arrow.up.and.down.righttriangle.up.righttriangle.down")
                                }
                                .help("Flip Vertical").accessibilityLabel("Flip Vertical")
                            }
                        }
                        .disabled(!session.canTransform && session.transformEdit == nil)
                    }
                    .padding(12)
                }
            // Outside the group the numbers are disabled with, so a move in progress leaves it alone.
            AlignButton(session: session)
            ToolHeaderPill(segmentWidth: 34) {
                Button { releaseFocus(); session.beginWarp() } label: {
                    WarpIcon()
                }
                .help("Warp a single image layer, or the selected pixels, with a mesh")
                .accessibilityLabel("Warp")
                .accessibilityIdentifier("warpTransform")
            }
            .disabled(!session.canStartWarp)
            }
                .padding(.trailing, 18)
          }.scrollIndicators(.never)
          }
          // Only an edit that waits for them — typed values, ⌘T, a distortion — has anything to cancel or apply. A
          // handle drag applies itself on release, and ghosted buttons after it read as the pixels being resampled,
          // which they never are. Left in place unseen, so Escape and Return still reach a drag in progress.
          let pending = session.transformEdit?.persistent == true
          HStack(spacing: 8) {
              Button("Cancel") { session.cancelTransform() }.configuredNativeShortcut(.escape)
                  .disabled(session.transformEdit == nil)
              Button("Apply") { session.commitTransform(); releaseFocus() }.configuredNativeShortcut(.return)
                  .disabled(session.transformEdit == nil).accessibilityIdentifier("applyTransform")
          }
          // Unseen, they leave their room to the numbers.
          .fixedSize().frame(width: pending ? nil : 0, alignment: .trailing)
          .opacity(pending ? 1 : 0).allowsHitTesting(pending).accessibilityHidden(!pending)
          .animation(.easeOut(duration: 0.12), value: pending)
        }.padding(.trailing, 18).toolHeaderBar().releasesFocusOnCommit(session)
    }

    /// 100% scale: the layer's pixels (a blank layer's size before this edit, so typing doesn't compound).
    private var held: NSEvent.ModifierFlags { HeldModifiers.shared.flags }
    private var pixelSize: CGSize { session.transformPixelSize ?? session.activeLayer?.size ?? value.size }
    /// Room for three digits, a sign and a decimal for an angle (-12.5), four and a decimal for Scale (87.67 or 125.50),
    /// and five, a sign and a decimal for a place, which has no unit: 7.6 points a digit at the bar's 12-point text, 12
    /// for the field's padding, and the unit with 2 before it. No wider, so Warp at the bar's end stays in sight.
    static let shortField: CGFloat = 52
    static let scaleField: CGFloat = 64
    static let longField: CGFloat = 62

    private func field(_ label: String, value: CGFloat, range: ClosedRange<CGFloat> = -30_000...30_000,
                       set: @escaping (inout LayerTransform, CGFloat) -> Void) -> some View {
        TransformValueField(layerID: session.activeLayerID, label: label, fieldWidth: Self.longField, value: value, range: range, finish: finish, returned: releaseFocus) { number in change(label) { set(&$0, number) } }
    }
    /// A value typed, stepped or dragged shows on the canvas as it changes, and is applied without Cancel or Apply —
    /// a transform never resamples the layer's pixels, so there is nothing to confirm — as one undo step once the
    /// field is done with it (see `finish`), as a handle drag is when it's let go. An edit already waiting for Apply —
    /// ⌘T, a distortion, selected pixels being transformed — takes it as part of that edit.
    /// `field` names the field the value comes from: what it does until it is done with is one step of a transform
    /// already under way, however many keystrokes or drag steps it takes.
    private func change(_ field: String?, _ update: (inout LayerTransform) -> Void) {
        if session.transformEdit == nil {
            session.beginTransform(persistent: false)
            session.transformEdit?.fromFields = true
        } else if session.transformEdit?.fromFields != true {
            // Part of a transform already under way: one Undo takes back what this value did.
            session.recordTransformStep(field: field)
        }
        guard var value = session.transformEdit?.draft else { return }
        update(&value)
        session.previewTransform(value)
    }
    /// The reference point: what rotation, typed scale and flips turn about, in the box's unit coordinates.
    private var pivot: CGPoint { session.transformEdit?.pivot ?? CGPoint(x: 0.5, y: 0.5) }
    private var pivotPoint: CGPoint { value.point(pivot) }
    /// A side as a percentage of the pixels the layer places, as Photoshop's W and H show it.
    private func percent(_ side: CGFloat, of base: CGFloat) -> CGFloat { side / max(1, base) * 100 }
    /// A skew typed into the bar: part of the transform in progress, which it starts when there is none.
    private func skew(horizontal: CGFloat? = nil, vertical: CGFloat? = nil) {
        if session.transformEdit == nil { session.beginTransform(persistent: true) }
        session.skewTransform(horizontal: horizontal, vertical: vertical, field: horizontal != nil ? "Skew H" : "Skew V")
    }
    /// A flip from the bar: about the reference point, as part of the transform in progress — or a step of its own,
    /// applied at once, when there is none.
    private func flip(horizontal: Bool) {
        if session.transformEdit == nil {
            session.beginTransform(persistent: false)
            session.transformEdit?.fromFields = true
        }
        session.flipTransform(horizontal: horizontal)
        if session.transformEdit?.fromFields == true { session.commitTransform() }
    }
    /// Return in a field, or Apply: the canvas takes the keyboard back, so the field isn't left editing and the tool
    /// keys work again.
    private func releaseFocus() { session.canvasFocusRequest += 1 }
    /// A field done with its value — a drag on its label let go, or the field left (Return, Tab, a click elsewhere):
    /// what the fields changed is applied, one undo step.
    private func finish() {
        session.endTransformField()
        if session.transformEdit?.fromFields == true { session.commitTransform() }
    }
    /// W or H typed as a percentage of the pixels the layer places: that side is scaled about the reference point,
    /// and the other side with it while the ratio is locked.
    private func resize(toPercent percent: CGFloat, width: Bool) {
        change(width ? "W" : "H") { value in
            guard percent > 0 else { return }
            let side = width ? value.size.width : value.size.height
            let base = width ? pixelSize.width : pixelSize.height
            guard side > 0, base > 0 else { return }
            let factor = percent / 100 * base / side
            let locked = session.locksTransformRatio
            value = value.scaled(width: width || locked ? factor : 1, height: width ? (locked ? factor : 1) : factor, about: pivot)
        }
    }
}

/// The reference point's nine places, as Photoshop's options bar shows them: the square that is set is where
/// rotation, typed scale and flips turn about. A drag on the canvas can put it anywhere else.
private struct ReferencePointLocator: View {
    @Bindable var session: EditorSession
    var body: some View {
        let pivot = session.transformEdit?.pivot ?? CGPoint(x: 0.5, y: 0.5)
        VStack(spacing: 1) {
            ForEach(0..<3, id: \.self) { row in
                HStack(spacing: 1) {
                    ForEach(0..<3, id: \.self) { column in
                        let unit = CGPoint(x: CGFloat(column) / 2, y: CGFloat(row) / 2)
                        let isSet = abs(pivot.x - unit.x) < 0.01 && abs(pivot.y - unit.y) < 0.01
                        Button {
                            if session.transformEdit == nil { session.beginTransform(persistent: true) }
                            session.setTransformPivot(unit)
                        } label: {
                            Image(systemName: isSet ? "square.fill" : "square").font(.system(size: 7))
                        }
                        .buttonStyle(.borderless)
                        .accessibilityLabel("Reference point")
                    }
                }
            }
        }
        .help("Reference point: what rotation, typed scale and flips turn about")
        .accessibilityIdentifier("referencePointLocator")
    }
}

/// A switch drawn as the bar's pills are, its symbol in the accent color while it's on: on is how it usually is, and a
/// filled button was the loudest thing in the bar.
private struct PillToggleStyle: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        ToolHeaderPill(segmentWidth: 34) {
            Button { configuration.isOn.toggle() } label: {
                configuration.label.foregroundStyle(configuration.isOn ? Color.accentColor : Color.secondary)
            }
        }
        .accessibilityAddTraits(configuration.isOn ? .isSelected : [])
    }
}

struct TransformValueField: View {
    /// Whose value it is. The field outlives a change of layer (making the bar's controls again took most of the time
    /// selecting one did), so what's being typed for one layer is dropped when another is selected.
    var layerID: UUID? = nil
    let label: String
    /// Drawn in the label's place.
    var symbol: String? = nil
    var suffix: String? = nil
    /// The text box's own width, when it's narrower than the space it's given: Scale and rotation take four digits.
    var fieldWidth: CGFloat? = nil
    let value: CGFloat
    let range: ClosedRange<CGFloat>
    /// What Up and Down, and a drag on the label, go by.
    var step: CGFloat = 1
    /// The field is done with its value: a drag on its label let go, or the field left.
    let finish: () -> Void
    /// Return pressed in the field, after it lets go of the keyboard.
    var returned: () -> Void = {}
    let change: (CGFloat) -> Void
    @State private var text = ""
    @State private var stepper = ArrowStepper()
    @FocusState private var focused: Bool
    @Environment(\.isEnabled) private var isEnabled
    var body: some View {
        HStack(spacing: 6) {
            Group { if let symbol { Image(systemName: symbol) } else { Text(label.localized) } }
                // A single letter, or a symbol, is quieter than a word.
                .font(label.count > 1 ? PanelText.row : PanelText.note)
                .foregroundStyle(label.count > 1 ? CompositorAppearance.rowText : CompositorAppearance.secondaryText)
                .opacity(isEnabled ? 1 : 0.45)
                .scrubbable(sensitivity: step, value: Binding(get: { value }, set: { newValue in
                    change(newValue)
                    text = Self.formatted(Double(newValue))
                }), range: range, step: step, onEnd: finish)
            TextField(label.localized, text: $text)
                .textFieldStyle(.compositor).focused($focused)
                .multilineTextAlignment(.trailing)
                .frame(width: fieldWidth)
                .accessibilityIdentifier("transform\(label)")
                .onAppear { sync() }
                .onChange(of: value) { if !focused { sync() } }
                .onChange(of: layerID) { focused = false; sync() }
                .onChange(of: focused) { if !focused { finish(); sync() } }
                // Return applies the value and leaves the field, whichever of it and the bar's Apply takes the key.
                .onSubmit { focused = false; returned() }
                // The value's own number isn't typing: it's written here when another layer is selected, before the field
                // has let go of the keyboard, and would round that layer or start a transform on it.
                .onChange(of: text) {
                    if focused, text != Self.formatted(Double(value)), let number = Double(text), number.isFinite { change(CGFloat(number)) }
                }
                // The field holds off syncing while it has focus, so as not to fight what is being typed; a step
                // is not typing, so it writes the number it applied.
                .arrowSteps(Double(step), editing: focused, stepper: stepper, value: { Double(value) },
                            change: { stepped in
                                change(CGFloat(stepped))
                                text = Self.formatted(stepped)
                            })
                .unitSuffix(suffix ?? "")
        }
    }
    private func sync() { text = Self.formatted(Double(value)) }
    /// No trailing zeros on a whole number, two decimals otherwise.
    static func formatted(_ value: Double) -> String {
        abs(value - value.rounded()) < 0.005 ? String(Int(value.rounded())) : String(format: "%.2f", value)
    }
}

/// The Move bar's Align button: a small panel of icons, horizontal on one row and vertical on the next, each aligning
/// three ways and distributing two. Layers line up with
/// the selection, with the canvas when one layer is selected, or else with each other; distributing takes three or more.
private struct AlignButton: View {
    @Bindable var session: EditorSession
    @State private var showing = false

    var body: some View {
        Button("Align") { showing.toggle() }
            .disabled(!session.canAlignLayers)
            .onChange(of: session.activeLayerID) { showing = false }
            .help("Line layers up with each other, the selection, or the canvas when one is selected")
            .popover(isPresented: $showing, arrowEdge: .bottom) {
                // Horizontal on the top row, vertical below: align three ways, then distribute two.
                VStack(alignment: .leading, spacing: 6) {
                    row([.left, .horizontalCenter, .right], [.horizontalCenters, .horizontalSpacing])
                    row([.top, .verticalCenter, .bottom], [.verticalCenters, .verticalSpacing])
                }
                .padding(8)
            }
    }

    private func row(_ alignments: [LayerAlignment], _ distributions: [LayerDistribution]) -> some View {
        HStack(spacing: 2) {
            ForEach(alignments, id: \.self) { alignment in
                icon(alignment.symbol, title(alignment)) { session.alignLayers(alignment) }
            }
            ForEach(distributions, id: \.self) { distribution in
                icon(distribution.symbol, title(distribution)) {
                    session.distributeLayers(distribution)
                }
                .disabled(!session.canDistributeLayers)
            }
        }
    }

    private func icon(_ symbol: String, _ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 15)).frame(width: 30, height: 28).contentShape(Rectangle())
        }
        .buttonStyle(.borderless).help(title).accessibilityLabel(title)
    }

    private func title(_ alignment: LayerAlignment) -> String {
        switch alignment {
        case .left: String(localized: "Align Left Edges")
        case .horizontalCenter: String(localized: "Align Horizontal Centers")
        case .right: String(localized: "Align Right Edges")
        case .top: String(localized: "Align Top Edges")
        case .verticalCenter: String(localized: "Align Vertical Centers")
        case .bottom: String(localized: "Align Bottom Edges")
        }
    }

    private func title(_ distribution: LayerDistribution) -> String {
        switch distribution {
        case .horizontalCenters: String(localized: "Distribute Horizontal Centers (three or more layers)")
        case .verticalCenters: String(localized: "Distribute Vertical Centers (three or more layers)")
        case .horizontalSpacing: String(localized: "Distribute Horizontal Spacing (three or more layers)")
        case .verticalSpacing: String(localized: "Distribute Vertical Spacing (three or more layers)")
        }
    }
}

private struct WarpIcon: View {
    var body: some View {
        Canvas { context, size in
            // Concentric arcs and spokes, with a square grip at each corner.
            let center = CGPoint(x: size.width / 2, y: 21)
            let spread = CGFloat.pi / 7
            var grid = Path()
            var grips = Path()
            for i in 0...3 {
                let t = CGFloat(i) / 3
                let radius = 19 - 10 * t
                grid.move(to: CGPoint(x: center.x - radius * sin(spread), y: center.y - radius * cos(spread)))
                grid.addArc(center: center, radius: radius,
                            startAngle: .radians(-.pi / 2 - spread), endAngle: .radians(-.pi / 2 + spread),
                            clockwise: false)
                let angle = (2 * t - 1) * spread
                func point(_ radius: CGFloat) -> CGPoint {
                    CGPoint(x: center.x + radius * sin(angle), y: center.y - radius * cos(angle))
                }
                grid.move(to: point(19))
                grid.addLine(to: point(9))
                if i == 0 || i == 3 {
                    for p in [point(19), point(9)] {
                        grips.addRect(CGRect(x: p.x - 1.25, y: p.y - 1.25, width: 2.5, height: 2.5))
                    }
                }
            }
            context.stroke(grid, with: .foreground, lineWidth: 1)
            context.fill(grips, with: .foreground)
        }
        .frame(width: 20, height: 16)
        .accessibilityHidden(true)
    }
}
