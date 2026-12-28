import SwiftUI

struct BrushControls: View {
    @Bindable var session: EditorSession
    var body: some View {
        HStack(spacing: 12) {
            Text(session.tool == .spotHealing ? "Spot Healing" : session.tool == .cloneStamp ? "Clone Stamp" : session.tool == .blur ? "Smear" : session.brushMode == .erase ? "Eraser" : "Brush").font(ToolHeaderStyle.titleFont)
            ScrollView(.horizontal) {
                HStack(spacing: 16) {
                    if session.tool == .brush {
                        CompositorSegmentedPicker("Mode", selection: $session.brushMode,
                                                 options: BrushToolMode.allCases) {
                            Text($0.rawValue.localized)
                        }.fixedSize()
                        .help("Paint with the foreground color (B), or erase pixels away (E)")
                        // After Paint and Erase, which Tab switches: the tip serves both.
                        Picker("Brush", selection: $session.brushKind) {
                            ForEach(BrushKind.allCases, id: \.self) { kind in
                                Label(kind.rawValue.localized, systemImage: kind.symbol).tag(kind)
                            }
                        }
                        .labelsHidden().pickerStyle(.menu).fixedSize()
                        .help("The Airbrush is soft, with Hardness to firm it up. The Pen lays smooth ink that tapers; the Pencil lays graphite that builds up on the paper’s grain")
                    }
                    if session.tool == .blur {
                        CompositorSegmentedPicker("Mode", selection: $session.blurMode,
                                                 options: BlurToolMode.allCases) {
                            Text($0.rawValue.localized)
                        }.fixedSize()
                        .help("Liquify pushes pixels · Blur softens · Smudge drags color along")
                    }
                    if session.tool == .spotHealing {
                        CompositorSegmentedPicker("Type", selection: $session.spotHealingMode,
                                                 options: SpotHealingMode.allCases) {
                            Text($0.rawValue.localized)
                        }.fixedSize()
                        .accessibilityIdentifier("spotHealingType")
                        CompositorSegmentedPicker("Sample", selection: $session.spotHealingSamplesAllLayers,
                                                 options: [false, true]) {
                            $0 ? Text("All Layers") : Text("This Layer")
                        }.fixedSize()
                        .help("Heal from the active layer only, or from it and every visible layer below it, so the healing can go on an empty layer above the photo")
                        .accessibilityIdentifier("spotHealingSample")
                    }
                    if session.tool == .cloneStamp {
                        Toggle("Aligned", isOn: $session.cloneSettings.aligned)
                            .help("Keep the source moving with the brush between strokes; off starts every stroke at the source point")
                        CompositorSegmentedPicker("Sample", selection: $session.cloneSettings.sampleAllLayers,
                                                 options: [false, true]) {
                            $0 ? Text("All Layers") : Text("This Layer")
                        }.fixedSize()
                        .help("Copy from the active layer only, or from every visible layer as shown")
                    }
                    HStack(spacing: 6) {
                        Text("Size").rowLabel().scrubbable(sensitivity: 1.0, value: $session.brushSettings.diameter, range: 1...2000)
                        TextField("Size", value: Binding<Double>(get: { Double(session.brushSettings.diameter) },
                                                                 set: { session.brushSettings.diameter = $0.isFinite ? CGFloat(min(2000, max(1, $0))) : 40 }),
                                  format: .number.precision(.fractionLength(0)))
                        .frame(width: 48).textFieldStyle(.compositor)
                        .arrowSteps(value: { Double(session.brushSettings.diameter) },
                                    change: { session.brushSettings.diameter = CGFloat(min(2000, max(1, $0))) })
                        .onChange(of: session.brushSettings.diameter) { _, value in
                            session.brushSettings.diameter = value.isFinite ? min(2000, max(1, value)) : 40
                        }
                    }
                    // A pen's pressure, as Photoshop's buttons beside Size and Opacity: only once a tablet pen has
                    // been used since the app opened.
                    if session.tool == .brush, session.brushKind == .airbrush, PenInput.shared.seen {
                        Toggle(isOn: $session.brushSettings.pressureSize) { Image(systemName: "pencil.tip.crop.circle") }
                            .toggleStyle(PenPressureToggleStyle())
                            .help("Pen pressure sets the size: a light touch paints a thinner line")
                            .accessibilityLabel("Pressure for size")
                    }
                    // A pencil is always hard, so Hardness has nothing to do with Anti-alias off. The Pen and Pencil
                    // have edges of their own.
                    if session.tool != .brush || session.brushKind == .airbrush {
                        HStack(spacing: 6) {
                            Text("Hardness").rowLabel().scrubbable(sensitivity: 0.01, value: $session.brushSettings.hardness, range: 0...1)
                            AppSlider(value: $session.brushSettings.hardness, in: 0...1).frame(width: 100)
                            TextField("Hardness", value: Binding<Double>(get: { Double(session.brushSettings.hardness * 100) },
                                                                         set: { session.brushSettings.hardness = $0.isFinite ? CGFloat(min(1, max(0, $0 / 100))) : 1 }),
                                      format: .number.precision(.fractionLength(0)))
                            .frame(width: ToolHeaderStyle.percent).textFieldStyle(.compositor)
                            .arrowSteps(value: { Double(session.brushSettings.hardness * 100) },
                                        change: { session.brushSettings.hardness = CGFloat(min(1, max(0, $0 / 100))) })
                            .unitSuffix("%")
                        }
                        .disabled(session.tool == .brush && !session.brushSettings.antialiased)
                    }
                    HStack(spacing: 6) {
                        Text(session.tool == .blur ? "Strength" : "Opacity").rowLabel()
                            .scrubbable(sensitivity: 0.01, value: $session.brushSettings.opacity, range: 0.01...1)
                        AppSlider(value: $session.brushSettings.opacity, in: 0.01...1).frame(width: 100)
                        TextField("Opacity", value: Binding<Double>(get: { Double(session.brushSettings.opacity * 100) },
                                                                    set: { session.brushSettings.opacity = $0.isFinite ? CGFloat(min(100, max(1, $0)) / 100) : 1 }),
                                  format: .number.precision(.fractionLength(0)))
                        .frame(width: ToolHeaderStyle.percent).textFieldStyle(.compositor)
                        .arrowSteps(value: { Double(session.brushSettings.opacity * 100) },
                                    change: { session.brushSettings.opacity = CGFloat(min(100, max(1, $0)) / 100) })
                        .help("Press 1–9 for 10–90%, 0 for 100%")
                        .unitSuffix("%")
                    }
                    if session.tool == .brush, session.brushKind == .airbrush, PenInput.shared.seen {
                        Toggle(isOn: $session.brushSettings.pressureOpacity) { Image(systemName: "pencil.tip.crop.circle") }
                            .toggleStyle(PenPressureToggleStyle())
                            .help("Pen pressure sets the opacity: a light touch paints fainter, up to the brush’s Opacity")
                            .accessibilityLabel("Pressure for opacity")
                    }
                    // Liquify and Smudge go by a pen's pressure too, as Photoshop's Liquify does with Stylus Pressure.
                    if session.tool == .blur, session.blurMode != .blur, PenInput.shared.seen {
                        Toggle(isOn: $session.brushSettings.pressureOpacity) { Image(systemName: "pencil.tip.crop.circle") }
                            .toggleStyle(PenPressureToggleStyle())
                            .help("Pen pressure sets the strength: a light touch moves pixels less, up to the brush’s Strength")
                            .accessibilityLabel("Pressure for strength")
                    }
                    // Liquify's tools after the brush's size and strength, which every stroke needs: those stay in view
                    // when the window is too narrow for the whole bar.
                    if session.tool == .blur, session.blurMode == .liquify {
                        LiquifyBarTools(session: session)
                    }
                    // Blur softens by a radius of its own, apart from how strongly it lays the softening down.
                    if session.tool == .blur, session.blurMode == .blur {
                        HStack(spacing: 6) {
                            Text("Radius").rowLabel().scrubbable(sensitivity: 0.1, value: $session.brushSettings.blurRadius, range: 0.5...50)
                            // The slider covers everyday radii; typing or scrubbing reaches up to 50.
                            AppSlider(value: Binding(get: { min(20, session.brushSettings.blurRadius) },
                                                  set: { session.brushSettings.blurRadius = $0 }), in: 0.5...20).frame(width: 100)
                            TextField("Radius", value: Binding<Double>(get: { Double(session.brushSettings.blurRadius) },
                                                                       set: { session.brushSettings.blurRadius = $0.isFinite ? CGFloat(min(50, max(0.5, $0))) : 5 }),
                                      format: .number.precision(.fractionLength(0...1)))
                            .frame(width: ToolHeaderStyle.percent).textFieldStyle(.compositor)
                            .arrowSteps(value: { Double(session.brushSettings.blurRadius) },
                                        change: { session.brushSettings.blurRadius = CGFloat(min(50, max(0.5, $0))) })
                            .help("How far the blur softens, in pixels")
                        }
                    }
                    // Paint and Erase only: healing, cloning and smearing have their own feel.
                    if session.tool == .brush {
                        HStack(spacing: 6) {
                            Text("Smoothing").rowLabel()
                                .scrubbable(sensitivity: 1, value: $session.brushSettings.smoothing, range: 0...100)
                            AppSlider(value: $session.brushSettings.smoothing, in: 0...100).frame(width: 100)
                            TextField("Smoothing", value: Binding<Double>(get: { Double(session.brushSettings.smoothing) },
                                                                          set: { session.brushSettings.smoothing = $0.isFinite ? CGFloat(min(100, max(0, $0))) : 0 }),
                                      format: .number.precision(.fractionLength(0)))
                            .frame(width: ToolHeaderStyle.percent).textFieldStyle(.compositor)
                            .arrowSteps(value: { Double(session.brushSettings.smoothing) },
                                        change: { session.brushSettings.smoothing = CGFloat(min(100, max(0, $0))) })
                            .help("The brush trails the pointer on a string this long, so a shaky hand still draws a smooth line")
                        }
                    }
                    if session.tool == .brush, session.brushKind == .airbrush {
                        Toggle("Anti-alias", isOn: $session.brushSettings.antialiased)
                            .help("Smooth edges; turn off for hard pixel edges, like a pencil")
                    }
                    if session.isMaskSelected {
                        HStack(spacing: 6) {
                            Text("Paint").rowLabel()
                            Picker("Paint", selection: $session.maskPaintWhite) {
                                Text("Black · Hide").tag(false)
                                Text("White · Reveal").tag(true)
                            }.labelsHidden().fixedSize()
                        }
                    }
                    Spacer(minLength: 0)
                    if session.tool == .cloneStamp, session.cloneSource == nil {
                        Text("Option-click to set the source").foregroundStyle(.secondary)
                    }
                    if session.isMaskSelected { Text("Mask").foregroundStyle(.secondary) }
                }
            }
            .scrollIndicators(.never)
        }
        .multilineTextAlignment(.trailing)
        .padding(.horizontal, 18).toolHeaderBar().releasesFocusOnCommit(session)
        .disabled(session.showsBusy)
    }
}

/// A pressure button: square, the height of the field beside it, which it sits close to.
private struct PenPressureToggleStyle: ToggleStyle {

    func makeBody(configuration: Configuration) -> some View {
        Button { configuration.isOn.toggle() } label: {
            let shape = RoundedRectangle(cornerRadius: PanelCorner.control, style: .continuous)
            configuration.label
                .foregroundStyle(configuration.isOn ? .white : .primary)
                .frame(width: 24, height: 24)
                .background(configuration.isOn ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(.quaternary), in: shape)
                .contentShape(shape)
        }
        .buttonStyle(.plain)
        .padding(.leading, -10)
        .accessibilityAddTraits(configuration.isOn ? .isSelected : [])
    }
}

/// A rubber stamp for the tool rail (SF Symbols has none): round handle, neck, body, and pad.
struct CloneStampToolIcon: View {
    var body: some View {
        Canvas { context, size in
            let w = size.width, h = size.height
            var stamp = Path()
            stamp.addEllipse(in: CGRect(x: w * 0.33, y: h * 0.02, width: w * 0.34, height: h * 0.30))
            stamp.addRect(CGRect(x: w * 0.43, y: h * 0.28, width: w * 0.14, height: h * 0.28))
            stamp.addRoundedRect(in: CGRect(x: w * 0.12, y: h * 0.54, width: w * 0.76, height: h * 0.22),
                                 cornerSize: CGSize(width: w * 0.08, height: w * 0.08))
            stamp.addRect(CGRect(x: w * 0.06, y: h * 0.82, width: w * 0.88, height: h * 0.12))
            context.fill(stamp, with: .foreground)
        }
        .accessibilityHidden(true)
    }
}

/// Liquify's tools in the options bar, each a click away as in Photoshop's Liquify, then Face-Aware Liquify, and what
/// acts on what it has done: Show Mesh, Restore All and Thaw All, as icons, so it all fits a laptop's window.
struct LiquifyBarTools: View {
    @Bindable var session: EditorSession

    var body: some View {
        HStack(spacing: 8) {
            HStack(spacing: 1) {
                ForEach(LiquifyMode.allCases, id: \.self) { mode in
                    let on = session.brushSettings.liquify == mode
                    Button { session.brushSettings.liquify = mode } label: {
                        Image(systemName: mode.symbol).font(.system(size: 12, weight: .medium))
                            .frame(width: 25, height: 20)
                            .foregroundStyle(on ? Color.accentColor : .primary)
                            .background(on ? Color.accentColor.opacity(0.18) : .clear, in: RoundedRectangle(cornerRadius: PanelCorner.small, style: .continuous))
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help(mode.title).accessibilityLabel(mode.title)
                    .accessibilityAddTraits(on ? .isSelected : [])
                }
            }
            .padding(2)
            .background(CompositorAppearance.ink.opacity(0.06), in: RoundedRectangle(cornerRadius: PanelCorner.control, style: .continuous))
            .help("Push moves pixels along with the brush, Push Left to the side of its way · Reconstruct puts them back, Smooth evens out kinks · Twirl turns them, Bloat swells them out from its center and Pucker draws them in, while the button is held · Freeze Mask holds still what it paints red; so does a selection, everything outside it")
            Button { session.beginFilter(.faceLiquify) } label: { Label("Face-Aware Liquify…", systemImage: "face.smiling") }
                .fixedSize()
                .disabled(!session.canAdjustColors || session.filterEdit != nil || session.hueSaturation != nil)
                .help("Finds the faces and reshapes their eyes, nose, mouth and face shape with sliders, without a brush")
            Toggle(isOn: Binding(get: { session.showsLiquifyMesh }, set: { session.setLiquifyMesh($0) })) {
                Image(systemName: "squareshape.split.3x3")
            }
            .toggleStyle(.button).fixedSize()
            .help(String(localized: "Show Mesh") + " · " + String(localized: "Draw a grid bent as the pixels moved"))
            .accessibilityLabel("Show Mesh".localized)
            Button { session.restoreLiquify() } label: { Image(systemName: "arrow.uturn.backward.circle") }
                .disabled(!session.canRestoreLiquify)
                .help("Restore All".localized).accessibilityLabel("Restore All".localized)
            Button { session.thawLiquify() } label: { Image(systemName: "sun.max.circle") }
                .disabled(!session.canThawLiquify)
                .help("Thaw All".localized).accessibilityLabel("Thaw All".localized)
        }
    }
}

