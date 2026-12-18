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
    /// Setting up, the tools for working on what's set up, or looks: one at a time, as together they ran past the bottom
    /// of a laptop's screen.
    @State private var page = PortraitPanelPage.setUp
    /// The Looks page: which part is being chosen for, and each part's look, off where it has none.
    @State private var lookTarget = PortraitLookTarget.person
    @State private var personLook = ColorLookSettings()
    @State private var backgroundLook = { var look = ColorLookSettings(); look.look = "Muted Gray"; look.skinProtection = 70; return look }()
    @State private var personLookOn = true
    @State private var backgroundLookOn = true

    init(workspace: ProjectWorkspace, page: PortraitPanelPage = .setUp) {
        self.workspace = workspace
        _page = State(initialValue: page)
    }

    private var session: EditorSession { workspace.current.session }

    /// The pages' height, the same for each and whatever is switched on, as the panel is sized once when it opens.
    static let pageHeight: CGFloat = 490

    var body: some View {
        let session = self.session
        VStack(alignment: .leading, spacing: 14) {
            CompositorSegmentedPicker("Page", selection: $page, options: PortraitPanelPage.allCases) { Text($0.title) }
                .frame(maxWidth: .infinity)
            // The pages lie one over another, so changing page doesn't resize the panel.
            ZStack(alignment: .topLeading) {
                setUp(session)
                    .opacity(page == .setUp ? 1 : 0).disabled(page != .setUp).accessibilityHidden(page != .setUp)
                tools(session)
                    .opacity(page == .tools ? 1 : 0).disabled(page != .tools).accessibilityHidden(page != .tools)
                looks(session)
                    .opacity(page == .looks ? 1 : 0).disabled(page != .looks).accessibilityHidden(page != .looks)
            }
            .frame(height: Self.pageHeight, alignment: .top)
            // Room kept for it, as the panel is sized once when it opens.
            Text(session.brushError ?? "").font(.callout).foregroundStyle(.red).lineLimit(2)
                .frame(height: 30, alignment: .topLeading)
        }
        .padding(20)
        .frame(width: 400)
    }

    /// The layers a retouch starts from, set up in one go: a preset, or each part switched on, then Create.
    private func setUp(_ session: EditorSession) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                presetTile(.daily, "Everyday", symbol: "sun.max",
                           help: "Neutral gray for light and shade, the skin brushed smooth, and the inspection views")
                presetTile(.studio, "Studio", symbol: "camera.aperture",
                           help: "Frequency separation, neutral gray and dual curves for retouching by hand, and the inspection views")
            }
            ScrollView {
                PanelCard {
                    VStack(alignment: .leading, spacing: 8) {
                        PanelSwitchRow(isOn: $options.frequencySeparation, symbol: "square.3.layers.3d.down.right", tint: .blue,
                                       title: "Frequency Separation",
                                       note: "Low frequency for tone and color, high frequency for texture and blemishes (Linear Light)") {
                            radiusRow("Radius", auto: $autoFrequency, value: $frequencyRadius, range: 0.5...200,
                                      help: "The blur that splits them; Auto takes a 200th of the face’s width")
                        }
                        Divider()
                        PanelSwitchRow(isOn: $options.skinSmoothing, symbol: "sparkles", tint: .pink, title: "Skin Smoothing",
                                       note: "A smoothed copy behind a black mask: paint white where the skin should be smoothed") {
                            VStack(alignment: .leading, spacing: 6) {
                                radiusRow("Blemish Size", auto: $autoSmoothing, value: $smoothingRadius, range: 2...300,
                                          help: "About the size of what to smooth away; Auto takes a 60th of the face’s width")
                                sliderRow("Texture", value: $options.smoothing.texture, range: 0...100, unit: "%",
                                          help: "How much of the skin’s finest texture, its pores, stays")
                                sliderRow("Edges", value: $options.smoothing.threshold, range: 4...80, unit: "",
                                          help: "A change in lightness this strong (levels) is an edge to keep, such as an eye or a strand of hair; fainter ones are evened out")
                            }
                        }
                        Divider()
                        PanelSwitchRow(isOn: $options.neutralGray, symbol: "circle.lefthalf.filled", tint: .gray, title: "Neutral Gray",
                                       note: "50% gray in Soft Light: paint white to lighten, black to darken")
                        Divider()
                        PanelSwitchRow(isOn: $options.dualCurves, symbol: "point.topleft.down.to.point.bottomright.curvepath", tint: .orange,
                                       title: "Dual Curves", note: "A lightening and a darkening curve, each behind a black mask to paint on")
                        Divider()
                        PanelSwitchRow(isOn: $options.inspection, symbol: "eye", tint: .teal, title: "Inspection Layers",
                                       note: "Hidden black-and-white and color views, tuned to the face, for checking light and skin tone")
                    }
                }
            }
            .scrollIndicators(.automatic)
            HStack {
                if session.isProjectBusy { ProgressView().controlSize(.small) }
                Spacer()
                Button("Create") { create(in: session) }
                    .buttonStyle(.borderedProminent).controlSize(.large)
                    .disabled(!session.canBuildPortraitRetouch || options.isEmpty)
            }
        }
    }

    /// A preset as a tile: its name and the parts it switches on, lit while they're the ones on.
    private func presetTile(_ preset: PortraitRetouchOptions, _ title: LocalizedStringKey, symbol: String,
                            help: LocalizedStringKey) -> some View {
        let on = matches(preset)
        return Button { self.preset(preset) } label: {
            HStack(spacing: 8) {
                PanelIcon(symbol: symbol, tint: on ? .accentColor : .secondary, size: 26)
                VStack(alignment: .leading, spacing: 1) {
                    Text(title).font(.callout.weight(.semibold))
                    Text(parts(of: preset)).font(.caption2).foregroundStyle(.secondary).lineLimit(2)
                }
                Spacer(minLength: 0)
            }
            .padding(8)
            .frame(maxWidth: .infinity, minHeight: 52)
            .background(on ? Color.accentColor.opacity(0.12) : Color.primary.opacity(0.045),
                        in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(on ? Color.accentColor.opacity(0.6) : Color.primary.opacity(0.08), lineWidth: on ? 1 : 0.5)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(help)
    }

    /// The parts `preset` switches on are the ones on.
    private func matches(_ preset: PortraitRetouchOptions) -> Bool {
        options.frequencySeparation == preset.frequencySeparation && options.skinSmoothing == preset.skinSmoothing
            && options.neutralGray == preset.neutralGray && options.dualCurves == preset.dualCurves && options.inspection == preset.inspection
    }

    private func parts(of preset: PortraitRetouchOptions) -> String {
        [("Frequency Separation", preset.frequencySeparation), ("Skin Smoothing", preset.skinSmoothing), ("Neutral Gray", preset.neutralGray),
         ("Dual Curves", preset.dualCurves), ("Inspection Layers", preset.inspection)]
            .filter(\.1).map { $0.0.localized }.joined(separator: " · ")
    }

    /// The brush set up for each part, Liquify's tools and the inspection views.
    private func tools(_ session: EditorSession) -> some View {
        let names = PortraitRetouchNames.self
        let built = [names.grayMark, names.smoothingMark, names.lightenMark, names.darkenMark].contains { session.retouchLayer(marked: $0) != nil }
        let liquifying = session.tool == .blur && session.blurMode == .liquify
        return VStack(alignment: .leading, spacing: 12) {
            PanelCard("Brush", symbol: "paintbrush.pointed") {
                if built {
                    HStack(spacing: 8) {
                        brushTile("Dodge & Burn", symbol: "circle.lefthalf.filled", mark: names.grayMark, mask: false, session: session)
                            .help("The Brush on the neutral gray, soft at 6%: white lightens, X swaps to black, which darkens")
                        brushTile("Smooth Skin", symbol: "sparkles", mark: names.smoothingMark, mask: true, session: session)
                            .help("The Brush on the skin smoothing’s mask, soft at 30%: each stroke smooths a little more")
                        brushTile("Lighten Curve", symbol: "sun.max", mark: names.lightenMark, mask: true, session: session)
                        brushTile("Darken Curve", symbol: "moon", mark: names.darkenMark, mask: true, session: session)
                    }
                } else {
                    HStack(alignment: .firstTextBaseline) {
                        Text("Create the retouch layers on the Set Up page first; the brushes for them are here.")
                            .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 8)
                        Button("Set Up") { page = .setUp }
                    }
                }
            }
            PanelCard("Liquify", symbol: "hand.draw") {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: 5), spacing: 6) {
                    ForEach(LiquifyMode.allCases, id: \.self) { mode in
                        PanelTile(symbol: mode.symbol, title: mode.title, selected: liquifying && session.brushSettings.liquify == mode,
                                  height: 50) { session.selectLiquify(mode) }
                    }
                }
                .disabled(session.document == nil)
                .help("To freeze what shouldn’t move, as with Photoshop’s Freeze Mask, select what should first: everything outside the selection stays where it is")
                Button { session.beginFilter(.faceLiquify) } label: {
                    Label("Face-Aware Liquify…", systemImage: "face.smiling").frame(maxWidth: .infinity)
                }
                .controlSize(.large)
                .help("Finds the faces and reshapes their eyes, nose, mouth and face shape with sliders, without a brush")
                .disabled(!session.canAdjustColors || session.filterEdit != nil || session.hueSaturation != nil)
            }
            PanelCard("Inspect", symbol: "eye") {
                HStack(spacing: 8) {
                    PanelTile(symbol: "circle.righthalf.filled", title: "Black & White".localized, height: 46) {
                        session.toggleInspection(blackWhite: true)
                    }
                    .help("Shows or hides the black-and-white view, for light and dark patches")
                    PanelTile(symbol: "paintpalette", title: "Color".localized, height: 46) { session.toggleInspection(blackWhite: false) }
                        .help("Shows or hides the color view: even skin shows gray, redness red, a cast under the eyes blue")
                }
                .disabled(session.retouchLayer(marked: names.inspectionMark) == nil || !session.canEditLayers)
            }
        }
    }

    /// A look for the person and another for the background, each a Color Lookup layer behind its own mask.
    private func looks(_ session: EditorSession) -> some View {
        let isPerson = lookTarget == .person
        let look = Binding(get: { isPerson ? personLook : backgroundLook },
                           set: { if isPerson { personLook = $0 } else { backgroundLook = $0 } })
        let on = Binding(get: { isPerson ? personLookOn : backgroundLookOn },
                         set: { if isPerson { personLookOn = $0 } else { backgroundLookOn = $0 } })
        let applied = session.portraitLooks
        return VStack(alignment: .leading, spacing: 12) {
            CompositorSegmentedPicker("Apply To", selection: $lookTarget, options: PortraitLookTarget.allCases) { Text($0.title) }
                .frame(maxWidth: .infinity)
            PanelCard(isPerson ? "A look on the person" : "A look on the background",
                      symbol: isPerson ? "person.crop.circle" : "photo",
                      accessory: {
                          Toggle(isOn: on) { Text(isPerson ? "A look on the person" : "A look on the background") }
                              .toggleStyle(.switch).controlSize(.mini).labelsHidden()
                      }) {
                VStack(alignment: .leading, spacing: 10) {
                    ColorLookBrowser(settings: look, source: session.retouchPhotoLayer?.asset?.image)
                        .id(lookTarget)
                    sliderRow("Strength", value: look.amount, range: ColorLookSettings.range, unit: "%",
                              help: "How much of the look shows")
                    sliderRow("Skin Protection", value: look.skinProtection, range: ColorLookSettings.range, unit: "%",
                              help: "Keep skin tones their own color: they still take the look's light, but not the cast it gives everything else")
                        .disabled(ColorLook.recipe(look.wrappedValue.look)?.mono != nil)
                }
                .disabled(!on.wrappedValue)
                .opacity(on.wrappedValue ? 1 : 0.45)
            }
            HStack(alignment: .center) {
                Text("Each part is a Color Lookup layer with its own mask: double-click it to change the look, or paint its mask.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 8)
                if session.isProjectBusy { ProgressView().controlSize(.small) }
                Button(applied.person != nil || applied.background != nil ? "Update" : "Apply") {
                    Task {
                        await session.applyPortraitLooks(person: personLookOn ? personLook : nil,
                                                         background: backgroundLookOn ? backgroundLook : nil)
                    }
                }
                .buttonStyle(.borderedProminent).controlSize(.large)
                .disabled(!session.canBuildPortraitRetouch || session.retouchPhotoLayer == nil
                          || (!personLookOn && !backgroundLookOn && applied.person == nil && applied.background == nil))
            }
        }
        // What's in the project already, when there is something.
        .onChange(of: page) { _, page in
            guard page == .looks else { return }
            let applied = session.portraitLooks
            guard applied.person != nil || applied.background != nil else { return }
            // As the project has them: a part without a look stays off, so Update doesn't add one.
            if let person = applied.person { personLook = person }
            if let background = applied.background { backgroundLook = background }
            personLookOn = applied.person != nil
            backgroundLookOn = applied.background != nil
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

    private func radiusRow(_ title: LocalizedStringKey, auto: Binding<Bool>, value: Binding<Double>,
                           range: ClosedRange<Double>, help: LocalizedStringKey) -> some View {
        HStack(spacing: 8) {
            Text(title).frame(width: 84, alignment: .leading)
            Toggle("Auto", isOn: auto)
            TextField(title, value: Binding(get: { value.wrappedValue }, set: { value.wrappedValue = min(range.upperBound, max(range.lowerBound, $0)) }),
                      format: .number.precision(.fractionLength(0...1)))
                .frame(width: 56).textFieldStyle(.roundedBorder).multilineTextAlignment(.trailing)
                .unitSuffix("px")
                .disabled(auto.wrappedValue)
            Spacer(minLength: 0)
        }
        .help(help)
    }

    private func sliderRow(_ title: LocalizedStringKey, value: Binding<Double>, range: ClosedRange<Double>, unit: String,
                           help: LocalizedStringKey) -> some View {
        HStack(spacing: 8) {
            Text(title).frame(width: 84, alignment: .leading)
            AppSlider(value: value, in: range, step: 1)
            Text("\(Int(value.wrappedValue.rounded()))\(unit)").monospacedDigit().frame(width: 40, alignment: .trailing)
        }
        .help(help)
    }

    private func brushTile(_ title: String, symbol: String, mark: String, mask: Bool, session: EditorSession) -> some View {
        let layer = session.retouchLayer(marked: mark)
        return PanelTile(symbol: symbol, title: title.localized, height: 50) {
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
            // The service, set up in Settings › AI.
            PanelCard {
                HStack(spacing: 10) {
                    PanelIcon(symbol: "wand.and.stars", tint: store.selected == nil ? .orange : .purple, size: 30)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Service").font(.caption).foregroundStyle(.secondary)
                        Picker("Service", selection: Binding(get: { store.selectedID }, set: { store.selectedID = $0 })) {
                            if store.providers.isEmpty { Text("None").tag(UUID?.none) }
                            ForEach(store.providers) { Text($0.name).tag(Optional($0.id)) }
                        }
                        .labelsHidden().fixedSize()
                    }
                    Spacer(minLength: 8)
                    Button {
                        UserDefaults.standard.set(CompositorSettingsView.aiPage, forKey: CompositorSettingsView.pageKey)
                        openSettings()
                    } label: { Label("Settings", systemImage: "gearshape") }
                    .help("Add and set up AI services in Settings")
                }
            }
            // What to do, a tile each.
            HStack(spacing: 8) {
                ForEach(AIImageTask.allCases, id: \.self) { kind in
                    PanelTile(symbol: Self.symbol(kind), title: kind.title, selected: task == kind, height: 58) { task = kind }
                }
            }
            PanelCard {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(alignment: .top, spacing: 6) {
                        Image(systemName: "info.circle").foregroundStyle(.secondary)
                        Text(hint).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                    .font(.callout)
                    .frame(height: 40, alignment: .topLeading)
                    TextField(placeholder, text: $prompt, axis: .vertical)
                        .lineLimit(3, reservesSpace: true)
                        .textFieldStyle(.roundedBorder)
                    // How far to grow, for Expand; the room kept for the other tasks, as the panel is sized once.
                    expandOptions(session: session)
                        .opacity(task == .expand ? 1 : 0).disabled(task != .expand).accessibilityHidden(task != .expand)
                }
            }
            HStack(spacing: 8) {
                Stepper(value: $count, in: 1...4) { Text("Results: \(count)") }
                Spacer()
                if generation.isRunning {
                    ProgressView().controlSize(.small)
                    Button("Stop") { generation.stop() }.controlSize(.large)
                } else {
                    Button {
                        generation.start(task, prompt: prompt, count: count,
                                         expansion: AIEdges(top: top, left: left, bottom: bottom, right: right), session: session)
                    } label: { Label("Generate", systemImage: "sparkles") }
                    .buttonStyle(.borderedProminent).controlSize(.large)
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
            .font(.callout).lineLimit(2).frame(height: 32, alignment: .topLeading)
            results(session: session)
            Text(privacy(store.selected)).font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(20)
        .frame(width: 420)
    }

    private static func symbol(_ task: AIImageTask) -> String {
        switch task {
        case .remove: "eraser"
        case .fill: "sparkles"
        case .background: "person.crop.rectangle"
        case .expand: "arrow.up.left.and.arrow.down.right"
        }
    }

    /// Expand's four edges and its presets.
    private func expandOptions(session: EditorSession) -> some View {
        HStack(alignment: .bottom, spacing: 8) {
            edge("Top", $top)
            edge("Bottom", $bottom)
            edge("Left", $left)
            edge("Right", $right)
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
        }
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
                .frame(width: 58).textFieldStyle(.roundedBorder).multilineTextAlignment(.trailing)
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

    /// The results as thumbnails, the one in use outlined; before any, a place saying where they'll be.
    private func results(session: EditorSession) -> some View {
        let generation = self.generation
        let shape = RoundedRectangle(cornerRadius: 8, style: .continuous)
        return Group {
            if generation.thumbnails.isEmpty {
                VStack(spacing: 6) {
                    Image(systemName: "photo.on.rectangle.angled").font(.title2).foregroundStyle(.tertiary)
                    Text("Results show here: click one to use it.").font(.caption).foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity).frame(height: 88)
                .overlay { shape.strokeBorder(Color.primary.opacity(0.15), style: StrokeStyle(lineWidth: 1, dash: [4, 3])) }
            } else {
                HStack(spacing: 8) {
                    ForEach(0..<4, id: \.self) { index in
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
    }
}

/// The Portrait Retouch panel's pages.
enum PortraitPanelPage: String, CaseIterable {
    case setUp = "Set Up", tools = "Tools", looks = "Looks"
    var title: String { rawValue.localized }
}

/// What a look on the Portrait Retouch panel's Looks page goes on.
enum PortraitLookTarget: String, CaseIterable {
    case person = "Person", background = "Background"
    var title: String { rawValue.localized }
}
