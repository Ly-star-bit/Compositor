import SwiftUI

struct BrushControls: View {
    @Bindable var session: EditorSession
    /// The size or hardness field being typed in, whose circle the canvas shows meanwhile.
    @FocusState private var tipField: EditorSession.BrushTipField?
    private var brushHelp: String {
        guard session.brushKind == .light else {
            return String(localized: "The Airbrush is soft, with Hardness to firm it up. The Pen lays smooth ink that tapers; the Pencil lays graphite that builds up on the paper’s grain. The Light Brush dodges and burns in color")
        }
        if session.isMaskSelected { return String(localized: "Paint the mask in black or white. Press X to switch.") }
        if session.brushMode == .erase { return String(localized: "Erase with the Light Brush’s tip. Press B to paint again.") }
        return String(localized: "Light reads the visible tones on this layer and below. Bright colors dodge, dark colors burn, and middle gray is neutral. Transparent areas get a glow or shadow. Press D for black and white, then X to swap.")
    }

    var body: some View {
        StudioOptionsBar(session.tool == .spotHealing ? "Spot Healing" : session.tool == .cloneStamp ? "Clone Stamp"
                         : session.tool == .blur ? (session.blurMode == .liquify ? "Liquify" : session.blurMode == .blur ? "Blur" : "Smear")
                         : session.brushMode == .erase ? "Eraser" : "Brush", session: session) { options }
        .toolHeaderBar().releasesFocusOnCommit(session)
        .onChange(of: tipField) { _, field in session.focusedBrushTipField = field }
        .onChange(of: session.tool) { tipField = nil }
        .onChange(of: session.brushKind) { tipField = nil }
        .onDisappear { session.focusedBrushTipField = nil }
        .disabled(session.showsBusy)
    }

    @StudioOptions var options: [StudioOption] {
        if session.tool == .brush {
            StudioOption("mode", "Mode", rank: 100) {
                CompositorSegmentedPicker("Mode", selection: $session.brushMode,
                                         options: BrushToolMode.allCases) {
                    Text($0.rawValue.localized)
                }.fixedSize()
                .help("Paint with the foreground color (B), or erase pixels away (E)")
            }
            // After Paint and Erase, which Tab switches: the tip serves both.
            StudioOption("kind", "Brush", rank: 50) {
                StudioBarMenu(title: "Brush", shows: session.brushKind.title, selection: $session.brushKind) {
                    ForEach(BrushKind.allCases, id: \.self) { kind in
                        Label(kind.title, systemImage: kind.symbol).tag(kind)
                    }
                } chosen: {
                    Image(systemName: session.brushKind.symbol)
                    Text(session.brushKind.title)
                }
                .help(brushHelp)
            }
        }
        if session.tool == .blur {
            StudioOption("mode", "Mode", rank: 100) {
                CompositorSegmentedPicker("Mode", selection: $session.blurMode,
                                         options: BlurToolMode.allCases) {
                    Text($0.rawValue.localized)
                }.fixedSize()
                .help("Liquify pushes pixels · Blur softens · Smudge drags color along")
            }
        }
        if session.tool == .spotHealing {
            StudioOption("mode", "Mode", rank: 70) {
                CompositorSegmentedPicker("Type", selection: $session.spotHealingMode,
                                         options: SpotHealingMode.allCases) {
                    Text($0.rawValue.localized)
                }.fixedSize()
                .accessibilityIdentifier("spotHealingType")
            }
            StudioOption("sample", "Sample", rank: 60) {
                CompositorSegmentedPicker("Sample", selection: $session.spotHealingSamplesAllLayers,
                                         options: [false, true]) {
                    $0 ? Text("All Layers") : Text("This Layer")
                }.fixedSize()
                .help("Heal from the active layer only, or from it and every visible layer below it, so the healing can go on an empty layer above the photo")
                .accessibilityIdentifier("spotHealingSample")
            }
        }
        if session.tool == .cloneStamp {
            StudioOption("aligned", rank: 60) {
                Toggle("Aligned", isOn: $session.cloneSettings.aligned)
                    .help("Keep the source moving with the brush between strokes; off starts every stroke at the source point")
            }
            StudioOption("sample", "Sample", rank: 70) {
                CompositorSegmentedPicker("Sample", selection: $session.cloneSettings.sampleAllLayers,
                                         options: [false, true]) {
                    $0 ? Text("All Layers") : Text("This Layer")
                }.fixedSize()
                .help("Copy from the active layer only, or from every visible layer as shown")
            }
        }
        StudioOption("size", rank: 110, naming: .inside) {
            Text("Size").scrubbable(sensitivity: 1.0, value: $session.brushSettings.diameter, range: 1...2000)
        } content: {
            StudioBarField(44, ideal: 50, unit: "px") {
                TextField("Size", value: Binding<Double>(get: { Double(session.brushSettings.diameter) },
                                                         set: { session.brushSettings.diameter = $0.isFinite ? CGFloat(min(2000, max(1, $0))) : 40 }),
                          format: .number.precision(.fractionLength(0)))
                .focused($tipField, equals: .size)
                .arrowSteps(value: { Double(session.brushSettings.diameter) },
                            change: { session.brushSettings.diameter = CGFloat(min(2000, max(1, $0))) })
                .onChange(of: session.brushSettings.diameter) { _, value in
                    session.brushSettings.diameter = value.isFinite ? min(2000, max(1, value)) : 40
                }
            }
        }
        // A pen's pressure, as Photoshop's buttons beside Size and Opacity: only once a tablet pen has
        // been used since the app opened.
        if session.tool == .brush, session.brushKind.isRound, PenInput.shared.seen {
            pressure("pressureSize", String(localized: "Pressure for size"), $session.brushSettings.pressureSize,
                     help: String(localized: "Pen pressure sets the size: a light touch paints a thinner line"))
        }
        // A pencil is always hard, so Hardness has nothing to do with Anti-alias off. The Pen and Pencil
        // have edges of their own.
        if session.tool != .brush || session.brushKind.isRound {
            StudioOption("hardness", rank: session.tool == .spotHealing ? 90 : 80, naming: .before) {
                Text("Hardness").scrubbable(sensitivity: 0.01, value: $session.brushSettings.hardness, range: 0...1)
            } content: {
                HStack(spacing: 8) {
                    AppSlider(value: $session.brushSettings.hardness, in: 0...1).barSlider().accessibilityLabel("Hardness")
                    StudioBarField(36, unit: "%") {
                        TextField("Hardness", value: Binding<Double>(get: { Double(session.brushSettings.hardness * 100) },
                                                                     set: { session.brushSettings.hardness = $0.isFinite ? CGFloat(min(1, max(0, $0 / 100))) : 1 }),
                                  format: .number.precision(.fractionLength(0)))
                        .focused($tipField, equals: .hardness)
                        .arrowSteps(value: { Double(session.brushSettings.hardness * 100) },
                                    change: { session.brushSettings.hardness = CGFloat(min(1, max(0, $0 / 100))) })
                    }
                }
                .disabled(session.tool == .brush && !session.brushSettings.antialiased)
            }
        }
        StudioOption("opacity", rank: session.tool == .spotHealing ? 50 : 90, naming: .before) {
            Text(session.tool == .blur ? "Strength" : "Opacity")
                .scrubbable(sensitivity: 0.01, value: $session.brushSettings.opacity, range: 0.01...1)
        } content: {
            HStack(spacing: 8) {
                AppSlider(value: $session.brushSettings.opacity, in: 0.01...1).barSlider()
                    .accessibilityLabel(session.tool == .blur ? "Strength" : "Opacity")
                StudioBarField(36, unit: "%") {
                    TextField("Opacity", value: Binding<Double>(get: { Double(session.brushSettings.opacity * 100) },
                                                                set: { session.brushSettings.opacity = $0.isFinite ? CGFloat(min(100, max(1, $0)) / 100) : 1 }),
                              format: .number.precision(.fractionLength(0)))
                    .arrowSteps(value: { Double(session.brushSettings.opacity * 100) },
                                change: { session.brushSettings.opacity = CGFloat(min(100, max(1, $0)) / 100) })
                    .help("Press 1–9 for 10–90%, 0 for 100%")
                }
            }
        }
        if session.tool == .brush, session.brushKind.isRound, PenInput.shared.seen {
            pressure("pressureOpacity", String(localized: "Pressure for opacity"), $session.brushSettings.pressureOpacity,
                     help: String(localized: "Pen pressure sets the opacity: a light touch paints fainter, up to the brush’s Opacity"))
        }
        // Liquify and Smudge go by a pen's pressure too, as Photoshop's Liquify does with Stylus Pressure.
        if session.tool == .blur, session.blurMode != .blur, PenInput.shared.seen {
            pressure("pressureOpacity", String(localized: "Pressure for strength"), $session.brushSettings.pressureOpacity,
                     help: String(localized: "Pen pressure sets the strength: a light touch moves pixels less, up to the brush’s Strength"))
        }
        // Liquify's tools after the brush's size and strength, which every stroke needs.
        if session.tool == .blur, session.blurMode == .liquify { LiquifyBarTools.options(session) }
        // Blur softens by a radius of its own, apart from how strongly it lays the softening down.
        if session.tool == .blur, session.blurMode == .blur {
            StudioOption("radius", rank: 85, naming: .before) {
                Text("Radius").scrubbable(sensitivity: 0.1, value: $session.brushSettings.blurRadius, range: 0.5...50)
            } content: {
                HStack(spacing: 8) {
                    // The slider covers everyday radii; typing or scrubbing reaches up to 50.
                    AppSlider(value: Binding(get: { min(20, session.brushSettings.blurRadius) },
                                          set: { session.brushSettings.blurRadius = $0 }), in: 0.5...20).barSlider()
                        .accessibilityLabel("Radius")
                    StudioBarField(36, unit: "px") {
                        TextField("Radius", value: Binding<Double>(get: { Double(session.brushSettings.blurRadius) },
                                                                   set: { session.brushSettings.blurRadius = $0.isFinite ? CGFloat(min(50, max(0.5, $0))) : 5 }),
                                  format: .number.precision(.fractionLength(0...1)))
                        .arrowSteps(value: { Double(session.brushSettings.blurRadius) },
                                    change: { session.brushSettings.blurRadius = CGFloat(min(50, max(0.5, $0))) })
                        .help("How far the blur softens, in pixels")
                    }
                }
            }
        }
        // Paint and Erase only: healing, cloning and smearing have their own feel.
        if session.tool == .brush {
            StudioOption("smoothing", rank: 40, naming: .before) {
                Text("Smoothing").scrubbable(sensitivity: 1, value: $session.brushSettings.smoothing, range: 0...100)
            } content: {
                HStack(spacing: 8) {
                    AppSlider(value: $session.brushSettings.smoothing, in: 0...100).barSlider().accessibilityLabel("Smoothing")
                    StudioBarField(36) {
                        TextField("Smoothing", value: Binding<Double>(get: { Double(session.brushSettings.smoothing) },
                                                                      set: { session.brushSettings.smoothing = $0.isFinite ? CGFloat(min(100, max(0, $0))) : 0 }),
                                  format: .number.precision(.fractionLength(0)))
                        .arrowSteps(value: { Double(session.brushSettings.smoothing) },
                                    change: { session.brushSettings.smoothing = CGFloat(min(100, max(0, $0))) })
                        .help("The brush trails the pointer on a string this long, so a shaky hand still draws a smooth line")
                    }
                }
            }
        }
        if session.tool == .brush, session.brushKind.isRound {
            StudioOption("antialias", rank: 30) {
                Toggle("Anti-alias", isOn: $session.brushSettings.antialiased)
                    .help("Smooth edges; turn off for hard pixel edges, like a pencil")
            }
        }
        if session.isMaskSelected {
            StudioOption("maskPaint", rank: 95, naming: .before, flexes: false) {
                Text("Mask")
            } content: {
                StudioBarMenu(title: "Paint", shows: (session.maskPaintWhite ? "White · Reveal" : "Black · Hide").localized, selection: $session.maskPaintWhite) {
                    Text("Black · Hide").tag(false)
                    Text("White · Reveal").tag(true)
                }
            }
        }
        if session.tool == .cloneStamp, session.cloneSource == nil {
            .remark("cloneSource", rank: 55, "Option-click to set the source")
        }
    }

    /// A pressure button, close to what it sets. Behind "…" it has its name.
    private func pressure(_ id: String, _ title: String, _ isOn: Binding<Bool>, help: String) -> StudioOption {
        StudioOption(id, rank: 35, gap: StudioOption.closeGap) {
            StudioBarSwitch(title: title, symbol: "pencil.tip.crop.circle", help: help, isOn: isOn)
        }
    }
}

/// A rubber stamp for the tool rail (SF Symbols has none): round handle, neck, body, and pad.
struct CloneStampToolIcon: View {
    var body: some View {
        // Drawn in an 18-point square, in outline as the symbols beside it.
        Path { path in
            path.addArc(center: CGPoint(x: 9, y: 4.7), radius: 3.1, startAngle: .degrees(62), endAngle: .degrees(118), clockwise: true)
            path.addLine(to: CGPoint(x: 7.5, y: 10.2))
            path.move(to: CGPoint(x: 10.45, y: 7.45))
            path.addLine(to: CGPoint(x: 10.5, y: 10.2))
            path.addRoundedRect(in: CGRect(x: 2.4, y: 10.2, width: 13.2, height: 3.5), cornerSize: CGSize(width: 1.2, height: 1.2))
            path.move(to: CGPoint(x: 2.6, y: 16.6))
            path.addLine(to: CGPoint(x: 15.4, y: 16.6))
        }
        .stroke(style: StrokeStyle(lineWidth: 1.35, lineCap: .round, lineJoin: .round))
        .frame(width: 18, height: 18)
        .accessibilityHidden(true)
    }
}

/// Liquify's tools in the options bar, each a click away as in Photoshop's Liquify. `options` are these, what acts on
/// what they have done (Show Mesh, Restore All and Thaw All, as signs), and Face-Aware Liquify.
struct LiquifyBarTools: View {
    @Bindable var session: EditorSession

    @StudioOptions static func options(_ session: EditorSession) -> [StudioOption] {
        StudioOption("liquifyTool", "Tools", rank: 95) { LiquifyBarTools(session: session) }
        StudioOption("liquifyMesh", rank: 75) {
            StudioBarSwitch(title: String(localized: "Show Mesh"), symbol: "squareshape.split.3x3",
                            help: String(localized: "Show Mesh") + " · " + String(localized: "Draw a grid bent as the pixels moved"),
                            isOn: Binding(get: { session.showsLiquifyMesh }, set: { session.setLiquifyMesh($0) }))
        }
        StudioOption("restoreLiquify", rank: 74, gap: StudioOption.closeGap) {
            StudioBarButton(title: String(localized: "Restore All"), symbol: "arrow.uturn.backward.circle") { session.restoreLiquify() }
                .disabled(!session.canRestoreLiquify)
        }
        StudioOption("thawLiquify", rank: 73, gap: StudioOption.closeGap) {
            StudioBarButton(title: String(localized: "Thaw All"), symbol: "sun.max.circle") { session.thawLiquify() }
                .disabled(!session.canThawLiquify)
        }
        StudioOption("faceLiquify", rank: 60) {
            Button { LiquifyWorkspace.openFilter(.faceLiquify, on: session) } label: { Label("Face-Aware Liquify…", systemImage: "face.smiling") }
                .fixedSize()
                .disabled(!session.canBeginFilter(.faceLiquify) || session.filterEdit != nil || session.hueSaturation != nil)
                .help("Finds the faces and reshapes their eyes, nose, mouth and face shape with sliders, without a brush")
        }
    }

    var body: some View {
        StudioSegments(selection: $session.brushSettings.liquify, options: LiquifyMode.allCases) { mode in
            Image(systemName: mode.symbol).frame(width: 14).help(mode.title).accessibilityLabel(mode.title)
        }
        .fixedSize()
        .help("Push moves pixels along with the brush, Push Left to the side of its way · Reconstruct puts them back, Smooth evens out kinks · Twirl turns them, Bloat swells them out from its center and Pucker draws them in, while the button is held · Freeze Mask holds still what it paints red; so does a selection, everything outside it")
    }
}
