import SwiftUI

/// Where the open Camera Raw layer applies: a mask made from a gradient, a subject, a part of people or a range, changed
/// again by the same controls or by its handles on the canvas. Drawn as the panel's other sections are, and first among
/// them.
struct CameraRawMaskSection: View {
    @Bindable var session: EditorSession
    @Environment(\.openSettings) private var openSettings

    private var masks: CameraRawMaskEdit? { session.cameraRawMaskEdit }

    var body: some View {
        if let masks {
            VStack(alignment: .leading, spacing: 0) {
                header(masks)
                if !masks.isFolded {
                    VStack(alignment: .leading, spacing: 10) { content(masks) }
                        .padding(.horizontal, 8).padding(.top, 10).padding(.bottom, 14)
                }
            }
            // Clothes asked for before their model was downloaded are masked as soon as it is.
            .onChange(of: SelfieModelDownload.shared.state) { _, state in
                if state == .ready { Task { await session.makeWaitingCameraRawMask() } }
            }
        }
    }

    private func header(_ masks: CameraRawMaskEdit) -> some View {
        Button {
            masks.isFolded.toggle()
            session.brushRevision += 1
        } label: {
            HStack(spacing: 7) {
                Image(systemName: "chevron.right")
                    .font(.system(size: 9, weight: .bold))
                    .rotationEffect(.degrees(masks.isFolded ? 0 : 90))
                    .foregroundStyle(.secondary)
                    .frame(width: 10)
                Text("Mask").font(.system(size: 13, weight: .semibold))
                Spacer(minLength: 0)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Mask")
        .padding(.horizontal, 8).frame(height: 30)
        .background(CompositorAppearance.ink.opacity(masks.isFolded ? 0.035 : 0.06), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
    }

    @ViewBuilder private func content(_ masks: CameraRawMaskEdit) -> some View {
        if masks.hasMask {
            CompositorSegmentedPicker("Next Shape", selection: Binding(get: { masks.combination }, set: { masks.combination = $0 }),
                                      options: CameraRawMaskCombination.allCases) { Text($0.title) }
                .help("What the next shape does to the mask: takes its place, adds to it, takes away from it, or leaves only what both cover")
        } else {
            note("The layer changes the whole picture. A mask limits it to a part.")
        }
        kinds(masks)
        if let finding = masks.finding {
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text(finding.part != nil ? "Looking for people…" : finding == .person ? "Looking for the person…" : "Looking for the subject…")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        if masks.waiting != nil, case .downloading = SelfieModelDownload.shared.state {
            Label("The model that finds clothes is downloading. The mask is made as soon as it’s here.", systemImage: "arrow.down.circle")
                .font(.caption).fixedSize(horizontal: false, vertical: true)
        } else if let message = masks.message {
            Label(message, systemImage: "exclamationmark.triangle").font(.caption).fixedSize(horizontal: false, vertical: true)
            if masks.waiting != nil {
                Button("Open Settings") {
                    UserDefaults.standard.set(CompositorSettingsView.aiPage, forKey: CompositorSettingsView.pageKey)
                    openSettings()
                }
                .controlSize(.small)
                .help("Settings › AI has the model’s Download button")
            }
        }
        if masks.startsColorRange { startingColor }
        else if let shape = masks.recipe.shape { controls(shape, masks) }
        else if masks.recipe.base != nil {
            note("This mask was painted or put together, so it has no one shape to change. Paint on it with the Brush, or add, subtract or intersect another shape.")
        }
        if masks.hasMask {
            HStack(spacing: 8) {
                Toggle("Show Mask", isOn: Binding(get: { masks.showsMask }, set: session.showCameraRawMask))
                    .help("Red over the canvas where the layer applies")
                Spacer(minLength: 0)
                Button("Invert") { session.invertCameraRawMask() }
                    .help("Apply where the mask hides, and hide where it applies")
                Button("Remove") { session.removeCameraRawMask() }
                    .help("Take the mask away, so the layer changes the whole picture again")
            }
            .controlSize(.small)
            .disabled(masks.finding != nil)
        }
    }

    private func note(_ text: LocalizedStringKey) -> some View {
        Text(text).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }

    // MARK: Making one

    private func kinds(_ masks: CameraRawMaskEdit) -> some View {
        let current = masks.finding ?? (masks.startsColorRange ? .color : masks.recipe.shape?.kind)
        return LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: 4), spacing: 6) {
            ForEach(CameraRawMaskSource.Kind.allCases, id: \.self) { kind in
                tile(kind.title, kind.symbolName, chosen: kind == current) {
                    let how = masks.hasMask ? masks.combination : .new
                    Task { await session.makeCameraRawMask(kind, how) }
                }
                .help(kind.help)
            }
            tile("Brush".localized, "paintbrush.pointed", chosen: false) { Task { await session.paintCameraRawMask() } }
                .help("Paint the mask by hand: closes this panel, keeping what you set, and picks the Brush on the layer’s mask. White applies the layer, black hides it. Double-click the layer to come back here.")
        }
        .disabled(masks.finding != nil)
    }

    private func tile(_ title: String, _ symbol: String, chosen: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 4) {
                Image(systemName: symbol).font(.system(size: 14)).frame(height: 16)
                Text(title).font(.system(size: 10)).lineLimit(1).minimumScaleFactor(0.8)
            }
            .foregroundStyle(chosen ? Color.accentColor : Color.primary)
            .frame(maxWidth: .infinity).frame(height: 44)
            .background(chosen ? Color.accentColor.opacity(0.16) : CompositorAppearance.ink.opacity(0.06), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
        .accessibilityAddTraits(chosen ? .isSelected : [])
    }

    // MARK: Changing it

    @ViewBuilder private func controls(_ shape: CameraRawMaskSource, _ masks: CameraRawMaskEdit) -> some View {
        switch shape.kind {
        case .linear:
            note("Drag the handles on the canvas, or drag anywhere else to draw the gradient again. Shift keeps it to steps of 45°.")
        case .radial:
            note("Drag the handles on the canvas, or drag anywhere else to draw the ellipse again. Shift keeps its proportions, or turns it in steps of 15°.")
            slider("Feather", \.feather, shape, reset: 50, help: "How far in from the rim the edge takes to come to full strength.")
        case .subject, .background: EmptyView()
        case .person, .skin, .hair, .lips, .eyes, .beard, .glasses, .clothes: CameraRawMaskPeopleRow(session: session)
        case .luminance:
            slider("Low", \.low, shape, reset: 0, range: 0...shape.high, track: .opposing(.black, .white), help: "The darkest tone the layer applies to in full.")
            slider("Low Smoothness", \.lowSmoothness, shape, reset: 0, help: "How gently it fades out in tones darker than that.")
            slider("High", \.high, shape, reset: 100, range: shape.low...100, track: .opposing(.black, .white), help: "The brightest tone the layer applies to in full.")
            slider("High Smoothness", \.highSmoothness, shape, reset: 0, help: "How gently it fades out in tones brighter than that.")
        case .color:
            HStack(spacing: 10) {
                Text("Color").foregroundStyle(.secondary)
                Button { session.openCameraRawMaskColorPicker() } label: {
                    ColorSwatch(color: Color(.sRGB, red: shape.color.red, green: shape.color.green, blue: shape.color.blue), size: 20)
                }
                .buttonStyle(.plain)
                .help("Choose the color from the color picker")
                .accessibilityLabel("Color")
                Button {
                    masks.samplesColor.toggle()
                    if masks.samplesColor { session.filterEdit?.samplesSkinTone = false }
                    session.brushRevision += 1
                } label: { Image(systemName: "eyedropper") }
                    .buttonStyle(.borderless)
                    .tint(masks.samplesColor ? Color.accentColor : Color.secondary)
                    .help("Click a color in the picture underneath.")
                    .accessibilityLabel("Eyedropper")
                if masks.samplesColor { note("Click a color on the canvas.") }
            }
            .onChange(of: session.colorPicker?.color) { _, _ in
                if session.colorPicker?.target == .dialog(title: CameraRawMaskSource.Kind.color.rawValue) { session.previewDialogColor() }
            }
            slider("Tolerance", \.tolerance, shape, reset: 20, help: "How far from the color another may be and still take the layer in full.")
            slider("Smoothness", \.smoothness, shape, reset: 25, help: "How gently it fades out in colors farther off than that.")
        }
        if shape.kind.readsPicture, masks.isOutdated || shape.picture == nil, masks.finding == nil {
            HStack(spacing: 8) {
                if masks.isOutdated { note("The picture underneath has changed since this mask was made.") }
                else { note("Made before the canvas was cropped, sized or turned.") }
                Spacer(minLength: 0)
                Button("Update") { Task { await session.updateCameraRawMask() } }
                    .controlSize(.small)
                    .help("Make the mask again from the picture as it is now")
            }
        }
    }

    /// A new Color Range, waiting for its color.
    private var startingColor: some View {
        HStack(spacing: 8) {
            Image(systemName: "eyedropper").foregroundStyle(Color.accentColor)
            note("Click a color on the canvas.")
            Spacer(minLength: 0)
            Button { session.pickCameraRawMaskColor(AdjustmentColor(session.foregroundColor)) } label: {
                HStack(spacing: 6) {
                    ColorSwatch(color: session.foregroundColor.swiftUI, size: 14)
                    Text("Foreground Color")
                }
            }
            .controlSize(.small)
            .help("Use the foreground color instead")
        }
    }

    private func slider(_ title: LocalizedStringResource, _ key: WritableKeyPath<CameraRawMaskSource, Double>, _ shape: CameraRawMaskSource, reset: Double,
                        range: ClosedRange<Double> = 0...100, track: CameraRawSliderTrack = .plain, help: LocalizedStringResource) -> some View {
        // The slider runs the whole way, and stops where the other end of a range is.
        RawSliderRow(title: title, value: shape[keyPath: key], range: 0...100, track: track, defaultValue: reset, help: help,
                     set: { value in session.changeCameraRawMask { $0[keyPath: key] = min(range.upperBound, max(range.lowerBound, value)) } },
                     reset: { session.changeCameraRawMask { $0[keyPath: key] = min(range.upperBound, max(range.lowerBound, reset)) } })
    }
}

private extension CameraRawMaskSource.Kind {
    var symbolName: String {
        switch self {
        case .linear: return "square.bottomhalf.filled"
        case .radial: return "circle.dashed.inset.filled"
        case .subject: return "person.and.background.dotted"
        case .person: return "person.fill"
        case .background: return "mountain.2"
        case .skin: return "face.smiling"
        case .hair: return "comb"
        case .lips: return "mouth"
        case .eyes: return "eye"
        case .beard: return "mustache"
        case .glasses: return "eyeglasses"
        case .clothes: return "tshirt"
        case .luminance: return "circle.lefthalf.filled"
        case .color: return "eyedropper"
        }
    }
    var help: LocalizedStringResource {
        switch self {
        case .linear: return "Fades out along a line, as over a sky"
        case .radial: return "An ellipse that fades out toward its rim"
        case .subject: return "What stands out in the picture underneath, found on this Mac"
        case .person: return "The people in the picture underneath, found on this Mac"
        case .background: return "Everything but the subject"
        case .skin: return "The skin of everyone in the picture underneath, face and body, without eyes, brows, lips, hair, beard and glasses"
        case .hair: return "The hair of everyone in the picture underneath, without beards"
        case .lips: return "The lips of everyone in the picture underneath, without the teeth"
        case .eyes: return "The whites and irises of everyone’s eyes in the picture underneath"
        case .beard: return "The beards and moustaches of everyone in the picture underneath, without brows"
        case .glasses: return "The glasses of everyone in the picture underneath, frames and lenses"
        case .clothes: return "The clothes of everyone in the picture underneath, without bags and jewelry; found with a model downloaded once in Settings › AI"
        case .luminance: return "Tones of the picture underneath, from one brightness to another"
        case .color: return "One color of the picture underneath, picked from the canvas"
        }
    }
}
