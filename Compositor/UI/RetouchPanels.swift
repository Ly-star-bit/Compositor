import AppKit
import Combine
import SwiftUI
import UniformTypeIdentifiers

/// The Retouch menu's two panels, one each for the app: they work on whichever project is in front.
@MainActor enum RetouchPanels {
    private static let portrait = FloatingPanelController(name: "PortraitRetouch")
    private static let ai = FloatingPanelController(name: "AIPanel")
    private static let frequency = FloatingPanelController(name: "FrequencyPreview")

    // Each has a close button: neither has a Cancel or Done to close it by, as the edit dialogs do.
    static func showPortrait(_ workspace: ProjectWorkspace) {
        portrait.show(title: String(localized: "Portrait Retouch"), content: PortraitRetouchPanel(workspace: workspace),
                      showsCloseButton: true)
    }

    /// Frequency Separation's radius dialog, from the Retouch menu: a live preview of the low and high layers before
    /// the two are made, around the largest face of the photo in front.
    static func showFrequencyPreview(_ workspace: ProjectWorkspace) {
        let session = workspace.current.session
        guard session.canBuildPortraitRetouch, session.retouchPhotoLayer?.asset?.image != nil else { NSSound.beep(); return }
        let model = FrequencyPreviewModel(session: session, auto: true, radius: 5)
        frequency.show(title: String(localized: "Frequency Separation Preview"),
                       content: FrequencyPreviewDialog(model: model, session: session, close: { frequency.close() }),
                       placement: .besideOthers, showsCloseButton: true)
    }

    static func showAI(_ workspace: ProjectWorkspace) {
        ai.show(title: String(localized: "AI"), content: AIPanel(workspace: workspace), showsCloseButton: true)
    }

    /// Whether `window` is one of these panels: ⌘W closes the panel then, as it does Settings, not the project behind it.
    static func contains(_ window: NSWindow) -> Bool {
        window.identifier == portrait.identifier || window.identifier == ai.identifier
            || window.identifier == frequency.identifier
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
    /// Frequency Separation's radius with a live preview of the two layers it will make.
    @State private var frequencyPreview: FrequencyPreviewModel?
    /// The blemish size to go to when Auto is switched off.
    @State private var smoothingRadius = 15.0
    /// Setting up, the tools for working on what's set up, or looks: one at a time, as together they ran past the bottom
    /// of a laptop's screen.
    @State private var page = PortraitPanelPage.auto
    /// What the Auto, Pro and Makeup pages and Background Blur are set to, as the project has them.
    @StateObject private var state: PortraitPanelState
    /// A Pro slider is being dragged: its changes make one undo step.
    @State private var tuning = false
    @ObservedObject private var store = PortraitRecipeStore.shared
    @StateObject private var batch = PortraitBatch()
    @ObservedObject private var autoReport = AutoPortraitReport.shared
    @ObservedObject private var blurReport = BackgroundBlurReport.shared
    /// A drag in a color picker as one undo step: open from its first change until the color has been still for a moment
    /// (a picker doesn't say when a drag ends).
    @State private var colorEdit: Task<Void, Never>?
    /// The Recipes page: the name a look is saved under, what goes in it, the recipe a batch uses, and its files.
    @State private var recipeName = ""
    @State private var keepAuto = true
    @State private var keepMakeup = true
    @State private var keepBlur = true
    @State private var keepLooks = true
    @State private var keepGrade = true
    @State private var keepFaceShape = false
    /// A saved look's versions for women, men and children: whether it has them, and how much each takes.
    @State private var keepVariants = true
    @State private var variants = VariantRecipe.starting
    @State private var variantKind = PersonKind.man
    @State private var showsVariants = false
    @State private var chosenRecipe = ""
    @State private var batchFiles: [URL] = []
    @State private var batchFolder: URL?
    @State private var batchOutput = BatchOutput.jpeg
    /// Who the people in the batch's photos are, and in the photos where they are someone else.
    @State private var batchEveryone: PersonKind?
    @State private var batchPeople: [URL: PersonKind?] = [:]
    @State private var recipeMessage: String?
    /// The Looks page: which part is being chosen for, and each part's look, off where it has none.
    @State private var lookTarget = PortraitLookTarget.person
    @State private var personLook = ColorLookSettings()
    // No skin protection behind the person: their mask keeps the look off them already, and protection would only hold
    // back warm wood, walls and sand.
    @State private var backgroundLook = Self.backgroundStart
    private static let backgroundStart = { var look = ColorLookSettings(); look.look = "Muted Gray"; look.skinProtection = 0; return look }()
    @State private var personLookOn = true
    @State private var backgroundLookOn = true

    init(workspace: ProjectWorkspace, page: PortraitPanelPage = .auto) {
        self.workspace = workspace
        _page = State(initialValue: page)
        _state = StateObject(wrappedValue: PortraitPanelState(reading: workspace.current.session))
    }

    private var session: EditorSession { workspace.current.session }

    private var auto: AutoPortraitOptions { state.auto }
    private var makeup: MakeupOptions { state.makeup }
    /// What the controls are bound to: a change made here goes to the project's layers too, which reading them back does not.
    private var autoEdits: Binding<AutoPortraitOptions> {
        Binding(get: { state.auto }, set: { state.change($0, in: session, standalone: !tuning) })
    }
    private var makeupEdits: Binding<MakeupOptions> {
        Binding(get: { state.makeup }, set: { state.change($0, in: session, standalone: !tuning) })
    }

    /// The pages' height, the same for each and whatever is switched on, as the panel is sized once when it opens.
    static let pageHeight: CGFloat = 490

    var body: some View {
        let session = self.session
        VStack(alignment: .leading, spacing: 14) {
            // Two rows of tabs: seven pages don't fit one segmented row at the panel's width.
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: 4), spacing: 6) {
                ForEach(PortraitPanelPage.allCases, id: \.self) { tab in
                    Button { page = tab } label: {
                        Text(tab.title).font(.callout.weight(page == tab ? .semibold : .regular)).lineLimit(1).minimumScaleFactor(0.8)
                            .frame(maxWidth: .infinity, minHeight: 26)
                            .background(page == tab ? Color.accentColor.opacity(0.18) : Color.primary.opacity(0.05),
                                        in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(page == tab ? .isSelected : [])
                }
            }
            // Only the page shown is built: seven pages at once made opening the panel wait on all of them.
            Group {
                switch page {
                case .auto: autoPage(session)
                case .pro: proPage(session)
                case .recipes: recipesPage(session)
                case .makeup: makeupPage(session)
                case .setUp: setUp(session)
                case .tools: tools(session)
                case .looks: looks(session)
                }
            }
            .frame(height: Self.pageHeight, alignment: .top)
            HoldToCompare(session: session)
            // Room kept for it, as the panel is sized once when it opens.
            Text(session.brushError ?? "").font(.callout).foregroundStyle(.red).lineLimit(2)
                .frame(height: 30, alignment: .topLeading)
        }
        .padding(20)
        .frame(width: 400)
        // The layers are what the sliders show: read again whenever the page changes, and when an undo, the Layers panel or
        // another project in front has changed them.
        .onChange(of: page) { state.read(session) }
        .onChange(of: session.retouchState) { state.read(session) }
        // The faces, for the pages that list them: looked for once in a photo, after it has been still for a moment.
        .task(id: faceSearch(session)) {
            guard faceSearch(session) != nil, session.portraitPeople == nil, (try? await Task.sleep(for: .milliseconds(250))) != nil else { return }
            await session.findPortraitFaces()
        }
        .sheet(item: $frequencyPreview) { model in
            FrequencyPreviewSheet(model: model) { radius, auto in
                frequencyPreview = nil
                createFrequency(in: session, radius: radius, auto: auto)
            } onCancel: {
                frequencyPreview = nil
            }
        }
    }

    /// One click: the faces found, skin smoothed, tone evened, eyes, teeth and lips brightened, each a layer behind its
    /// own mask. The strength can be changed afterwards without working it out again; anything else is the other pages.
    private func autoPage(_ session: EditorSession) -> some View {
        let built = session.hasAutoPortrait
        return ScrollView { VStack(alignment: .leading, spacing: 12) {
            PanelCard {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 10) {
                        Button { runAuto(session, rebuild: false) } label: {
                            Label(built ? "Update Auto Portrait" : "Auto Portrait", systemImage: "wand.and.stars").frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.borderedProminent).controlSize(.large)
                        .disabled(!session.canBuildPortraitRetouch || session.retouchPhotoLayer == nil)
                        .help(built ? "Finds the faces again and adds the parts switched on since. Masks you painted, opacities and curves stay as they are; a part switched off is hidden, not removed."
                              : "Finds the faces and retouches skin, eyes, teeth and lips in one go, as layers you can still change")
                        if built {
                            Button { runAuto(session, rebuild: true) } label: { Image(systemName: "arrow.counterclockwise") }
                                .buttonStyle(.bordered).controlSize(.large)
                                .disabled(!session.canBuildPortraitRetouch || session.retouchPhotoLayer == nil)
                                .help("Rebuild from scratch: finds the faces again and replaces every part, masks you painted included")
                                .accessibilityLabel("Rebuild from Scratch")
                        }
                        if session.isProjectBusy { ProgressView().controlSize(.small) }
                    }
                    HStack(spacing: 8) {
                        Text("Strength").frame(width: 84, alignment: .leading)
                        AppSlider(value: autoEdits.strength, in: 0...100, step: 1, reset: AutoPortraitOptions().strength) { editing in
                            tuning = editing
                            if editing { session.beginEdit(String(localized: "Auto Portrait Strength")) } else { session.endEdit() }
                        }
                        .accessibilityLabel("Strength")
                        number(autoEdits.strength, 0...100, unit: "%")
                    }
                    .help("How far every part goes; changing it needs no recalculation")
                    if let note = autoReport.note { Text(note).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
                    CompositorSegmentedPicker("Style", selection: autoEdits.style, options: AutoPortraitStyle.allCases) { Text($0.title) }
                        .frame(maxWidth: .infinity)
                }
            }
            PanelCard("Parts", symbol: "checklist") {
                LazyVGrid(columns: [GridItem(.flexible(), alignment: .leading), GridItem(.flexible(), alignment: .leading)], spacing: 8) {
                    Toggle("Skin Smoothing", isOn: autoEdits.smoothing)
                    Toggle("Even Tone", isOn: autoEdits.tone)
                    Toggle("Skin Glow", isOn: autoEdits.glow)
                    Toggle("Eyes", isOn: autoEdits.eyes)
                    Toggle("Teeth", isOn: autoEdits.teeth)
                    Toggle("Lips", isOn: autoEdits.lips)
                    Toggle("Blemishes", isOn: autoEdits.blemishes)
                    Toggle("Brows", isOn: autoEdits.brows)
                    Toggle("Contouring", isOn: autoEdits.dimension)
                    Toggle("Catch Lights", isOn: autoEdits.catchLight)
                    Toggle("Relight", isOn: autoEdits.relight)
                    Toggle("De-shine", isOn: autoEdits.deShine)
                    Toggle("Pores", isOn: autoEdits.pores)
                    Toggle("Wrinkles", isOn: autoEdits.wrinkles)
                    Toggle("Skin Tone", isOn: autoEdits.skinTone)
                }
                .toggleStyle(.checkbox)
            }
            PanelCard("Body Skin", symbol: "figure.arms.open") {
                VStack(alignment: .leading, spacing: 6) {
                    bodyRow(session, .bodySmoothing, "Skin Smoothing", autoEdits.bodySmoothing)
                    bodyRow(session, .bodyTone, "Even Tone", autoEdits.bodyTone)
                    Text("Ears, neck, chest, arms and hands, more gently than the face. If something else comes with them, such as a cup of the skin’s own color, paint it out of the mask on the Pro page.")
                        .font(.caption2).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
            facesCard(session)
            PanelCard("Result", symbol: "slider.horizontal.below.rectangle") {
                HStack(spacing: 8) {
                    PanelTile(symbol: session.isAutoPortraitShown || !built ? "eye.slash" : "eye",
                              title: (session.isAutoPortraitShown || !built ? "Show Original" : "Show Retouched").localized, height: 46) {
                        session.toggleAutoPortrait()
                    }
                    .help("Hides or shows the retouch, to compare with the photo as it was")
                    PanelTile(symbol: "trash", title: "Remove".localized, height: 46) { session.removeAutoPortrait() }
                }
                .disabled(!built || !session.canEditLayers)
                Text("Each part is a layer with its own mask in the Auto Portrait folder: repaint a mask, change its opacity or edit it like any layer. The Tools page has the brushes.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .padding(.trailing, 4) }
        .scrollIndicators(.automatic)
    }

    /// Each part on its own: how much of it, how it's shaped, and the brush to paint where it goes. They change the layers
    /// the Auto page made, as they're moved; a part that isn't there yet is made by turning it on there and redoing.
    private func proPage(_ session: EditorSession) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                if !session.hasAutoPortrait {
                    Text("Make the Auto Portrait first: these controls tune what it made, part by part.")
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                PanelCard("Skin", symbol: "face.dashed") {
                    proPart(session, .smoothing, "Skin Smoothing", symbol: "sparkles")
                    proPart(session, .blemishes, "Blemishes", symbol: "bandage")
                    proPart(session, .tone, "Even Tone", symbol: "drop.halffull")
                    proPart(session, .pores, "Pores", symbol: "circle.dotted")
                    proPart(session, .wrinkles, "Wrinkles", symbol: "waveform.path", extra: [("Lift", \.wrinkleLift, 0...40)])
                    proPart(session, .deShine, "De-shine", symbol: "drop", extra: [("Depth", \.deShineDepth, 0...40)])
                    proPart(session, .glow, "Skin Glow", symbol: "sun.max", extra: [("Lift", \.glowLift, 0...40)])
                    proPart(session, .skinTone, "Skin Tone", symbol: "thermometer.sun",
                            extra: [("Fair", \.skinFair, -100...100), ("Warmth", \.skinWarmth, -100...100)])
                    Text("Skin Tone works on the face and on the body’s skin: fairer or more tanned, warmer or cooler.")
                        .font(.caption2).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                PanelCard("Body Skin", symbol: "figure.arms.open") {
                    proPart(session, .bodySmoothing, "Skin Smoothing", symbol: "sparkles")
                    proPart(session, .bodyTone, "Even Tone", symbol: "drop.halffull")
                }
                PanelCard("Eyes", symbol: "eye") {
                    proPart(session, .eyeWhites, "Eye Whites", symbol: "eye",
                            extra: [("Brighten", \.eyeWhitesLift, 0...50), ("Veins", \.eyeVeins, 0...30)])
                    proPart(session, .catchLight, "Catch Lights", symbol: "sparkle", extra: [("Lift", \.catchLightLift, 0...100)])
                    proPart(session, .irises, "Irises", symbol: "circle.circle", extra: [("Contrast", \.irisContrast, 0...40)])
                    proPart(session, .underEyes, "Under Eyes", symbol: "moon", extra: [("Lift", \.underEyeLift, 0...50)])
                    proPart(session, .brows, "Brows", symbol: "scribble", extra: [("Depth", \.browDepth, 0...50)])
                }
                PanelCard("Mouth", symbol: "mouth") {
                    proPart(session, .teeth, "Teeth", symbol: "sparkle",
                            extra: [("Brighten", \.teethLift, 0...50), ("Yellow", \.teethYellow, 0...40)])
                    proPart(session, .lips, "Lips", symbol: "heart",
                            extra: [("Contrast", \.lipsContrast, 0...30), ("Red", \.lipsRed, 0...40), ("Depth", \.lipsDepth, 0...30)])
                }
                PanelCard("Face", symbol: "person.crop.square") {
                    proPart(session, .highlights, "Highlights", symbol: "light.max", extra: [("Lift", \.highlightLift, 0...40)])
                    proPart(session, .contour, "Contour", symbol: "moon.stars", extra: [("Depth", \.contourDepth, 0...40)])
                    proPart(session, .relight, "Relight", symbol: "lightbulb",
                            extra: [("Lift", \.relightLift, 0...50), ("Warmth", \.relightWarmth, -100...100),
                                    ("Direction", \.relightAngle, 0...360)])
                    Text("Direction takes effect when Auto Portrait is redone.").font(.caption2).foregroundStyle(.secondary)
                }
            }
            .padding(.trailing, 4)
        }
        .scrollIndicators(.automatic)
    }

    /// A part of the body's skin on the Auto page: on or off, and how much.
    private func bodyRow(_ session: EditorSession, _ part: AutoPortraitPart, _ title: LocalizedStringKey, _ isOn: Binding<Bool>) -> some View {
        HStack(spacing: 8) {
            Toggle(title, isOn: isOn).toggleStyle(.checkbox).frame(width: 118, alignment: .leading)
            let amount = Binding(get: { auto.amount(part) }, set: { autoEdits.wrappedValue.amounts[part] = $0 })
            AppSlider(value: amount, in: 0...100, step: 1, reset: AutoPortraitOptions().amount(part)) { editing in
                tuning = editing
                if editing { session.beginEdit(String(localized: "Auto Portrait Strength")) } else { session.endEdit() }
            }
            .accessibilityLabel(Text(title))
            .disabled(!isOn.wrappedValue)
            number(amount, 0...100, unit: "%").disabled(!isOn.wrappedValue)
        }
    }

    /// Each face's own share, when the photo has more than one: a face can be turned down or left out without touching any
    /// part's mask.
    @ViewBuilder private func facesCard(_ session: EditorSession) -> some View {
        let faces = session.autoPortraitFaces
        if faces.count >= 2 {
            // Read from the folder's mask each time, not kept here: after an undo the sliders show what the project holds.
            let shares = session.autoPortraitFaceShares.map { ($0 * 100).rounded() }
            PanelCard("Faces", symbol: "person.2") {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(Array(faces.enumerated()), id: \.offset) { index, box in
                        HStack(spacing: 8) {
                            faceThumbnail(session, box)
                            Text("Face \(index + 1)").font(.callout).frame(width: 52, alignment: .leading)
                            let share = Binding(get: { index < shares.count ? shares[index] : 100 },
                                                set: { value in
                                                    var next = shares
                                                    if index < next.count { next[index] = value }
                                                    session.setAutoPortraitFaceShares(next.map { $0 / 100 }, standalone: !tuning)
                                                })
                            AppSlider(value: share, in: 0...100, step: 1, reset: 100) { editing in
                                tuning = editing
                                if editing { session.beginEdit(String(localized: "Auto Portrait Faces")) } else { session.endEdit() }
                            }
                            .accessibilityLabel(Text("Face \(index + 1)"))
                            number(share, 0...100, unit: "%")
                        }
                    }
                    Text("How much of the retouch each face takes, from left to right in the photo: 0% leaves that face as it was.")
                        .font(.caption2).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                .disabled(!session.canEditLayers)
            }
        }
    }

    /// The photo to look for faces in, while a page is open that lists them; nil when there is nothing to look for.
    private func faceSearch(_ session: EditorSession) -> ObjectIdentifier? {
        guard page == .recipes || (page == .auto && session.hasAutoPortrait) else { return nil }
        return session.retouchPhotoLayer?.asset.map { ObjectIdentifier($0.image) }
    }

    /// Who each face is, for a recipe that treats women, men and children apart: chosen here, never guessed.
    @ViewBuilder private func peopleCard(_ session: EditorSession, _ recipe: PortraitRecipe?) -> some View {
        if let recipe, let photo = session.retouchPhotoLayer?.id, let people = session.portraitPeople, !people.isEmpty {
            PanelCard("Who Is Who", symbol: "person.2") {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(Array(people.enumerated()), id: \.offset) { index, person in
                        HStack(spacing: 8) {
                            faceThumbnail(session, person.box)
                            Text("Face \(index + 1)").font(.callout)
                            Spacer(minLength: 0)
                            Picker("Face \(index + 1)", selection: Binding(get: { person.kind }, set: { autoReport.choose($0, for: index, layer: photo) })) {
                                Text("Anyone").tag(PersonKind?.none)
                                ForEach(PersonKind.allCases, id: \.self) { Text($0.title).tag(PersonKind?.some($0)) }
                            }
                            .labelsHidden().pickerStyle(.menu).fixedSize()
                        }
                    }
                    .disabled(!recipe.hasVariants)
                    Group {
                        if recipe.hasVariants {
                            Text("“\(recipe.name)” has amounts of its own for women, men and children. Choose who each face is, then Apply: it’s never guessed from the picture, and Anyone takes the look as it is.")
                        } else {
                            Text("“\(recipe.name)” treats everyone alike.")
                        }
                    }
                    .font(.caption2).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    /// A version's shares of the look: a slider for each part that is on, and for the makeup and the face shape.
    private var variantSliders: some View {
        let parts: [(AutoPortraitPart, String)] = [
            (.smoothing, "Skin Smoothing"), (.blemishes, "Blemishes"), (.tone, "Even Tone"), (.pores, "Pores"), (.wrinkles, "Wrinkles"),
            (.deShine, "De-shine"), (.glow, "Skin Glow"), (.skinTone, "Skin Tone"), (.bodySmoothing, "Body Skin · smoothing"), (.bodyTone, "Body Skin · color only"),
            (.eyeWhites, "Eye Whites"), (.catchLight, "Catch Lights"), (.irises, "Irises"), (.underEyes, "Under Eyes"), (.brows, "Brows"),
            (.teeth, "Teeth"), (.lips, "Lips"), (.highlights, "Highlights"), (.contour, "Contour"), (.relight, "Relight")]
        let key = variantKind.rawValue, version = variants[key] ?? VariantRecipe()
        return VStack(alignment: .leading, spacing: 4) {
            CompositorSegmentedPicker("Version", selection: $variantKind, options: PersonKind.allCases) { Text($0.plural) }.frame(maxWidth: .infinity)
            ForEach(parts.filter { $0.0.isOn(auto) }, id: \.0) { part, title in
                shareSlider(title, version.share(of: part) * 100, reset: VariantRecipe.starting(variantKind).share(of: part) * 100) { variants[key, default: VariantRecipe()].amounts = (version.amounts ?? [:]).merging(["\(part)": $0]) { $1 } }
            }
            shareSlider("Makeup", version.makeupShare(for: variantKind) * 100,
                        reset: VariantRecipe.starting(variantKind).makeupShare(for: variantKind) * 100) { variants[key, default: VariantRecipe()].makeup = $0 }
            shareSlider("Face Shape", version.faceShapeShare * 100, reset: VariantRecipe.starting(variantKind).faceShapeShare * 100) { variants[key, default: VariantRecipe()].faceShape = $0 }
            HStack {
                Text("Percent of the look’s own amounts.").font(.caption2).foregroundStyle(.secondary)
                Spacer(minLength: 0)
                Button("Reset") { variants[key] = .starting(variantKind) }.controlSize(.small).disabled(version == .starting(variantKind))
            }
        }
    }

    private func shareSlider(_ title: String, _ value: Double, reset: Double, _ change: @escaping (Double) -> Void) -> some View {
        HStack(spacing: 8) {
            Text(title.localized).font(.caption).lineLimit(1).frame(width: 118, alignment: .leading)
            let share = Binding(get: { value }, set: change)
            AppSlider(value: share, in: 0...100, step: 5, reset: reset)
                .accessibilityLabel(Text(title))
            number(share, 0...100, unit: "%")
        }
    }

    /// A face cut from the photo, small, to tell the rows apart.
    @ViewBuilder private func faceThumbnail(_ session: EditorSession, _ box: CGRect) -> some View {
        if let image = session.retouchPhotoLayer?.asset?.image,
           let cut = image.cropping(to: box.insetBy(dx: -box.width * 0.15, dy: -box.height * 0.15).integral
            .intersection(CGRect(x: 0, y: 0, width: image.width, height: image.height))) {
            Image(decorative: cut, scale: 1).resizable().interpolation(.medium).aspectRatio(contentMode: .fill)
                .frame(width: 26, height: 26).clipShape(Circle())
        } else {
            Image(systemName: "person.crop.circle").frame(width: 26, height: 26)
        }
    }

    /// A part's row: its amount, its own settings, and the brush on its mask.
    private func proPart(_ session: EditorSession, _ part: AutoPortraitPart, _ title: LocalizedStringKey, symbol: String,
                         extra: [(LocalizedStringKey, WritableKeyPath<AutoPortraitOptions, Double>, ClosedRange<Double>)] = []) -> some View {
        let there = session.hasAutoPortraitPart(part)
        let amount = Binding(get: { auto.amount(part) }, set: { autoEdits.wrappedValue.amounts[part] = $0 })
        return VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                PanelIcon(symbol: symbol, tint: there ? .accentColor : .secondary, size: 22)
                Text(title).font(.callout.weight(.semibold))
                if !there { Text("not made").font(.caption2).foregroundStyle(.secondary) }
                Spacer(minLength: 0)
                Button { session.paintAutoPortrait(part) } label: { Image(systemName: "paintbrush.pointed") }
                    .buttonStyle(.borderless).help("Paint this part’s mask: white adds, black (X) takes away")
            }
            proSlider("Strength", amount, 0...100, reset: AutoPortraitOptions().amount(part), unit: "%")
            ForEach(Array(extra.enumerated()), id: \.offset) { _, row in
                proSlider(row.0, Binding(get: { auto[keyPath: row.1] }, set: { autoEdits.wrappedValue[keyPath: row.1] = $0 }),
                          row.2, reset: AutoPortraitOptions()[keyPath: row.1], unit: "")
            }
        }
        .disabled(!there || !session.canEditLayers)
        .padding(.vertical, 2)
    }

    private func proSlider(_ title: LocalizedStringKey, _ value: Binding<Double>, _ range: ClosedRange<Double>, reset: Double,
                           unit: String) -> some View {
        HStack(spacing: 8) {
            Text(title).font(.caption).frame(width: 66, alignment: .leading)
            AppSlider(value: value, in: range, step: 1, reset: reset) { editing in
                tuning = editing
                if editing { session.beginEdit(String(localized: "Auto Portrait Strength")) } else { session.endEdit() }
            }
            .accessibilityLabel(Text(title))
            number(value, range, unit: unit)
        }
    }

    /// Makeup: a complete look in a tap, then each item's color and strength, and the brush for its mask. Colors and
    /// strengths change the layers already made as they're moved; Apply makes them.
    private func makeupPage(_ session: EditorSession) -> some View {
        let built = session.hasMakeup
        return VStack(alignment: .leading, spacing: 10) {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    PanelCard("Looks", symbol: "sparkles") {
                        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: 3), spacing: 6) {
                            ForEach(MakeupLook.allCases, id: \.self) { look in
                                let o = look.options
                                Button { makeupEdits.wrappedValue = o } label: {
                                    HStack(spacing: 6) {
                                        Circle().fill(color(o.lipstick.color)).frame(width: 14, height: 14)
                                        Text(look.title).font(.caption).lineLimit(1)
                                        Spacer(minLength: 0)
                                    }
                                    .padding(.horizontal, 8).frame(maxWidth: .infinity, minHeight: 32)
                                    .background(makeup.isLike(o) ? Color.accentColor.opacity(0.14) : Color.primary.opacity(0.045),
                                                in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                    PanelCard("Items", symbol: "paintpalette") {
                        VStack(alignment: .leading, spacing: 10) {
                            makeupRow(session, .lipstick, "Lipstick", \.lipstick)
                            CompositorSegmentedPicker("Finish", selection: makeupEdits.finish, options: LipFinish.allCases) { Text($0.title) }
                                .frame(maxWidth: .infinity).disabled(!makeup.lipstick.isOn)
                            Divider()
                            makeupRow(session, .blush, "Blush", \.blush)
                            Divider()
                            makeupRow(session, .shadow, "Eye Shadow", \.shadow)
                            Divider()
                            makeupRow(session, .liner, "Eyeliner", \.liner)
                            Divider()
                            makeupRow(session, .aegyo, "Aegyo-sal", \.aegyo, hasColor: false)
                            Divider()
                            makeupRow(session, .brows, "Brow Tint", \.brows)
                            Divider()
                            makeupRow(session, .lenses, "Colored Lenses", \.lenses)
                            Divider()
                            makeupRow(session, .hair, "Hair Color", \.hair)
                            HStack(spacing: 6) {
                                ForEach(Array(Self.hairColors.enumerated()), id: \.offset) { _, c in
                                    Button { makeupEdits.wrappedValue.hair = MakeupItem(isOn: true, color: c, amount: makeup.hair.amount) } label: {
                                        Circle().fill(color(c)).frame(width: 18, height: 18)
                                            .overlay(Circle().strokeBorder(Color.primary.opacity(0.25), lineWidth: 0.5))
                                    }
                                    .buttonStyle(.plain)
                                }
                                Spacer(minLength: 0)
                            }
                            HStack(spacing: 8) {
                                Text("Lightness").font(.caption).frame(width: 66, alignment: .leading)
                                AppSlider(value: makeupEdits.hairLift, in: 0...60, step: 1, reset: MakeupOptions().hairLift) { editing in
                                    tuning = editing
                                    if editing { session.beginEdit(String(localized: "Makeup")) } else { session.endEdit() }
                                }
                                .accessibilityLabel("Lightness")
                                number(makeupEdits.hairLift, 0...60)
                            }
                            .disabled(!makeup.hair.isOn)
                        }
                    }
                }
                .padding(.trailing, 4)
            }
            .scrollIndicators(.automatic)
            HStack(spacing: 8) {
                PanelTile(symbol: session.isMakeupShown || !built ? "eye.slash" : "eye",
                          title: (session.isMakeupShown || !built ? "Show Original" : "Show Retouched").localized, height: 36) {
                    session.toggleMakeup()
                }
                    .disabled(!built || !session.canEditLayers)
                PanelTile(symbol: "trash", title: "Remove".localized, height: 36) { session.removeMakeup() }
                    .disabled(!built || !session.canEditLayers)
                Button(built ? "Update Makeup" : "Apply Makeup") { Task { await session.buildMakeup(makeup, rebuild: false) } }
                    .buttonStyle(.borderedProminent).controlSize(.large)
                    .disabled(!session.canBuildPortraitRetouch || session.retouchPhotoLayer == nil)
                    .help(built ? "Finds the faces again and adds the items switched on since. The layers already there keep the masks you painted."
                          : "Finds the faces and puts the makeup on as layers you can still change")
                if built {
                    Button { Task { await session.buildMakeup(makeup, rebuild: true) } } label: { Image(systemName: "arrow.counterclockwise") }
                        .buttonStyle(.bordered).controlSize(.large)
                        .disabled(!session.canBuildPortraitRetouch || session.retouchPhotoLayer == nil)
                        .help("Rebuild from scratch: finds the faces again and replaces every item, masks you painted included")
                        .accessibilityLabel("Rebuild from Scratch")
                }
                if session.isProjectBusy { ProgressView().controlSize(.small) }
            }
        }
    }

    /// One makeup item's row: on or off, its color, how strong, and the brush on its mask.
    private func makeupRow(_ session: EditorSession, _ part: MakeupPart, _ title: LocalizedStringKey,
                           _ item: WritableKeyPath<MakeupOptions, MakeupItem>, hasColor: Bool = true) -> some View {
        let binding = Binding(get: { color(makeup[keyPath: item].color) },
                              set: { picked in pickColor(session) { makeupEdits.wrappedValue[keyPath: item].color = makeupColor(picked) } })
        return VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                Toggle(title, isOn: Binding(get: { makeup[keyPath: item].isOn }, set: { makeupEdits.wrappedValue[keyPath: item].isOn = $0 }))
                    .toggleStyle(.checkbox).font(.callout.weight(.semibold))
                Spacer(minLength: 0)
                if hasColor { ColorPicker("", selection: binding, supportsOpacity: false).labelsHidden() }
                Button { session.paintMakeup(part) } label: { Image(systemName: "paintbrush.pointed") }
                    .buttonStyle(.borderless).help("Paint this item’s mask: white adds, black (X) takes away")
                    .disabled(!session.hasMakeupPart(part))
            }
            HStack(spacing: 8) {
                Text("Strength").font(.caption).frame(width: 66, alignment: .leading)
                let amount = Binding(get: { makeup[keyPath: item].amount }, set: { makeupEdits.wrappedValue[keyPath: item].amount = $0 })
                AppSlider(value: amount, in: 0...100, step: 1, reset: MakeupOptions()[keyPath: item].amount) { editing in
                    tuning = editing
                    if editing { session.beginEdit(String(localized: "Makeup")) } else { session.endEdit() }
                }
                .accessibilityLabel("Strength")
                number(amount, 0...100, unit: "%")
            }
            .disabled(!makeup[keyPath: item].isOn)
        }
    }

    /// Hair colors to start from, dark to light and then the bright ones.
    private static let hairColors = [MakeupColor(0.1, 0.08, 0.08), MakeupColor(0.25, 0.15, 0.1), MakeupColor(0.45, 0.27, 0.17),
                                     MakeupColor(0.85, 0.65, 0.35), MakeupColor(0.5, 0.1, 0.2), MakeupColor(0.9, 0.5, 0.65),
                                     MakeupColor(0.4, 0.5, 0.62), MakeupColor(0.78, 0.78, 0.82)]

    private func color(_ c: MakeupColor) -> Color { Color(.sRGB, red: c.red, green: c.green, blue: c.blue) }

    private func makeupColor(_ color: Color) -> MakeupColor {
        let ns = NSColor(color).usingColorSpace(.sRGB) ?? .black
        return MakeupColor(Double(ns.redComponent), Double(ns.greenComponent), Double(ns.blueComponent))
    }

    /// Recipes: a look kept by name and put on a photo in a tap, and a batch of photos retouched with one into a folder of
    /// new files.
    private func recipesPage(_ session: EditorSession) -> some View {
        let recipes = store.all
        let chosen = recipes.first { $0.name == chosenRecipe } ?? recipes.first, kept = wholeLook(session)
        return ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                PanelCard("Recipes", symbol: "list.bullet.rectangle") {
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(recipes, id: \.name) { recipe in
                            HStack(spacing: 8) {
                                Button { chosenRecipe = recipe.name } label: {
                                    Image(systemName: chosen?.name == recipe.name ? "largecircle.fill.circle" : "circle")
                                }
                                .buttonStyle(.borderless).help("Use this recipe for a batch")
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(recipe.name).font(.callout.weight(.semibold)).lineLimit(1)
                                    Text(recipe.summary).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                                }
                                Spacer(minLength: 0)
                                if recipe.hasVariants {
                                    Image(systemName: "person.2").font(.caption).foregroundStyle(.secondary)
                                        .help("Has versions for women, men and children").accessibilityLabel("Has versions for women, men and children")
                                }
                                Button("Apply") { applyRecipe(recipe, session) }
                                    .disabled(!session.canBuildPortraitRetouch || session.retouchPhotoLayer == nil)
                                if !store.isBuiltIn(recipe) {
                                    Button { exportRecipe(recipe) } label: { Image(systemName: "square.and.arrow.up") }
                                        .buttonStyle(.borderless).help("Save this recipe as a file")
                                    Button { store.delete(recipe) } label: { Image(systemName: "trash") }
                                        .buttonStyle(.borderless).help("Delete this recipe")
                                }
                            }
                        }
                    }
                }
                peopleCard(session, chosen)
                PanelCard("Save This Look", symbol: "square.and.arrow.down") {
                    VStack(alignment: .leading, spacing: 8) {
                        TextField("Recipe name", text: $recipeName).textFieldStyle(.roundedBorder)
                        LazyVGrid(columns: [GridItem(.flexible(), alignment: .leading), GridItem(.flexible(), alignment: .leading)], spacing: 8) {
                            Toggle("Auto Portrait", isOn: $keepAuto)
                            Toggle("Makeup", isOn: $keepMakeup)
                            keepToggle("Background Blur", $keepBlur, has: kept.blur != nil)
                                .help("The project’s Background Blur, from the Tools page")
                            keepToggle("Looks", $keepLooks, has: kept.looks != nil)
                                .help("The color looks on the person and the background, from the Looks page. An imported look can’t be kept in a recipe")
                            keepToggle("Face Shape", $keepFaceShape, has: kept.faceShape != nil)
                                .help("Face-Aware Liquify’s sliders as last applied in this project, for every face")
                            keepToggle("Camera Raw", $keepGrade, has: kept.cameraRaw != nil)
                                .help("The settings of the Camera Raw layer over the photo. One with a mask is for a part of this photo alone and can’t be kept")
                        }
                        .toggleStyle(.checkbox)
                        Toggle("Versions for women, men and children", isOn: $keepVariants).toggleStyle(.checkbox)
                            .help("Lighter on men and children, with no makeup, for faces you say are theirs")
                        if keepVariants {
                            DisclosureGroup("Amounts", isExpanded: $showsVariants) { variantSliders.padding(.top, 6) }
                        }
                        HStack {
                            Button("Save") { saveRecipe() }
                                .disabled(recipeName.trimmingCharacters(in: .whitespaces).isEmpty || saved(kept).isEmpty)
                            Button("Import…") { importRecipe() }
                            Spacer(minLength: 0)
                        }
                        Text("Keeps the Auto and Makeup pages’ settings as they are now, and what the project has of the rest.")
                            .font(.caption2).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                }
                PanelCard("Batch", symbol: "square.stack.3d.up") {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Button("Choose Photos…") { chooseBatchPhotos() }
                            Group {
                                if batchFiles.isEmpty { Text("None chosen") } else { Text("\(batchFiles.count) photos") }
                            }
                            .font(.caption).foregroundStyle(.secondary)
                        }
                        HStack {
                            Button("Choose Folder…") { chooseBatchFolder() }
                            Text(batchFolder?.lastPathComponent ?? "None chosen".localized).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        }
                        if chosen?.hasVariants == true { batchPeopleRows }
                        VStack(alignment: .leading, spacing: 4) {
                            HStack(spacing: 8) {
                                Text("Format").font(.callout)
                                Picker("Format", selection: $batchOutput) {
                                    Text(verbatim: "JPEG").tag(BatchOutput.jpeg)
                                    Text(verbatim: "PNG").tag(BatchOutput.png)
                                    Section("Export Presets") {
                                        ForEach(exportChoices.presets) { Text(verbatim: $0.title).tag(BatchOutput.preset($0.id)) }
                                    }
                                }
                                .labelsHidden().pickerStyle(.menu).frame(maxWidth: .infinity, alignment: .leading)
                                .help("JPEG or PNG at full size, or one of the presets from File › Export As with its quality, size, suffix, color and metadata")
                            }
                            Text(verbatim: batchFormat.summary).font(.caption2).foregroundStyle(.secondary).lineLimit(2)
                        }
                        .disabled(batch.isRunning)
                        HStack(spacing: 8) {
                            if batch.isRunning {
                                Button("Stop") { batch.cancel() }
                                ProgressView(value: Double(batch.done), total: Double(max(1, batch.total))).frame(maxWidth: .infinity)
                                Text("\(batch.done)/\(batch.total)").font(.caption).monospacedDigit()
                            } else {
                                Button("Retouch \(batchFiles.count) Photos") { runBatch(chosen, session) }
                                    .buttonStyle(.borderedProminent)
                                    .disabled(chosen == nil || batchFiles.isEmpty || batchFolder == nil || !session.canBuildPortraitRetouch)
                            }
                        }
                        if batch.isRunning { Text(batch.current).font(.caption2).foregroundStyle(.secondary).lineLimit(1) }
                        else if batch.total > 0 {
                            Text("Done: \(batch.done - batch.failures.count) of \(batch.total) retouched.").font(.caption)
                        }
                        ForEach(batch.failures, id: \.self) { Text($0).font(.caption2).foregroundStyle(.red).lineLimit(2) }
                        ForEach(batch.notes, id: \.self) { Text($0).font(.caption2).foregroundStyle(.orange).lineLimit(2) }
                        Text("Each photo is opened, retouched with the chosen recipe and saved as a new file; the originals are never changed. A photo with no face is skipped if the recipe retouches faces.")
                            .font(.caption2).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                }
                if let recipeMessage { Text(recipeMessage).font(.caption).foregroundStyle(.red) }
            }
            .padding(.trailing, 4)
        }
        .scrollIndicators(.automatic)
    }

    /// What a batch's files are written as: its own JPEG or PNG, or an export preset.
    private enum BatchOutput: Hashable { case jpeg, png, preset(UUID) }

    private var exportChoices: ExportChoices { .shared }

    /// The same as the batch takes it; a preset deleted since is the JPEG again.
    private var batchFormat: PortraitBatch.Format {
        switch batchOutput {
        case .jpeg: .jpeg
        case .png: .png
        case .preset(let id): exportChoices.presets.first { $0.id == id }.map(PortraitBatch.Format.init) ?? .jpeg
        }
    }

    /// Who the batch's people are: all of them, and photo by photo where that is someone else.
    private var batchPeopleRows: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Text("People").font(.callout)
                CompositorSegmentedPicker("People", selection: $batchEveryone, options: [PersonKind?.none] + PersonKind.allCases.map { .some($0) }) {
                    Text($0?.plural ?? String(localized: "Anyone"))
                }
                .frame(maxWidth: .infinity)
            }
            if !batchFiles.isEmpty {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 2) {
                        ForEach(batchFiles, id: \.self) { file in
                            HStack(spacing: 8) {
                                Text(file.lastPathComponent).font(.caption).lineLimit(1).truncationMode(.middle)
                                Spacer(minLength: 0)
                                Picker("People", selection: Binding(get: { batchPeople[file] }, set: { batchPeople[file] = $0 })) {
                                    Text("As above").tag(PersonKind??.none)
                                    Text("Anyone").tag(PersonKind??.some(nil))
                                    ForEach(PersonKind.allCases, id: \.self) { Text($0.plural).tag(PersonKind??.some($0)) }
                                }
                                .labelsHidden().pickerStyle(.menu).controlSize(.small).fixedSize()
                            }
                        }
                    }
                    .padding(.trailing, 4)
                }
                .frame(height: min(120, CGFloat(batchFiles.count) * 22))
                Text("Everyone in a photo is taken for the same. For one with men, women and children together, open it and choose face by face under Who Is Who.")
                    .font(.caption2).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
        .disabled(batch.isRunning)
    }

    /// A part of a look the project may not have.
    private func keepToggle(_ title: LocalizedStringKey, _ isOn: Binding<Bool>, has: Bool) -> some View {
        Toggle(title, isOn: Binding(get: { has && isOn.wrappedValue }, set: { isOn.wrappedValue = $0 })).disabled(!has)
    }

    /// Everything of the look the project has that a recipe can hold, whether it is to be kept or not.
    private func wholeLook(_ session: EditorSession) -> PortraitRecipe {
        session.portraitLook(named: recipeName.trimmingCharacters(in: .whitespacesAndNewlines), auto: auto, makeup: makeup, blur: state.blur,
                             variants: keepVariants ? variants : nil)
    }

    /// `look` with only what is ticked.
    private func saved(_ look: PortraitRecipe) -> PortraitRecipe {
        var result = look
        if !keepAuto { result.auto = nil }
        if !keepMakeup { result.makeup = nil }
        if !keepBlur { result.blur = nil }
        if !keepLooks { result.looks = nil }
        if !keepGrade { result.cameraRaw = nil }
        if !keepFaceShape { result.faceShape = nil }
        return result
    }

    private func applyRecipe(_ recipe: PortraitRecipe, _ session: EditorSession) {
        chosenRecipe = recipe.name
        Task {
            // Whoever was said to be who, also when the photo's pixels have just changed, by an undo say.
            if recipe.hasVariants { await session.findPortraitFaces() }
            let people = recipe.hasVariants ? session.portraitPeople ?? [] : []
            guard await session.applyPortraitRecipe(recipe, people: PortraitPeople(faces: people)) else { return }
            if let own = recipe.variants { variants = own }
            // The panel's own pages show what was applied, so the sliders there carry on from it.
            state.read(session)
        }
    }

    private func saveRecipe() {
        let recipe = saved(wholeLook(session)), name = recipe.name
        do { try store.save(recipe); recipeMessage = nil; chosenRecipe = store.recipe(named: name)?.name ?? name }
        catch { recipeMessage = error.localizedDescription }
    }

    private func importRecipe() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do { chosenRecipe = try store.importRecipe(from: url).name; recipeMessage = nil }
        catch { recipeMessage = error.localizedDescription }
    }

    private func exportRecipe(_ recipe: PortraitRecipe) {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.json]
        panel.nameFieldStringValue = PortraitRecipeStore.fileName(recipe.name)
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do { try store.export(recipe, to: url); recipeMessage = nil }
        catch { recipeMessage = error.localizedDescription }
    }

    private func chooseBatchPhotos() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image]
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        guard panel.runModal() == .OK else { return }
        batchFiles = panel.urls
        batchPeople = [:]
    }

    private func chooseBatchFolder() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.prompt = String(localized: "Choose")
        guard panel.runModal() == .OK else { return }
        batchFolder = panel.url
    }

    private func runBatch(_ recipe: PortraitRecipe?, _ session: EditorSession) {
        guard let recipe, let folder = batchFolder else { return }
        let files = batchFiles, format = batchFormat, everyone = batchEveryone, people = batchPeople
        Task { await batch.run(files: files, recipe: recipe, into: folder, format: format, everyone: everyone, people: people, workspace: workspace) }
    }

    private func runAuto(_ session: EditorSession, rebuild: Bool) {
        let options = state.request(in: session)
        Task {
            // What was built, not what was asked: the texture guard may have held the smoothing back, and a nudge to Strength
            // mustn't put it on again.
            if await session.buildAutoPortrait(options, rebuild: rebuild) { state.read(session) }
        }
    }

    /// A color picked for a makeup item: applied at once, inside one undo step for the whole drag.
    private func pickColor(_ session: EditorSession, _ change: () -> Void) {
        if colorEdit == nil {
            session.beginEdit(String(localized: "Makeup"))
            tuning = true
        }
        change()
        colorEdit?.cancel()
        colorEdit = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(500))
            guard !Task.isCancelled else { return }
            colorEdit = nil
            tuning = false
            session.endEdit()
        }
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
                            Button {
                                frequencyPreview = FrequencyPreviewModel(session: session, auto: autoFrequency, radius: frequencyRadius)
                            } label: {
                                Label("Preview…", systemImage: "eye")
                            }
                            .controlSize(.small)
                            .disabled(session.retouchPhotoLayer?.asset?.image == nil)
                            .help("Drag the radius and see the low and high layers before they are made")
                        }
                        Divider()
                        PanelSwitchRow(isOn: $options.skinSmoothing, symbol: "sparkles", tint: .pink, title: "Skin Smoothing",
                                       note: "A smoothed copy behind a black mask: paint white where the skin should be smoothed") {
                            smoothingRows(session)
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

    /// How the skin is smoothed. With a smoothing in the project, letting go of a slider works that one out again, behind its
    /// mask as it was painted.
    private func smoothingRows(_ session: EditorSession) -> some View {
        let settings = $state.smoothing
        let redo = { if session.skinSmoothingSettings != nil { Task { await state.redoSmoothing(in: session) } } }
        return VStack(alignment: .leading, spacing: 6) {
            radiusRow("Blemish Size",
                      auto: Binding(get: { state.smoothing.radius == nil },
                                    set: { state.smoothing.radius = $0 ? nil : smoothingRadius; redo() }),
                      value: Binding(get: { state.smoothing.radius ?? smoothingRadius },
                                     set: { smoothingRadius = $0; if state.smoothing.radius != nil { state.smoothing.radius = $0; redo() } }),
                      range: 2...300, help: "About the size of what to smooth away; Auto takes a 60th of the face’s width")
            sliderRow("Strength", value: settings.amount, range: 0...100, reset: SkinSmoothingSettings().amount, unit: "%",
                      help: "How far spots, red marks and blotches go. Freckles, moles and hair stay", onRelease: redo)
            sliderRow("Texture", value: settings.texture, range: 0...100, reset: SkinSmoothingSettings().texture, unit: "%",
                      help: "How much of the skin’s finest texture, its pores, stays", onRelease: redo)
            sliderRow("Edges", value: settings.edges, range: 0...100, reset: SkinSmoothingSettings().edges, unit: "%",
                      help: "How well edges are kept, such as an eye, a lip or a strand of hair. Higher keeps fainter ones too, and smooths less; lower evens more out, and blurs the soft edges with it",
                      onRelease: redo)
            if session.skinSmoothingLayer != nil {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(session.skinSmoothingSettings != nil
                         ? "The sliders change the smoothing already there. Your mask stays."
                         : "Painted on since, or made before the project was opened: smooth again for the sliders to count.")
                        .font(.caption2).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                    Button("Smooth Again") { Task { await state.redoSmoothing(in: session, anyway: true) } }
                        .controlSize(.small).disabled(!session.canBuildPortraitRetouch)
                        .help("Makes the smoothed copy again from the photo as it is now, such as after healing it. The mask stays; what was painted on the copy itself is replaced")
                }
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
        let built = RetouchBrush.allCases.contains { session.retouchLayer(for: $0) != nil }
        let liquifying = session.tool == .blur && session.blurMode == .liquify, painting = session.retouchBrush
        // It scrolls, as the Auto and Pro pages do: its cards are taller together than the page.
        return ScrollView { VStack(alignment: .leading, spacing: 12) {
            PanelCard("Brush", symbol: "paintbrush.pointed") {
                if built {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack(spacing: 8) {
                            brushTile("Dodge & Burn", symbol: "circle.lefthalf.filled", .gray, painting: painting, session: session)
                                .help("The Brush on the neutral gray, soft at 6%: white lightens, X swaps to black, which darkens")
                            brushTile("Smooth Skin", symbol: "sparkles", .smoothing, painting: painting, session: session)
                                .help("The Brush on the skin smoothing’s mask, soft at 30%: each stroke smooths a little more")
                            brushTile("Lighten Curve", symbol: "sun.max", .lighten, painting: painting, session: session)
                            brushTile("Darken Curve", symbol: "moon", .darken, painting: painting, session: session)
                        }
                        // White does something else on each, so what the brush is on is said, and when it is on the wrong thing.
                        brushNote(painting).font(.caption).fixedSize(horizontal: false, vertical: true)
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
            if session.skinSmoothingLayer != nil {
                PanelCard("Skin Smoothing", symbol: "sparkles") { smoothingRows(session) }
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
                Button { LiquifyWorkspace.openFilter(.faceLiquify, on: session) } label: {
                    Label("Face-Aware Liquify…", systemImage: "face.smiling").frame(maxWidth: .infinity)
                }
                .controlSize(.large)
                .help("Finds the faces and reshapes their eyes, nose, mouth and face shape with sliders, without a brush")
                .disabled(!session.canBeginFilter(.faceLiquify) || session.filterEdit != nil || session.hueSaturation != nil)
                Button { LiquifyWorkspace.openFilter(.bodyLiquify, on: session) } label: {
                    Label("Body Liquify…", systemImage: "figure.stand").frame(maxWidth: .infinity)
                }
                .controlSize(.large)
                .help("Finds the body and slims the waist, shoulders, arms and legs, lengthens the legs and shrinks the head with sliders")
                .disabled(!session.canBeginFilter(.bodyLiquify) || session.filterEdit != nil || session.hueSaturation != nil)
            }
            PanelCard("Background Blur", symbol: "camera.aperture") {
                let blurred = session.hasBackgroundBlur
                HStack(spacing: 8) {
                    Text("Strength").frame(width: 66, alignment: .leading)
                    // Worked out again when the slider is let go, or a number typed: its mask stays as it was painted.
                    let reblur = { if blurred { Task { await session.buildBackgroundBlur(amount: state.blur.amount, usesDepth: state.blur.usesDepth, rebuild: false) } } }
                    AppSlider(value: $state.blur.amount, in: 5...100, step: 1, reset: BackgroundBlurSettings().amount) { editing in
                        if !editing { reblur() }
                    }
                    .accessibilityLabel("Strength")
                    number(Binding(get: { state.blur.amount }, set: { state.blur.amount = $0; reblur() }), 5...100)
                }
                Toggle("Blur farther things more", isOn: $state.blur.usesDepth).toggleStyle(.checkbox)
                    .help("Goes by the picture’s depth: what stands beside the person stays sharp. Uses a small depth model, downloaded the first time (about 2.6 MB); without it the whole background blurs alike")
                HStack(spacing: 8) {
                    Button { Task { await session.buildBackgroundBlur(amount: state.blur.amount, usesDepth: state.blur.usesDepth) } } label: {
                        Label(blurred ? "Redo Background Blur" : "Blur Background", systemImage: "camera.aperture").frame(maxWidth: .infinity)
                    }
                    .controlSize(.large)
                    .disabled(!session.canBuildPortraitRetouch || session.retouchPhotoLayer == nil)
                    .help("Keeps the person sharp and puts what’s behind them out of focus, as a layer with a mask you can paint")
                    Button { session.paintBackgroundBlur() } label: { Image(systemName: "paintbrush.pointed") }
                        .controlSize(.large).disabled(!blurred || !session.canEditLayers)
                        .help("Paint the blur’s mask: white blurs, black (X) keeps sharp")
                    Button { session.removeBackgroundBlur() } label: { Image(systemName: "trash") }
                        .controlSize(.large).disabled(!blurred || !session.canEditLayers)
                        .help("Remove the background blur")
                }
                if blurred, state.blur.usesDepth, blurReport.usedDepth == false {
                    Text("The depth model wasn’t available, so the whole background is blurred alike.")
                        .font(.caption2).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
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
        .padding(.trailing, 4) }
        .scrollIndicators(.automatic)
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
                    ColorLookBrowser(settings: look, source: session.retouchPhotoLayer?.asset?.image, isActive: page == .looks,
                                     protectsSkin: isPerson)
                        .id(lookTarget)
                    let starting = isPerson ? ColorLookSettings() : Self.backgroundStart
                    lookSlider("Strength", value: look.amount, reset: starting.amount, help: "How much of the look shows")
                    lookSlider("Skin Protection", value: look.skinProtection, reset: starting.skinProtection,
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
        // A part already applied takes a look, or a slider's change, at once, as the Auto page's strength does; Apply or
        // Update makes the layers, and takes away a part switched off.
        .onChange(of: personLook) { _, look in
            if personLookOn { session.setPortraitLook(look, person: true, standalone: !tuning) }
        }
        .onChange(of: backgroundLook) { _, look in
            if backgroundLookOn { session.setPortraitLook(look, person: false, standalone: !tuning) }
        }
        // And the other way: an undo, or another project in front, shows its looks here.
        .onChange(of: session.portraitLooks.person) { _, look in
            if let look, look != personLook { personLook = look }
        }
        .onChange(of: session.portraitLooks.background) { _, look in
            if let look, look != backgroundLook { backgroundLook = look }
        }
    }

    /// A Looks page slider, whose drag is one undo step, as the Auto page's are.
    private func lookSlider(_ title: LocalizedStringKey, value: Binding<Double>, reset: Double, help: LocalizedStringKey) -> some View {
        HStack(spacing: 8) {
            Text(title).frame(width: 84, alignment: .leading)
            AppSlider(value: value, in: ColorLookSettings.range, step: 1, reset: reset) { editing in
                tuning = editing
                if editing { session.beginEdit(String(localized: "Portrait Looks")) } else { session.endEdit() }
            }
            .accessibilityLabel(Text(title))
            number(value, ColorLookSettings.range, unit: "%")
        }
        .help(help)
    }

    /// A slider's number, typed into as well as read. What's typed goes the way a drag does, as one undo step.
    private func number(_ value: Binding<Double>, _ range: ClosedRange<Double>, unit: String = "") -> some View {
        let shown = value.wrappedValue.rounded()
        return HStack(spacing: 1) {
            // Wide enough for a part turned up by hand past what its slider reaches, so leaving the field keeps it.
            TypedNumberField(title: "Value", value: shown,
                             range: min(range.lowerBound, shown)...max(range.upperBound, shown)) { value.wrappedValue = $0 }
            Text(verbatim: unit).font(.caption).frame(width: 11, alignment: .leading)
        }
    }

    private func preset(_ preset: PortraitRetouchOptions) { options = preset }

    private func create(in session: EditorSession) {
        var options = options
        options.frequencyRadius = autoFrequency ? nil : frequencyRadius
        options.smoothing = state.smoothing
        Task {
            await session.buildPortraitRetouch(options)
            // Built: on to the tools for working on it.
            if session.brushError == nil { page = .tools }
        }
    }

    /// Makes only the low and high frequency layers, at the radius chosen in the preview dialog.
    private func createFrequency(in session: EditorSession, radius: Double, auto: Bool) {
        autoFrequency = auto
        frequencyRadius = radius
        var options = PortraitRetouchOptions()
        options.frequencySeparation = true
        options.skinSmoothing = false
        options.neutralGray = false
        options.dualCurves = false
        options.inspection = false
        options.frequencyRadius = auto ? nil : radius
        options.smoothing = state.smoothing
        Task {
            await session.buildPortraitRetouch(options)
            if session.brushError == nil {
                state.read(session)
                page = .tools
            }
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

    private func sliderRow(_ title: LocalizedStringKey, value: Binding<Double>, range: ClosedRange<Double>, reset: Double,
                           unit: String, help: LocalizedStringKey, onRelease: @escaping () -> Void) -> some View {
        HStack(spacing: 8) {
            Text(title).frame(width: 84, alignment: .leading)
            AppSlider(value: value, in: range, step: 1, reset: reset) { editing in if !editing { onRelease() } }
                .accessibilityLabel(Text(title))
            number(Binding(get: { value.wrappedValue }, set: { value.wrappedValue = $0; onRelease() }), range, unit: unit)
        }
        .help(help)
    }

    private func brushTile(_ title: String, symbol: String, _ brush: RetouchBrush, painting: (brush: RetouchBrush, isReady: Bool)?,
                           session: EditorSession) -> some View {
        let layer = session.retouchLayer(for: brush)
        return PanelTile(symbol: symbol, title: title.localized, selected: painting?.brush == brush && painting?.isReady == true, height: 50) {
            if let layer { session.setUpRetouchBrush(on: layer.id, mask: brush.isOnMask) }
        }
        .disabled(layer == nil || !session.canEditLayers)
    }

    /// What the brush is on, and what white does there.
    private func brushNote(_ painting: (brush: RetouchBrush, isReady: Bool)?) -> some View {
        let text: LocalizedStringKey = switch painting {
        case (.gray, true)?: "Painting on the neutral gray: white lightens, black (X) darkens."
        case (.smoothing, true)?: "Painting on the smoothing’s mask: white smooths, black (X) takes it back."
        case (.lighten, true)?: "Painting on the lightening curve’s mask: white lightens, black (X) takes it back."
        case (.darken, true)?: "Painting on the darkening curve’s mask: white darkens, black (X) takes it back."
        case (_, false)?: "The brush isn’t on what is painted here but on the layer’s other part, where white paints white. Click its button above."
        case nil: "Choose what to paint on."
        }
        return Text(text).foregroundStyle(painting?.isReady == false ? Color.orange : .secondary)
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
    case auto = "Auto", pro = "Pro", makeup = "Makeup", recipes = "Recipes", setUp = "Set Up", tools = "Tools", looks = "Looks"
    var title: String { rawValue.localized }
}

/// What a look on the Portrait Retouch panel's Looks page goes on.
enum PortraitLookTarget: String, CaseIterable {
    case person = "Person", background = "Background"
    var title: String { rawValue.localized }
}

/// Held down, the canvas shows the photo without its adjustment and retouch layers; let go, they are back. Nothing in the project
/// changes: no layer is hidden, and there is nothing to undo.
private struct HoldToCompare: View {
    let session: EditorSession
    @State private var held = false

    var body: some View {
        Label(held ? "Showing Original" : "Hold to Compare", systemImage: "rectangle.lefthalf.inset.filled")
            .font(.callout).frame(maxWidth: .infinity, minHeight: 28)
            .background(held ? Color.accentColor.opacity(0.25) : Color.primary.opacity(0.06),
                        in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .contentShape(Rectangle())
            .opacity(session.canCompare || held ? 1 : 0.45)
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { _ in
                    guard !held, session.canCompare else { return }
                    held = true
                    session.beginCompare()
                }
                .onEnded { _ in
                    held = false
                    session.endCompare()
                })
            .onDisappear {
                held = false
                session.endCompare()
            }
            // Let go in another app, the release never arrives here.
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification)) { _ in
                held = false
                session.endCompare()
            }
            .help("Hold to see the photo without the adjustment and retouch layers, or hold \\ over the canvas. Nothing in the project changes")
            .accessibilityAddTraits(.isButton)
    }
}

/// Frequency Separation's radius with a live preview: the photo's low and high layers on a small crop around the largest
/// face (or the middle), worked out again as the radius moves, before the two layers are made.
@MainActor final class FrequencyPreviewModel: ObservableObject, Identifiable {
    let id = UUID()
    @Published private(set) var radius: Double
    @Published private(set) var low: CGImage?
    @Published private(set) var high: CGImage?
    @Published private(set) var autoRadius: Double?
    @Published private(set) var isManual: Bool
    @Published private(set) var isPreparing = true
    @Published private(set) var error: String?
    let range: ClosedRange<Double> = 0.5...200
    private var previewSource: CGImage?
    private var renderTask: Task<Void, Never>?
    private var previewToken = 0

    init(session: EditorSession, auto: Bool, radius: Double) {
        let image = session.retouchPhotoLayer?.asset?.image
        let width = image?.width ?? 1, height = image?.height ?? 1
        let start = auto ? PortraitPixels.frequencyRadius(faceWidth: nil, width: width, height: height) : radius
        self.radius = min(200, max(0.5, start))
        self.isManual = !auto
        guard let image else {
            isPreparing = false
            error = String(localized: "Frequency separation and skin smoothing work from a layer with pixels. Select the photo’s layer and try again.")
            return
        }
        previewSource = image.cropping(to: Self.crop(width: image.width, height: image.height, around: nil))
        Task { [weak self] in await self?.prepareFace(image) }
        render()
    }

    /// Looks for the largest face so the preview can show it, and gives Auto its radius from that face.
    private func prepareFace(_ image: CGImage) async {
        let width = image.width, height = image.height
        let found: (face: CGRect?, width: CGFloat?) = await Task.detached(priority: .userInitiated) {
            let factor = min(1, 1024 / CGFloat(max(width, height)))
            let small = (factor < 1 ? (try? PortraitPixels.scaled(image, by: factor)) : image) ?? image
            let face = PortraitPixels.faces(in: small).first.map {
                CGRect(x: $0.minX / factor, y: $0.minY / factor, width: $0.width / factor, height: $0.height / factor)
            }
            return (face, face.map(\.width))
        }.value
        guard !Task.isCancelled else { return }
        let auto = PortraitPixels.frequencyRadius(faceWidth: found.width, width: width, height: height)
        autoRadius = auto
        if !isManual {
            radius = auto
            render()
        }
        if let face = found.face, let cropped = image.cropping(to: Self.crop(width: width, height: height, around: face)) {
            previewSource = cropped
            render()
        }
        isPreparing = false
    }

    func changeRadius(to value: Double) {
        let clamped = min(range.upperBound, max(range.lowerBound, value))
        guard clamped != radius || !isManual else { return }
        isManual = true
        radius = clamped
        render()
    }

    func resetToAuto() {
        guard let autoRadius else { return }
        isManual = false
        radius = autoRadius
        render()
    }

    /// Works out the two previews off the main thread; a drag's earlier renders are dropped when newer ones arrive.
    private func render() {
        renderTask?.cancel()
        guard let image = previewSource else { return }
        let radius = self.radius
        previewToken += 1
        let token = previewToken
        renderTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(25))
            guard !Task.isCancelled else { return }
            let rendered = await Task.detached(priority: .userInitiated) {
                Result { try PortraitPixels.frequencySeparation(image, deep: nil, radius: radius) }
            }.value
            guard !Task.isCancelled, let self, self.previewToken == token else { return }
            switch rendered {
            case .success(let pair):
                low = pair.low
                high = pair.high
                error = nil
            case .failure(let failure):
                error = failure.localizedDescription
            }
        }
    }

    /// A crop about the largest face, at the photo's own pixels, no bigger than 480 by 320.
    private nonisolated static func crop(width: Int, height: Int, around face: CGRect?) -> CGRect {
        let cropWidth = min(width, 480), cropHeight = min(height, max(1, cropWidth * 2 / 3))
        let center = face.map { CGPoint(x: $0.midX, y: $0.midY) } ?? CGPoint(x: CGFloat(width) / 2, y: CGFloat(height) / 2)
        let x = min(max(0, (center.x - CGFloat(cropWidth) / 2).rounded()), CGFloat(width - cropWidth))
        let y = min(max(0, (center.y - CGFloat(cropHeight) / 2).rounded()), CGFloat(height - cropHeight))
        return CGRect(x: x, y: y, width: CGFloat(cropWidth), height: CGFloat(cropHeight))
    }
}

/// The sheet shown before Frequency Separation is made: the low and high layers on a crop of the photo, following the
/// radius slider, and a button that makes the pair at that radius.
private struct FrequencyPreviewSheet: View {
    @ObservedObject var model: FrequencyPreviewModel
    var showsHeading = true
    let onConfirm: (Double, Bool) -> Void
    let onCancel: () -> Void

    private var radius: Binding<Double> {
        Binding(get: { model.radius }, set: { model.changeRadius(to: $0) })
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if showsHeading {
                Text("Frequency Separation Preview").font(.headline)
            }
            HStack(spacing: 10) {
                previewCard("Low Frequency", detail: "Tone and color", image: model.low)
                previewCard("High Frequency", detail: "Texture (Linear Light)", image: model.high)
            }
            HStack(spacing: 8) {
                Text("Radius").frame(width: 54, alignment: .leading)
                AppSlider(value: radius, in: model.range, step: 0.5, reset: model.autoRadius)
                    .accessibilityLabel("Radius")
                TextField("Radius", value: radius, format: .number.precision(.fractionLength(0...1)))
                    .frame(width: 58).textFieldStyle(.roundedBorder).multilineTextAlignment(.trailing)
                    .unitSuffix("px")
                Text(String(format: "σ %.1f px", model.radius)).font(.caption).foregroundStyle(.secondary).monospacedDigit()
                if model.autoRadius != nil {
                    Button("Auto") { model.resetToAuto() }
                        .controlSize(.small)
                        .disabled(!model.isManual)
                        .help("Use the radius for the largest face (a 200th of its width)")
                }
            }
            if model.isPreparing {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.small)
                    Text("Preparing preview…").font(.caption).foregroundStyle(.secondary)
                }
            }
            if let error = model.error {
                Text(error).font(.caption).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Spacer()
                Button("Cancel") { onCancel() }
                    .keyboardShortcut(.cancelAction)
                Button("Create Layers") { onConfirm(model.radius, !model.isManual) }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
                    .disabled(model.low == nil || model.high == nil)
            }
        }
        .padding(20)
        .frame(width: 570)
    }

    @ViewBuilder private func previewCard(_ title: LocalizedStringKey, detail: LocalizedStringKey, image: CGImage?) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            ZStack {
                Rectangle().fill(.quaternary)
                if let image {
                    Image(decorative: image, scale: 1)
                        .resizable().interpolation(.medium).aspectRatio(contentMode: .fill)
                } else if model.isPreparing {
                    ProgressView().controlSize(.small)
                }
            }
            .frame(width: 250, height: 166)
            .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
            Text(title).font(.caption.weight(.semibold))
            Text(detail).font(.caption2).foregroundStyle(.secondary)
        }
    }
}

/// The Retouch menu's Frequency Separation dialog: makes the pair of layers at the radius chosen in the preview.
private struct FrequencyPreviewDialog: View {
    @ObservedObject var model: FrequencyPreviewModel
    let session: EditorSession
    let close: () -> Void

    var body: some View {
        FrequencyPreviewSheet(model: model, showsHeading: false) { radius, auto in
            close()
            var options = PortraitRetouchOptions()
            options.frequencySeparation = true
            options.skinSmoothing = false
            options.neutralGray = false
            options.dualCurves = false
            options.inspection = false
            options.frequencyRadius = auto ? nil : radius
            Task { await session.buildPortraitRetouch(options) }
        } onCancel: {
            close()
        }
        .padding(.top, PanelTitleBar.standardHeight)
    }
}
