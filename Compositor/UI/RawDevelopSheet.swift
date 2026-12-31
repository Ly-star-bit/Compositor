import SwiftUI

/// A RAW file holds more range than a layer can, so the choice of what to keep is made here rather
/// than assumed. The preview develops at screen size while the sliders move; the import then
/// develops the full frame once.
struct RawDevelopSheet: View {
    let session: EditorSession
    let url: URL
    static let matchesPreviewKey = "rawMatchesCameraPreview"
    /// How many RAW files opened or imported with this one are still to come.
    let waiting: Int
    @State private var settings: RawDevelopSettings
    @State private var preview: CGImage?
    @State private var working = true
    @State private var revision = 0
    /// The RAW files still waiting take these settings too.
    @State private var forTheRest = false

    init(session: EditorSession, url: URL, settings: RawDevelopSettings, waiting: Int = 0) {
        self.session = session
        self.url = url
        self.waiting = waiting
        _settings = State(initialValue: settings)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Develop “\(url.lastPathComponent)”")
                .font(PanelText.heading)
                .lineLimit(1)
                .frame(width: 560, alignment: .leading)
                .help(url.lastPathComponent)
            ZStack {
                RoundedRectangle(cornerRadius: 6).fill(Color.black.opacity(0.35))
                if let preview {
                    Image(decorative: preview, scale: 1)
                        .resizable().aspectRatio(contentMode: .fit)
                        .clipShape(RoundedRectangle(cornerRadius: 6))
                }
                if session.rawImporting {
                    // Import pressed: the full frame takes a second or more to develop.
                    VStack(spacing: 8) {
                        ProgressView().controlSize(.regular)
                        Text("Importing…").foregroundStyle(.secondary)
                    }
                    .padding(16).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10))
                } else if working { ProgressView().controlSize(.small) }
            }
            .frame(width: 560, height: 340)

            Group {
                slider("Exposure", \.exposure, range: -3...3, unit: "EV", precision: 2)
                slider("Temperature", \.temperature, range: 2000...12000, unit: "K", precision: 0)
                slider("Tint", \.tint, range: -150...150, unit: "", precision: 0)
                slider("Boost", \.boost, range: 0...1, unit: "", precision: 2)
                slider("Noise Reduction", \.noiseReduction, range: 0...1, unit: "", precision: 2)
                    .disabled(!settings.supportsNoiseReduction)
                    .help(settings.supportsNoiseReduction ? "Smooths grain, at the cost of fine detail"
                                                          : "Not available for this camera")
                HStack(spacing: 20) {
                    Toggle("Lens Correction", isOn: $settings.lensCorrection)
                        .disabled(!settings.supportsLensCorrection)
                        .help(settings.supportsLensCorrection ? "Removes the lens's distortion and vignetting"
                                                              : "This file has no lens profile")
                    Toggle("Highlight Recovery", isOn: $settings.highlightRecovery)
                        .disabled(!settings.supportsHighlightRecovery)
                        .help(settings.supportsHighlightRecovery ? "Brings back detail in bright areas the camera partly clipped"
                                                                 : "Not available for this camera")
                }
                .padding(.leading, 120)
                Toggle("Match Camera Preview", isOn: $settings.matchesPreview)
                    .help("Brings brightness, contrast and color close to the camera’s own picture. Off, the photo is as the RAW decoder has it")
                    .padding(.leading, 120)

                if waiting > 0 {
                    Toggle(waiting == 1 ? String(localized: "Use these settings for the RAW file still to come")
                                        : String(localized: "Use these settings for the \(waiting) RAW files still to come"), isOn: $forTheRest)
                        .help("They are developed without asking. What’s left as shot here, such as white balance, stays as shot in each")
                }

                PanelFooter {
                    Button("Reset") { settings.reset() }.disabled(settings.isAsShot)
                } buttons: {
                    Button { session.finishRawDevelop(nil) } label: { Text("Cancel").footerTitle() }.keyboardShortcut(.cancelAction)
                    // Imports, then opens the Camera Raw Filter on the new layer, as Photoshop opens a RAW in Camera Raw.
                    Button("Camera Raw…") { session.finishRawDevelop(settings, openingCameraRaw: true, forTheRest: forTheRest) }
                        .help("Import, then open the Camera Raw Filter")
                    Button { session.finishRawDevelop(settings, forTheRest: forTheRest) } label: { Text("Import").footerTitle() }
                        .keyboardShortcut(.defaultAction).buttonStyle(.studioPrimary)
                }
                .roundedControls()
            }
            .disabled(session.rawImporting)
        }
        .padding(24).fixedSize()
        .panelSurface()
        .toggleStyle(.studio)
        .interactiveDismissDisabled(session.rawImporting)
        .task(id: revision) { await refreshPreview() }
        .onChange(of: settings) { _, _ in revision += 1 }
        // The next photo's sheet opens with the same choice.
        .onChange(of: settings.matchesPreview) { _, matches in UserDefaults.standard.set(matches, forKey: Self.matchesPreviewKey) }
    }

    /// Develops a screen-sized copy. `task(id:)` cancels the previous one, so dragging a slider
    /// doesn't queue up a frame per pixel moved.
    private func refreshPreview() async {
        // Just enough to coalesce a burst of slider changes; the render itself is nearly free once
        // the file's filter is warm (see RawImporter.Queue).
        if revision > 0 { try? await Task.sleep(for: .milliseconds(60)) }
        guard !Task.isCancelled else { return }
        working = true
        defer { working = false }
        let file = url
        // The camera's own picture until the first develop is in: the match to it takes a second after launch.
        if preview == nil, settings.matchesPreview, let camera = await RawImporter.Queue.shared.cameraPreview(file, limit: 800), preview == nil { preview = camera }
        guard !Task.isCancelled else { return }
        let current = await RawImporter.Queue.shared.calibrated(settings, for: file)
        guard !Task.isCancelled else { return }
        let image = await RawImporter.Queue.shared.develop(file, settings: current, limit: 800)
        guard !Task.isCancelled else { return }
        if let image { preview = image }
        // Most are imported as they come: the full frame is developed meanwhile, for Import to find ready.
        if revision == 0, image != nil { await RawImporter.Queue.shared.prepare(file, settings: current) }
    }

    /// One setting's row: its slider and its number, typed into as well as read. A double-click on the knob goes back to
    /// what the camera had.
    private func slider(_ title: LocalizedStringResource, _ key: WritableKeyPath<RawDevelopSettings, Float>,
                        range: ClosedRange<Float>, unit: String, precision: Int) -> some View {
        var asShot = settings
        asShot.reset()
        let value = Binding(get: { settings[keyPath: key] }, set: { settings[keyPath: key] = $0 })
        let scale = pow(10, Double(precision))
        let shown = (Double(value.wrappedValue) * scale).rounded() / scale
        return HStack(spacing: 10) {
            Text(title).rowLabel(.body).frame(width: 110, alignment: .leading)
            // To the preview's right edge, with the field.
            AppSlider(value: value, in: range, reset: asShot[keyPath: key]).frame(width: 366)
                .accessibilityLabel(title)
            TypedNumberField(title: title, value: shown,
                             range: min(Double(range.lowerBound), shown)...max(Double(range.upperBound), shown),
                             decimals: precision, width: CompositorFieldStyle.sliderWidth, unit: unit, live: true) { value.wrappedValue = Float($0) }
        }
    }
}

extension View {
    func rawDevelopSheet(_ session: EditorSession) -> some View {
        sheet(isPresented: Binding(
            get: { session.showsRawDevelop },
            set: { if !$0 { session.finishRawDevelop(nil) } }
        )) {
            if let develop = session.rawDevelop {
                RawDevelopSheet(session: session, url: develop.url, settings: develop.settings, waiting: develop.raws.waiting)
            }
        }
    }
}
