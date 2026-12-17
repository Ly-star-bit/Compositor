import AppKit
import SwiftUI

/// The Retouch menu's two panels, one each for the app: they work on whichever project is in front.
@MainActor enum RetouchPanels {
    private static let portrait = FloatingPanelController(name: "PortraitRetouch")
    private static let ai = FloatingPanelController(name: "AIPanel")

    // Each has a close button: neither has a Cancel or Done to close it by, as the edit dialogs do.
    static func showPortrait(_ workspace: ProjectWorkspace) {
        portrait.show(title: String(localized: "Portrait Retouch"), content: PortraitRetouchPanel(workspace: workspace),
                      showsCloseButton: true)
    }

    static func showAI(_ workspace: ProjectWorkspace) {
        ai.show(title: String(localized: "AI"), content: AIPanel(workspace: workspace), showsCloseButton: true)
    }

    /// Whether `window` is one of these panels: ⌘W closes the panel then, as it does Settings, not the project behind it.
    static func contains(_ window: NSWindow) -> Bool {
        window.identifier == portrait.identifier || window.identifier == ai.identifier
    }
}

/// Sets up a portrait retouch in one go, then gets the brush ready for each part of it: the layers a retoucher builds
/// by hand before starting (frequency separation, skin smoothing behind a black mask, neutral gray, dual curves and the
/// inspection views), and Liquify's tools.
struct PortraitRetouchPanel: View {
    let workspace: ProjectWorkspace
    @State private var options = PortraitRetouchOptions.daily
    @State private var autoFrequency = true
    @State private var frequencyRadius = 5.0
    @State private var autoSmoothing = true
    @State private var smoothingRadius = 15.0
    /// Setting up, or the tools for working on what's set up: one at a time, as both together ran past the bottom of a
    /// laptop's screen.
    @State private var page = PortraitPanelPage.setUp

    private var session: EditorSession { workspace.current.session }

    var body: some View {
        let session = self.session
        VStack(alignment: .leading, spacing: 12) {
            CompositorSegmentedPicker("Page", selection: $page, options: PortraitPanelPage.allCases) { Text($0.title) }
            // The pages lie one over another, so changing page doesn't resize the panel.
            ZStack(alignment: .topLeading) {
                setUp(session)
                    .opacity(page == .setUp ? 1 : 0).disabled(page != .setUp).accessibilityHidden(page != .setUp)
                tools(session)
                    .opacity(page == .tools ? 1 : 0).disabled(page != .tools).accessibilityHidden(page != .tools)
            }
            // Room kept for it, as the panel is sized once when it opens.
            Text(session.brushError ?? "").font(.callout).foregroundStyle(.red).lineLimit(2)
                .frame(height: 32, alignment: .topLeading)
        }
        .padding(20)
        .frame(width: 400)
    }

    /// The layers a retouch starts from, set up in one go.
    private func setUp(_ session: EditorSession) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Spacer()
                Button("Everyday") { preset(.daily) }
                    .help("Neutral gray for light and shade, the skin brushed smooth, and the inspection views")
                Button("Studio") { preset(.studio) }
                    .help("Frequency separation, neutral gray and dual curves for retouching by hand, and the inspection views")
            }
            module($options.frequencySeparation, "Frequency Separation",
                   note: "Low frequency for tone and color, high frequency for texture and blemishes (Linear Light)")
            radiusRow("Radius", auto: $autoFrequency, value: $frequencyRadius, range: 0.5...200,
                      help: "The blur that splits them; Auto takes a 200th of the face’s width")
                .disabled(!options.frequencySeparation)
            module($options.skinSmoothing, "Skin Smoothing",
                   note: "A smoothed copy behind a black mask: paint white where the skin should be smoothed")
            Group {
                radiusRow("Blemish Size", auto: $autoSmoothing, value: $smoothingRadius, range: 2...300,
                          help: "About the size of what to smooth away; Auto takes a 60th of the face’s width")
                sliderRow("Texture", value: $options.smoothing.texture, range: 0...100, unit: "%",
                          help: "How much of the skin’s finest texture, its pores, stays")
                sliderRow("Edges", value: $options.smoothing.threshold, range: 4...80, unit: "",
                          help: "A change in lightness this strong (levels) is an edge to keep, such as an eye or a strand of hair; fainter ones are evened out")
            }
            .disabled(!options.skinSmoothing)
            module($options.neutralGray, "Neutral Gray", note: "50% gray in Soft Light: paint white to lighten, black to darken")
            module($options.dualCurves, "Dual Curves", note: "A lightening and a darkening curve, each behind a black mask to paint on")
            module($options.inspection, "Inspection Layers",
                   note: "Hidden black-and-white and color views, tuned to the face, for checking light and skin tone")
            HStack {
                if session.isProjectBusy { ProgressView().controlSize(.small) }
                Spacer()
                Button("Create") { create(in: session) }
                    .buttonStyle(.borderedProminent)
                    .disabled(!session.canBuildPortraitRetouch || options.isEmpty)
            }
        }
    }

    /// The brush set up for each part, Liquify's tools and the inspection views.
    private func tools(_ session: EditorSession) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Brush").font(.headline)
            HStack {
                brushButton("Dodge & Burn", mark: PortraitRetouchNames.grayMark, mask: false, session: session)
                    .help("The Brush on the neutral gray, soft at 6%: white lightens, X swaps to black, which darkens")
                brushButton("Smooth Skin", mark: PortraitRetouchNames.smoothingMark, mask: true, session: session)
                    .help("The Brush on the skin smoothing’s mask, soft at 30%: each stroke smooths a little more")
            }
            HStack {
                brushButton("Lighten Curve", mark: PortraitRetouchNames.lightenMark, mask: true, session: session)
                brushButton("Darken Curve", mark: PortraitRetouchNames.darkenMark, mask: true, session: session)
            }
            Text("Liquify").font(.headline)
            // Liquify's ten tools in a row, each named by its tooltip.
            HStack(spacing: 4) {
                ForEach(LiquifyMode.allCases, id: \.self) { mode in
                    Button { session.selectLiquify(mode) } label: { Image(systemName: mode.symbol).frame(width: 16, height: 16) }
                        .help(mode.title)
                        .accessibilityLabel(mode.title)
                }
            }
            .disabled(session.document == nil)
            .help("To freeze what shouldn’t move, as with Photoshop’s Freeze Mask, select what should first: everything outside the selection stays where it is")
            Button { session.beginFilter(.faceLiquify) } label: { Label("Face-Aware Liquify…", systemImage: "face.smiling") }
                .help("Finds the faces and reshapes their eyes, nose, mouth and face shape with sliders, without a brush")
                .disabled(!session.canAdjustColors || session.filterEdit != nil || session.hueSaturation != nil)
            Text("Inspect").font(.headline)
            HStack {
                Button("Black & White") { session.toggleInspection(blackWhite: true) }
                    .help("Shows or hides the black-and-white view, for light and dark patches")
                Button("Color") { session.toggleInspection(blackWhite: false) }
                    .help("Shows or hides the color view: even skin shows gray, redness red, a cast under the eyes blue")
            }
            .disabled(session.retouchLayer(marked: PortraitRetouchNames.inspectionMark) == nil || !session.canEditLayers)
        }
    }

    private func preset(_ preset: PortraitRetouchOptions) {
        var next = preset
        next.smoothing = options.smoothing
        options = next
    }

    private func create(in session: EditorSession) {
        var options = options
        options.frequencyRadius = autoFrequency ? nil : frequencyRadius
        options.smoothing.radius = autoSmoothing ? nil : smoothingRadius
        Task {
            await session.buildPortraitRetouch(options)
            // Built: on to the tools for working on it.
            if session.brushError == nil { page = .tools }
        }
    }

    private func module(_ isOn: Binding<Bool>, _ title: LocalizedStringKey, note: LocalizedStringKey) -> some View {
        Toggle(isOn: isOn) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                Text(note).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func radiusRow(_ title: LocalizedStringKey, auto: Binding<Bool>, value: Binding<Double>,
                           range: ClosedRange<Double>, help: LocalizedStringKey) -> some View {
        HStack(spacing: 8) {
            Text(title).frame(width: 96, alignment: .leading)
            Toggle("Auto", isOn: auto)
            TextField(title, value: Binding(get: { value.wrappedValue }, set: { value.wrappedValue = min(range.upperBound, max(range.lowerBound, $0)) }),
                      format: .number.precision(.fractionLength(0...1)))
                .frame(width: 56).textFieldStyle(.roundedBorder).multilineTextAlignment(.trailing)
                .unitSuffix("px")
                .disabled(auto.wrappedValue)
            Spacer(minLength: 0)
        }
        .padding(.leading, 22)
        .help(help)
    }

    private func sliderRow(_ title: LocalizedStringKey, value: Binding<Double>, range: ClosedRange<Double>, unit: String,
                           help: LocalizedStringKey) -> some View {
        HStack(spacing: 8) {
            Text(title).frame(width: 96, alignment: .leading)
            AppSlider(value: value, in: range, step: 1)
            Text("\(Int(value.wrappedValue.rounded()))\(unit)").monospacedDigit().frame(width: 40, alignment: .trailing)
        }
        .padding(.leading, 22)
        .help(help)
    }

    private func brushButton(_ title: LocalizedStringKey, mark: String, mask: Bool, session: EditorSession) -> some View {
        let layer = session.retouchLayer(marked: mark)
        return Button(title) {
            if let layer { session.setUpRetouchBrush(on: layer.id, mask: mask) }
        }
        .disabled(layer == nil || !session.canEditLayers)
    }
}

/// Generative edits through an AI service the person has set up in Settings › AI: objects removed, a selection filled
/// from a description, the background replaced, or the canvas grown. A result goes in as a new layer whose mask shows it
/// only where it belongs, over the active layer; the other results stay a click away.
struct AIPanel: View {
    let workspace: ProjectWorkspace
    @State private var task = AIImageTask.remove
    @State private var prompt = ""
    @State private var count = 2
    @State private var top = 0
    @State private var left = 0
    @State private var bottom = 0
    @State private var right = 0
    @Environment(\.openSettings) private var openSettings
    private var generation: AIGeneration { AIGeneration.shared }
    private var store: AIProviderStore { AIProviderStore.shared }
    private var session: EditorSession { workspace.current.session }

    var body: some View {
        let session = self.session, generation = self.generation, store = self.store
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Text("Service").frame(width: 64, alignment: .leading)
                Picker("Service", selection: Binding(get: { store.selectedID }, set: { store.selectedID = $0 })) {
                    if store.providers.isEmpty { Text("None").tag(UUID?.none) }
                    ForEach(store.providers) { Text($0.name).tag(Optional($0.id)) }
                }
                .labelsHidden()
                Button {
                    UserDefaults.standard.set(CompositorSettingsView.aiPage, forKey: CompositorSettingsView.pageKey)
                    openSettings()
                } label: { Image(systemName: "gearshape") }
                .help("Add and set up AI services in Settings")
            }
            CompositorSegmentedPicker("Task", selection: $task, options: AIImageTask.allCases) { Text($0.title) }
            Text(hint).font(.callout).foregroundStyle(.secondary)
                .frame(height: 44, alignment: .topLeading).fixedSize(horizontal: false, vertical: true)
            TextField(placeholder, text: $prompt, axis: .vertical)
                .lineLimit(3, reservesSpace: true)
                .textFieldStyle(.roundedBorder)
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 8) {
                    Text("Grow").frame(width: 64, alignment: .leading)
                    Menu("Presets") {
                        Button("Each Side by a Quarter") { grow(each: 0.25, session: session) }
                        Divider()
                        Button("To 16:9") { grow(toAspect: 16.0 / 9, session: session) }
                        Button("To 3:2") { grow(toAspect: 3.0 / 2, session: session) }
                        Button("To 1:1") { grow(toAspect: 1, session: session) }
                        Button("To 4:5") { grow(toAspect: 4.0 / 5, session: session) }
                        Button("To 9:16") { grow(toAspect: 9.0 / 16, session: session) }
                    }
                    .fixedSize()
                    Spacer()
                }
                HStack(spacing: 8) {
                    edge("Top", $top)
                    edge("Bottom", $bottom)
                    edge("Left", $left)
                    edge("Right", $right)
                }
            }
            .disabled(task != .expand)
            .opacity(task == .expand ? 1 : 0.5)
            HStack(spacing: 8) {
                Stepper(value: $count, in: 1...4) { Text("Results: \(count)") }
                Spacer()
                if generation.isRunning {
                    ProgressView().controlSize(.small)
                    Button("Stop") { generation.stop() }
                } else {
                    Button("Generate") {
                        generation.start(task, prompt: prompt, count: count,
                                         expansion: AIEdges(top: top, left: left, bottom: bottom, right: right), session: session)
                    }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.return, modifiers: .command)
                    .disabled(session.document == nil || store.selected == nil)
                }
            }
            Group {
                if let error = generation.error {
                    Text(error).foregroundStyle(.red)
                } else {
                    Text(generation.status).foregroundStyle(.secondary)
                }
            }
            .font(.callout).lineLimit(3).frame(height: 36, alignment: .topLeading)
            results(session: session)
            Text(privacy(store.selected)).font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(20)
        .frame(width: 420)
    }

    private var hint: String {
        switch task {
        case .remove: String(localized: "Select what to remove, with the Lasso or the Magic tool’s Object mode, a little past its edge. Describing what belongs there is optional.")
        case .fill: String(localized: "Select where, then describe what to put there.")
        case .background: String(localized: "Describe the new background. The subject is found for you, or select the background yourself.")
        case .expand: String(localized: "Choose how far to grow each side; the new border is filled to match.")
        }
    }

    private var placeholder: String {
        switch task {
        case .remove: String(localized: "Optional: what should be there instead")
        case .fill: String(localized: "What to generate, e.g. “a small wooden boat on the water”")
        case .background: String(localized: "The new background, e.g. “a sunlit café terrace in Paris, shallow depth of field”")
        case .expand: String(localized: "Optional: what the wider scene holds")
        }
    }

    private func privacy(_ config: AIProviderConfig?) -> String {
        guard let config else { return String(localized: "Add an AI service in Settings › AI to start.") }
        return String(localized: "The area being edited is sent to \(config.name) only when you click Generate. Results go in as a new layer with a mask, so nothing underneath changes.")
    }

    private func edge(_ title: LocalizedStringKey, _ value: Binding<Int>) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            TextField(title, value: Binding(get: { value.wrappedValue }, set: { value.wrappedValue = min(20_000, max(0, $0)) }),
                      format: .number)
                .frame(width: 70).textFieldStyle(.roundedBorder).multilineTextAlignment(.trailing)
                .unitSuffix("px")
        }
    }

    private func grow(each share: Double, session: EditorSession) {
        guard let document = session.document else { return }
        let x = Int((Double(document.width) * share).rounded()), y = Int((Double(document.height) * share).rounded())
        (top, bottom, left, right) = (y, y, x, x)
    }

    /// Grows the shorter way, evenly on both sides, until the canvas is `aspect` (width over height).
    private func grow(toAspect aspect: Double, session: EditorSession) {
        guard let document = session.document else { return }
        let width = Double(document.width), height = Double(document.height)
        if width / height < aspect {
            let extra = Int((height * aspect - width).rounded())
            (top, bottom, left, right) = (0, 0, extra / 2, extra - extra / 2)
        } else {
            let extra = Int((width / aspect - height).rounded())
            (top, bottom, left, right) = (extra / 2, extra - extra / 2, 0, 0)
        }
    }

    private func results(session: EditorSession) -> some View {
        let generation = self.generation
        return HStack(spacing: 8) {
            ForEach(0..<4, id: \.self) { index in
                let shape = RoundedRectangle(cornerRadius: 6, style: .continuous)
                ZStack {
                    shape.fill(.quaternary)
                    if generation.thumbnails.indices.contains(index) {
                        Image(decorative: generation.thumbnails[index], scale: 1)
                            .resizable().scaledToFit()
                            .clipShape(shape)
                    }
                }
                .frame(width: 88, height: 88)
                .overlay {
                    if generation.chosen == index { shape.strokeBorder(Color.accentColor, lineWidth: 2) }
                }
                .contentShape(shape)
                .onTapGesture {
                    guard generation.thumbnails.indices.contains(index) else { return }
                    Task { await generation.choose(index, session: session) }
                }
                .accessibilityLabel(Text("Result \(index + 1)"))
            }
        }
    }
}

/// The Portrait Retouch panel's two pages.
enum PortraitPanelPage: String, CaseIterable {
    case setUp = "Set Up", tools = "Tools"
    var title: String { rawValue.localized }
}
