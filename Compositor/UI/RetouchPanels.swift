import AppKit
import Combine
import SwiftUI
import UniformTypeIdentifiers

/// The Retouch menu's two panels, one each for the app: they work on whichever project is in front.
@MainActor enum RetouchPanels {
    private static let portrait = FloatingPanelController(name: "PortraitRetouch")
    private static let ai = FloatingPanelController(name: "AIPanel")

    @Observable final class Shown { var portrait = false }
    private static let shown = Shown()

    // Each has a close button: neither has a Cancel or Done to close it by, as the edit dialogs do.
    // Asked for again, Portrait Retouch comes back as it was left: on the same page, with a batch still at work in it.
    static func showPortrait(_ workspace: ProjectWorkspace) {
        shown.portrait = true
        guard !portrait.reopen() else { return }
        portrait.onClose = { shown.portrait = false }
        portrait.show(title: String(localized: "Portrait Retouch"), content: PortraitRetouchPanel(workspace: workspace), placement: .besideColumn, showsCloseButton: true)
    }

    static func closePortrait() {
        shown.portrait = false
        portrait.close()
    }

    static var isPortraitShown: Bool { shown.portrait }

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
    static let pageHeight: CGFloat = 556

    var body: some View {
        let session = self.session
        VStack(alignment: .leading, spacing: 12) {
            PanelTabs(selection: $page, options: PortraitPanelPage.allCases) { $0.title }
            PanelPages(page) { page in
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
            HoldToCompare(session: session, hearsKey: true).id(ObjectIdentifier(session))
        }
        .panelFrame(width: 400, margin: 20)
        // The layers are what the sliders show: read again whenever the page changes, and when an undo, the Layers panel or
        // another project in front has changed them.
        .onChange(of: page) { state.read(session) }
        .onChange(of: session.retouchState) { state.read(session) }
        // The faces, for the pages that list them: looked for once in a photo, after it has been still for a moment.
        .task(id: faceSearch(session)) {
            guard faceSearch(session) != nil, session.portraitPeople == nil, (try? await Task.sleep(for: .milliseconds(250))) != nil else { return }
            await session.findPortraitFaces()
        }
    }

    /// A page with something at its foot: that stays in sight, and what is over it scrolls.
    private func pageWithFoot(@ViewBuilder _ content: () -> some View, @ViewBuilder foot: () -> some View) -> some View {
        let content = content()
        return VStack(alignment: .leading, spacing: 12) {
            PanelScrollView(margin: 20) { VStack(alignment: .leading, spacing: 12) { content } }
            foot()
        }
    }

    /// One click: the faces found, skin smoothed, tone evened, eyes, teeth and lips brightened, each a layer behind its
    /// own mask. The strength can be changed afterwards without working it out again; anything else is the other pages.
    private func autoPage(_ session: EditorSession) -> some View {
        let built = session.hasAutoPortrait
        return pageWithFoot {
            PanelCard {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 6) {
                        Button { runAuto(session, rebuild: false) } label: {
                            Label(built ? "Update Auto Portrait" : "Auto Portrait", systemImage: "wand.and.stars").frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.studioPrimary).controlSize(.large)
                        .disabled(!session.canBuildPortraitRetouch || session.retouchPhotoLayer == nil)
                        .help(built ? "Finds the faces again and adds the parts switched on since. Masks you painted, opacities and curves stay as they are; a part switched off is hidden, not removed."
                              : "Finds the faces and retouches skin, eyes, teeth and lips in one go, as layers you can still change")
                        if built {
                            Button { runAuto(session, rebuild: true) } label: { Image(systemName: "arrow.counterclockwise") }
                                .buttonStyle(.studio).controlSize(.large)
                                .disabled(!session.canBuildPortraitRetouch || session.retouchPhotoLayer == nil)
                                .help("Rebuild from scratch: finds the faces again and replaces every part, masks you painted included")
                                .accessibilityLabel("Rebuild from Scratch")
                        }
                        if session.isProjectBusy { ProgressView().controlSize(.small) }
                    }
                    .padding(.bottom, 2)
                    if session.isAutoPortraitBehind { behindNote }
                    HStack(spacing: 8) {
                        Text("Strength").nameColumn()
                        AppSlider(value: autoEdits.strength, in: 0...100, step: 1, reset: AutoPortraitOptions().strength) { editing in
                            tuning = editing
                            if editing { session.beginEdit(String(localized: "Auto Portrait Strength")) } else { session.endEdit() }
                        }
                        .accessibilityLabel("Strength")
                        number(autoEdits.strength, 0...100, unit: "%")
                    }
                    .help("How far every part goes; changing it needs no recalculation")
                    if let note = autoReport.note { Text(note).noteStyle() }
                    HStack(spacing: 8) {
                        Text("Style").nameColumn()
                        CompositorSegmentedPicker("Style", selection: autoEdits.style, options: AutoPortraitStyle.allCases) { Text($0.title) }
                            .buttonSizing(.flexible)
                    }
                }
            }
            PanelCard("Parts", symbol: "checklist", info: "Each part is a layer with its own mask in the Auto Portrait folder: repaint a mask, change its opacity or edit it like any layer. The Tools page has the brushes.") {
                LazyVGrid(columns: Self.threeColumns, spacing: 6) {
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
                .toggleStyle(.studioTile)
            }
            PanelCard("Body Skin", symbol: "figure.arms.open", info: "Ears, neck, chest, arms and hands, more gently than the face. If something else comes with them, such as a cup of the skin’s own color, paint it out of the mask on the Pro page.") {
                VStack(alignment: .leading, spacing: 6) {
                    bodyRow(session, .bodySmoothing, "Skin Smoothing", autoEdits.bodySmoothing)
                    bodyRow(session, .bodyTone, "Even Tone", autoEdits.bodyTone)
                }
            }
            facesCard(session, session.autoPortraitFaces, session.autoPortraitFaceShares, named: String(localized: "Auto Portrait Faces"),
                      info: "How much of the retouch each face takes, from left to right in the photo: 0% leaves that face as it was.") {
                session.setAutoPortraitFaceShares($0, standalone: !tuning)
            }
        } foot: {
            HStack(spacing: 6) {
                let hides = session.isAutoPortraitShown || !built
                Button { session.toggleAutoPortrait() } label: {
                    Label(hides ? "Show Original" : "Show Retouched", systemImage: hides ? "eye.slash" : "eye").frame(maxWidth: .infinity)
                }
                .help("Hides or shows the retouch, to compare with the photo as it was")
                Button { session.removeAutoPortrait() } label: { Label("Remove", systemImage: "trash").frame(maxWidth: .infinity) }
                    .help("Remove")
            }
            .controlSize(.large).disabled(!built || !session.canEditLayers)
        }
    }

    /// Beside an Update button, once the photo isn't what the retouch was made from.
    private var behindNote: some View {
        Text("The photo has changed since. Click Update for the retouch to follow it.").noteStyle()
    }

    /// Each part on its own: how much of it, how it's shaped, and the brush to paint where it goes. They change the layers
    /// the Auto page made, as they're moved; a part that isn't there yet is made by turning it on there and redoing.
    private func proPage(_ session: EditorSession) -> some View {
        PanelScrollView(margin: 20) {
            VStack(alignment: .leading, spacing: 12) {
                if !session.hasAutoPortrait {
                    PanelCard {
                        HStack(spacing: 8) {
                            Text("Make the Auto Portrait first: these controls tune what it made, part by part.").noteStyle()
                            Spacer(minLength: 0)
                            Button("Auto") { page = .auto }
                        }
                    }
                }
                PanelCard("Skin", symbol: "face.dashed", info: "Skin Tone works on the face and on the body’s skin: fairer or more tanned, warmer or cooler.") {
                    proPart(session, .smoothing, "Skin Smoothing")
                    proPart(session, .blemishes, "Blemishes")
                    proPart(session, .tone, "Even Tone")
                    proPart(session, .pores, "Pores")
                    proPart(session, .wrinkles, "Wrinkles", extra: [("Lift", \.wrinkleLift, 0...40)])
                    proPart(session, .deShine, "De-shine", extra: [("Depth", \.deShineDepth, 0...40)])
                    proPart(session, .glow, "Skin Glow", extra: [("Lift", \.glowLift, 0...40)])
                    proPart(session, .skinTone, "Skin Tone",
                            extra: [("Fair", \.skinFair, -100...100), ("Warmth", \.skinWarmth, -100...100)])
                }
                PanelCard("Body Skin", symbol: "figure.arms.open") {
                    proPart(session, .bodySmoothing, "Skin Smoothing")
                    proPart(session, .bodyTone, "Even Tone")
                }
                PanelCard("Eyes", symbol: "eye") {
                    proPart(session, .eyeWhites, "Eye Whites",
                            extra: [("Brighten", \.eyeWhitesLift, 0...50), ("Veins", \.eyeVeins, 0...30)])
                    proPart(session, .catchLight, "Catch Lights", extra: [("Lift", \.catchLightLift, 0...100)])
                    proPart(session, .irises, "Irises", extra: [("Contrast", \.irisContrast, 0...40)])
                    proPart(session, .underEyes, "Under Eyes", extra: [("Lift", \.underEyeLift, 0...50)])
                    proPart(session, .brows, "Brows", extra: [("Depth", \.browDepth, 0...50)])
                }
                PanelCard("Mouth", symbol: "mouth") {
                    proPart(session, .teeth, "Teeth",
                            extra: [("Brighten", \.teethLift, 0...50), ("Yellow", \.teethYellow, 0...40)])
                    proPart(session, .lips, "Lips",
                            extra: [("Contrast", \.lipsContrast, 0...30), ("Red", \.lipsRed, 0...40), ("Depth", \.lipsDepth, 0...30)])
                }
                PanelCard("Face", symbol: "person.crop.square") {
                    proPart(session, .highlights, "Highlights", extra: [("Lift", \.highlightLift, 0...40)])
                    proPart(session, .contour, "Contour", extra: [("Depth", \.contourDepth, 0...40)])
                    proPart(session, .relight, "Relight",
                            extra: [("Lift", \.relightLift, 0...50), ("Warmth", \.relightWarmth, -100...100),
                                    ("Direction", \.relightAngle, 0...360)])
                    if session.hasAutoPortraitPart(.relight) {
                        Text("Direction takes effect when Auto Portrait is redone.").noteStyle().padding(.leading, Self.indent)
                    }
                }
            }
        }
    }

    /// A part of the body's skin on the Auto page: on or off, and how much.
    private func bodyRow(_ session: EditorSession, _ part: AutoPortraitPart, _ title: LocalizedStringKey, _ isOn: Binding<Bool>) -> some View {
        HStack(spacing: 8) {
            nameToggle(title, isOn)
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
    /// `held`: the shares as the project has them, 0…1; `name`, what undo calls a change of them.
    @ViewBuilder private func facesCard(_ session: EditorSession, _ faces: [CGRect], _ held: [Double], named name: String, info: LocalizedStringKey,
                                        _ set: @escaping ([Double]) -> Void) -> some View {
        if faces.count >= 2 {
            // Read from the folder's mask each time, not kept here: after an undo the sliders show what the project holds.
            let shares = held.map { ($0 * 100).rounded() }
            PanelCard("Faces", symbol: "person.2", info: info) {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(Array(faces.enumerated()), id: \.offset) { index, box in
                        HStack(spacing: 8) {
                            faceThumbnail(session, box)
                            Text("Face \(index + 1)").nameColumn(indent: 26 + 8)
                            let share = Binding(get: { index < shares.count ? shares[index] : 100 },
                                                set: { value in
                                                    var next = shares
                                                    if index < next.count { next[index] = value }
                                                    set(next.map { $0 / 100 })
                                                })
                            AppSlider(value: share, in: 0...100, step: 1, reset: 100) { editing in
                                tuning = editing
                                if editing { session.beginEdit(name) } else { session.endEdit() }
                            }
                            .accessibilityLabel(Text("Face \(index + 1)"))
                            number(share, 0...100, unit: "%")
                        }
                    }
                }
                .disabled(!session.canEditLayers)
            }
        }
    }

    /// The photo to look for faces in, while a page is open that lists them; nil when there is nothing to look for.
    private func faceSearch(_ session: EditorSession) -> ObjectIdentifier? {
        guard page == .recipes || (page == .auto && session.hasAutoPortrait) || (page == .makeup && session.hasMakeup) else { return nil }
        return session.retouchPhotoLayer?.asset.map { ObjectIdentifier($0.image) }
    }

    /// Who each face is, for a recipe that treats women, men and children apart: chosen here, never guessed.
    @ViewBuilder private func peopleCard(_ session: EditorSession, _ recipe: PortraitRecipe?) -> some View {
        if let recipe, let photo = session.retouchPhotoLayer?.id, let people = session.portraitPeople, !people.isEmpty {
            let own: LocalizedStringKey = "“\(recipe.name)” has amounts of its own for women, men and children. Choose who each face is, then Apply: it’s never guessed from the picture, and Anyone takes the look as it is."
            PanelCard("Who Is Who", symbol: "person.2", info: recipe.hasVariants ? own : nil) {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(Array(people.enumerated()), id: \.offset) { index, person in
                        HStack(spacing: 8) {
                            faceThumbnail(session, person.box)
                            Text("Face \(index + 1)").rowLabel()
                            Spacer(minLength: 0)
                            StudioPopUp("Face \(index + 1)", selection: Binding(get: { person.kind }, set: { autoReport.choose($0, for: index, layer: photo) }),
                                        shows: person.kind?.title ?? String(localized: "Anyone")) {
                                Text("Anyone").tag(PersonKind?.none)
                                ForEach(PersonKind.allCases, id: \.self) { Text($0.title).tag(PersonKind?.some($0)) }
                            }
                            .fixedSize()
                        }
                    }
                    .disabled(!recipe.hasVariants)
                    if !recipe.hasVariants { Text("“\(recipe.name)” treats everyone alike.").noteStyle() }
                }
            }
        }
    }

    /// A version's shares of the look: a slider for each part that is on, and for the makeup and the face shape.
    private var variantSliders: some View {
        let parts: [(AutoPortraitPart, String)] = [
            (.smoothing, "Skin Smoothing"), (.blemishes, "Blemishes"), (.tone, "Even Tone"), (.pores, "Pores"), (.wrinkles, "Wrinkles"),
            (.deShine, "De-shine"), (.glow, "Skin Glow"), (.skinTone, "Skin Tone"), (.bodySmoothing, "Body Smoothing"), (.bodyTone, "Body Tone"),
            (.eyeWhites, "Eye Whites"), (.catchLight, "Catch Lights"), (.irises, "Irises"), (.underEyes, "Under Eyes"), (.brows, "Brows"),
            (.teeth, "Teeth"), (.lips, "Lips"), (.highlights, "Highlights"), (.contour, "Contour"), (.relight, "Relight")]
        let key = variantKind.rawValue, version = variants[key] ?? VariantRecipe()
        return VStack(alignment: .leading, spacing: 6) {
            CompositorSegmentedPicker("Version", selection: $variantKind, options: PersonKind.allCases) { Text($0.plural) }.buttonSizing(.flexible)
            ForEach(parts.filter { $0.0.isOn(auto) }, id: \.0) { part, title in
                shareSlider(title, version.share(of: part) * 100, reset: VariantRecipe.starting(variantKind).share(of: part) * 100) { variants[key, default: VariantRecipe()].amounts = (version.amounts ?? [:]).merging(["\(part)": $0]) { $1 } }
            }
            shareSlider("Makeup", version.makeupShare(for: variantKind) * 100,
                        reset: VariantRecipe.starting(variantKind).makeupShare(for: variantKind) * 100) { variants[key, default: VariantRecipe()].makeup = $0 }
            shareSlider("Face Shape", version.faceShapeShare * 100, reset: VariantRecipe.starting(variantKind).faceShapeShare * 100) { variants[key, default: VariantRecipe()].faceShape = $0 }
            HStack {
                Text("Percent of the look’s own amounts.").noteStyle()
                Spacer(minLength: 0)
                Button("Reset") { variants[key] = .starting(variantKind) }.controlSize(.small).disabled(version == .starting(variantKind))
            }
        }
    }

    private func shareSlider(_ title: String, _ value: Double, reset: Double, _ change: @escaping (Double) -> Void) -> some View {
        HStack(spacing: 8) {
            Text(title.localized).nameColumn()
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

    /// A part's row: its amount, its own settings, and the brush on its mask. One that isn't made has nothing to set yet, so
    /// it only says so.
    private func proPart(_ session: EditorSession, _ part: AutoPortraitPart, _ title: LocalizedStringKey,
                         extra: [(LocalizedStringKey, WritableKeyPath<AutoPortraitOptions, Double>, ClosedRange<Double>)] = []) -> some View {
        let there = session.hasAutoPortraitPart(part)
        let amount = Binding(get: { auto.amount(part) }, set: { autoEdits.wrappedValue.amounts[part] = $0 })
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Text(title).nameColumn()
                if there {
                    proSlider(title, amount, 0...100, reset: AutoPortraitOptions().amount(part), unit: "%")
                    Button { session.paintAutoPortrait(part) } label: { Image(systemName: "paintbrush.pointed") }
                        .buttonStyle(.borderless).help("Paint this part’s mask: white adds, black (X) takes away")
                        .frame(width: Self.brushWidth)
                } else {
                    Spacer(minLength: 0)
                    Text("not made").noteStyle()
                }
            }
            // How it's shaped, under how much of it: the same columns, their names under its name.
            if there {
                ForEach(Array(extra.enumerated()), id: \.offset) { _, row in
                    HStack(spacing: 8) {
                        Text(row.0).nameColumn(indent: Self.indent)
                        proSlider(row.0, Binding(get: { auto[keyPath: row.1] }, set: { autoEdits.wrappedValue[keyPath: row.1] = $0 }),
                                  row.2, reset: AutoPortraitOptions()[keyPath: row.1], unit: "")
                    }
                    .padding(.leading, Self.indent).padding(.trailing, Self.brushWidth + 8)
                }
            }
        }
        .opacity(there ? 1 : 0.75)
        .disabled(there && !session.canEditLayers)
        .help(there ? "" : "Not made yet: switch it on on the Auto page and update.")
    }

    /// The columns the pages' rows share: how far in the rows under another one start, at its name past its checkbox; the
    /// names, which every slider starts after, as wide as the longest beside a checkbox takes, which in Chinese is less; and
    /// the brush at the end.
    fileprivate static let indent: CGFloat = 21, brushWidth: CGFloat = 18
    fileprivate static let nameWidth: CGFloat = {
        let names = ["Skin Smoothing", "Even Tone", "Colored Lenses"].map { ($0.localized as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: 12)]).width }
        return min(108, max(72, indent + (names.max() ?? 0).rounded(.up)))
    }()
    /// The tiles in rows of three.
    private static let threeColumns = Array(repeating: GridItem(.flexible(), spacing: 6), count: 3)

    /// A checkbox in the name column, for a row that is on or off.
    private func nameToggle(_ title: LocalizedStringKey, _ isOn: Binding<Bool>) -> some View {
        Toggle(isOn: isOn) { Text(title).rowName().opacity(isOn.wrappedValue ? 1 : 0.6) }
            .toggleStyle(.studio).frame(width: Self.nameWidth, alignment: .leading)
    }

    private func proSlider(_ title: LocalizedStringKey, _ value: Binding<Double>, _ range: ClosedRange<Double>, reset: Double,
                           unit: String) -> some View {
        // The project the edit is begun in, should another be in front by its end.
        let session = session
        return HStack(spacing: 8) {
            AppSlider(value: value, in: range, step: 1, reset: reset, origin: range.lowerBound < 0 ? 0 : nil) { editing in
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
        return pageWithFoot {
            PanelCard("Looks", symbol: "sparkles") {
                LazyVGrid(columns: Self.threeColumns, spacing: 6) {
                    ForEach(MakeupLook.allCases, id: \.self) { look in
                        let o = look.options
                        Button { makeupEdits.wrappedValue = o } label: {
                            HStack(spacing: 6) {
                                Circle().fill(color(o.lipstick.color)).frame(width: 12, height: 12)
                                    .overlay(Circle().strokeBorder(CompositorAppearance.swatchEdge, lineWidth: 0.5))
                                Text(look.title)
                            }
                            .studioTile(makeup.isLike(o))
                        }
                        .buttonStyle(.plain).accessibilityAddTraits(makeup.isLike(o) ? .isSelected : [])
                    }
                }
            }
            PanelCard("Items", symbol: "paintpalette") {
                VStack(alignment: .leading, spacing: 6) {
                    makeupRow(session, .lipstick, "Lipstick", \.lipstick)
                    HStack(spacing: 8) {
                        Text("Finish").nameColumn(indent: Self.indent)
                        CompositorSegmentedPicker("Finish", selection: makeupEdits.finish, options: LipFinish.allCases) { Text($0.title) }
                            .buttonSizing(.flexible)
                    }
                    .padding(.leading, Self.indent).padding(.bottom, 4).disabled(!makeup.lipstick.isOn)
                    makeupRow(session, .blush, "Blush", \.blush)
                    makeupRow(session, .shadow, "Eye Shadow", \.shadow)
                    makeupRow(session, .liner, "Eyeliner", \.liner)
                    makeupRow(session, .aegyo, "Aegyo-sal", \.aegyo, hasColor: false)
                    makeupRow(session, .brows, "Brow Tint", \.brows)
                    makeupRow(session, .lenses, "Colored Lenses", \.lenses)
                    makeupRow(session, .hair, "Hair Color", \.hair)
                    // Under the sliders, where the row's own color and strength are.
                    HStack(spacing: 6) {
                        ForEach(Array(Self.hairColors.enumerated()), id: \.offset) { _, c in
                            Button { makeupEdits.wrappedValue.hair = MakeupItem(isOn: true, color: c, amount: makeup.hair.amount) } label: {
                                Circle().fill(color(c)).frame(width: 18, height: 18)
                                    .overlay(Circle().strokeBorder(CompositorAppearance.swatchEdge, lineWidth: 0.5))
                            }
                            .buttonStyle(.plain)
                        }
                        Spacer(minLength: 0)
                    }
                    .padding(.leading, Self.nameWidth + 8)
                    HStack(spacing: 8) {
                        Text("Lightness").nameColumn(indent: Self.indent)
                        AppSlider(value: makeupEdits.hairLift, in: 0...60, step: 1, reset: MakeupOptions().hairLift) { editing in
                            tuning = editing
                            if editing { session.beginEdit(String(localized: "Makeup")) } else { session.endEdit() }
                        }
                        .accessibilityLabel("Lightness")
                        number(makeupEdits.hairLift, 0...60)
                    }
                    // Ends where the rows' sliders do, short of the color and the brush.
                    .padding(.leading, Self.indent).padding(.trailing, Self.colorWidth + 8 + Self.brushWidth + 8)
                    .disabled(!makeup.hair.isOn)
                }
            }
            facesCard(session, session.makeupFaces, session.makeupFaceShares, named: String(localized: "Makeup Faces"),
                      info: "How much of the makeup each face wears, from left to right in the photo: 0% leaves that face as it was.") {
                session.setMakeupFaceShares($0, standalone: !tuning)
            }
        } foot: {
            if session.isMakeupBehind { behindNote }
            HStack(spacing: 6) {
                Button { Task { await session.buildMakeup(makeup, rebuild: false) } } label: {
                    Text(built ? "Update Makeup" : "Apply Makeup").frame(maxWidth: .infinity)
                }
                    .buttonStyle(.studioPrimary).controlSize(.large)
                    .disabled(!session.canBuildPortraitRetouch || session.retouchPhotoLayer == nil)
                    .help(built ? "Finds the faces again and adds the items switched on since. The layers already there keep the masks you painted."
                          : "Finds the faces and puts the makeup on as layers you can still change")
                if built {
                    Button { Task { await session.buildMakeup(makeup, rebuild: true) } } label: { Image(systemName: "arrow.counterclockwise") }
                        .buttonStyle(.studio).controlSize(.large)
                        .disabled(!session.canBuildPortraitRetouch || session.retouchPhotoLayer == nil)
                        .help("Rebuild from scratch: finds the faces again and replaces every item, masks you painted included")
                        .accessibilityLabel("Rebuild from Scratch")
                }
                let shown: LocalizedStringKey = session.isMakeupShown || !built ? "Show Original" : "Show Retouched"
                Button { session.toggleMakeup() } label: { Image(systemName: session.isMakeupShown || !built ? "eye.slash" : "eye") }
                    .controlSize(.large).disabled(!built || !session.canEditLayers).help(shown).accessibilityLabel(shown)
                Button { session.removeMakeup() } label: { Image(systemName: "trash") }
                    .controlSize(.large).disabled(!built || !session.canEditLayers).help("Remove").accessibilityLabel("Remove")
                if session.isProjectBusy { ProgressView().controlSize(.small) }
            }
        }
    }

    /// One makeup item's row: on or off, its color, how strong, and the brush on its mask.
    private func makeupRow(_ session: EditorSession, _ part: MakeupPart, _ title: LocalizedStringKey,
                           _ item: WritableKeyPath<MakeupOptions, MakeupItem>, hasColor: Bool = true) -> some View {
        let binding = Binding(get: { color(makeup[keyPath: item].color) },
                              set: { picked in pickColor(session) { makeupEdits.wrappedValue[keyPath: item].color = makeupColor(picked) } })
        return HStack(spacing: 8) {
            nameToggle(title, Binding(get: { makeup[keyPath: item].isOn }, set: { makeupEdits.wrappedValue[keyPath: item].isOn = $0 }))
            HStack(spacing: 8) {
                let amount = Binding(get: { makeup[keyPath: item].amount }, set: { makeupEdits.wrappedValue[keyPath: item].amount = $0 })
                AppSlider(value: amount, in: 0...100, step: 1, reset: MakeupOptions()[keyPath: item].amount) { editing in
                    tuning = editing
                    if editing { session.beginEdit(String(localized: "Makeup")) } else { session.endEdit() }
                }
                .accessibilityLabel("Strength")
                number(amount, 0...100, unit: "%")
            }
            .disabled(!makeup[keyPath: item].isOn)
            // Its place is kept where an item has no color, so the sliders end together.
            Group {
                if hasColor {
                    let shape = RoundedRectangle(cornerRadius: PanelCorner.small, style: .continuous)
                    // The middle of the system's color well, without its wide rim: what it hides lies in the gaps beside it.
                    ColorPicker(title, selection: binding, supportsOpacity: false).labelsHidden().fixedSize()
                        .frame(width: Self.colorWidth, height: 16).clipShape(shape)
                        .overlay { shape.strokeBorder(CompositorAppearance.swatchEdge, lineWidth: 0.5).allowsHitTesting(false) }
                        .opacity(makeup[keyPath: item].isOn ? 1 : 0.45)
                } else { Color.clear }
            }
            .frame(width: Self.colorWidth, height: 22)
            Button { session.paintMakeup(part) } label: { Image(systemName: "paintbrush.pointed") }
                .buttonStyle(.borderless).help("Paint this item’s mask: white adds, black (X) takes away")
                .disabled(!session.hasMakeupPart(part))
                .frame(width: Self.brushWidth)
        }
    }

    /// A makeup row's color.
    private static let colorWidth: CGFloat = 28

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
        return PanelScrollView(margin: 20) {
            VStack(alignment: .leading, spacing: 12) {
                PanelCard("Recipes", symbol: "list.bullet.rectangle") {
                    VStack(alignment: .leading, spacing: 8) {
                        ForEach(recipes, id: \.name) { recipe in
                            HStack(spacing: 8) {
                                Button { chosenRecipe = recipe.name } label: {
                                    Image(systemName: chosen?.name == recipe.name ? "largecircle.fill.circle" : "circle")
                                        .foregroundStyle(chosen?.name == recipe.name ? CompositorAppearance.ink.opacity(0.92) : CompositorAppearance.secondaryText)
                                }
                                .buttonStyle(.borderless).help("Use this recipe for a batch")
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(recipe.name).font(PanelText.group).lineLimit(1)
                                    Text(recipe.summary).font(PanelText.note).foregroundStyle(CompositorAppearance.secondaryText).lineLimit(1)
                                }
                                Spacer(minLength: 0)
                                if recipe.hasVariants {
                                    Image(systemName: "person.2").font(PanelText.note).foregroundStyle(.secondary)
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
                PanelCard("Save This Look", symbol: "square.and.arrow.down", info: "Keeps the Auto and Makeup pages’ settings as they are now, and what the project has of the rest.") {
                    VStack(alignment: .leading, spacing: 8) {
                        TextField("Recipe name", text: $recipeName).textFieldStyle(.compositor)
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
                        .toggleStyle(.studio).font(PanelText.row)
                        Toggle("Versions for women, men and children", isOn: $keepVariants).toggleStyle(.studio).font(PanelText.row)
                            .help("Lighter on men and children, with no makeup, for faces you say are theirs")
                        if keepVariants {
                            DisclosureGroup("Amounts", isExpanded: $showsVariants) { variantSliders.padding(.top, 6) }.font(PanelText.row)
                        }
                        HStack(spacing: 6) {
                            Button { saveRecipe() } label: { Text("Save").frame(maxWidth: .infinity) }
                                .disabled(recipeName.trimmingCharacters(in: .whitespaces).isEmpty || saved(kept).isEmpty)
                            Button { importRecipe() } label: { Text("Import…").frame(maxWidth: .infinity) }
                        }
                    }
                }
                PanelCard("Batch", symbol: "square.stack.3d.up", info: "Each photo is opened, retouched with the chosen recipe and saved as a new file; the originals are never changed. A photo with no face is skipped if the recipe retouches faces.") {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack(spacing: 10) {
                            Button { chooseBatchPhotos() } label: { Text("Choose Photos…").frame(maxWidth: .infinity) }
                            Group {
                                if batchFiles.isEmpty { Text("None chosen") } else { Text("\(batchFiles.count) photos") }
                            }
                            .noteStyle().frame(maxWidth: .infinity, alignment: .leading)
                        }
                        HStack(spacing: 10) {
                            Button { chooseBatchFolder() } label: { Text("Choose Folder…").frame(maxWidth: .infinity) }
                            Text(batchFolder?.lastPathComponent ?? "None chosen".localized).lineLimit(1).truncationMode(.middle).noteStyle()
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        if chosen?.hasVariants == true { batchPeopleRows }
                        VStack(alignment: .leading, spacing: 4) {
                            HStack(spacing: 8) {
                                Text("Format").nameColumn()
                                StudioPopUp("Format", selection: $batchOutput, shows: batchFormatName) {
                                    Text(verbatim: "JPEG").tag(BatchOutput.jpeg)
                                    Text(verbatim: "PNG").tag(BatchOutput.png)
                                    Section("Export Presets") {
                                        ForEach(exportChoices.presets) { Text(verbatim: $0.title).tag(BatchOutput.preset($0.id)) }
                                    }
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .help("JPEG or PNG at full size, or one of the presets from File › Export As with its quality, size, suffix, color and metadata")
                            }
                            Text(verbatim: batchFormat.summary).lineLimit(2).noteStyle().padding(.leading, Self.nameWidth + 8)
                        }
                        .disabled(batch.isRunning)
                        HStack(spacing: 8) {
                            if batch.isRunning {
                                Button("Stop") { batch.cancel() }
                                ProgressView(value: Double(batch.done), total: Double(max(1, batch.total))).frame(maxWidth: .infinity)
                                Text("\(batch.done)/\(batch.total)").font(PanelText.note).monospacedDigit()
                            } else {
                                Button { runBatch(chosen, session) } label: { Text("Retouch \(batchFiles.count) Photos").frame(maxWidth: .infinity) }
                                    .buttonStyle(.studioPrimary).controlSize(.large)
                                    .disabled(chosen == nil || batchFiles.isEmpty || batchFolder == nil || !session.canBuildPortraitRetouch)
                            }
                        }
                        if batch.isRunning { Text(batch.current).lineLimit(1).noteStyle() }
                        else if batch.total > 0 {
                            Text("Done: \(batch.done - batch.failures.count) of \(batch.total) retouched.").font(PanelText.note)
                        }
                        ForEach(batch.failures, id: \.self) { Text($0).font(PanelText.note).foregroundStyle(.red).lineLimit(2) }
                        ForEach(batch.notes, id: \.self) { Text($0).font(PanelText.note).foregroundStyle(CompositorAppearance.warning).lineLimit(2) }
                    }
                }
                if let recipeMessage { Text(recipeMessage).font(PanelText.note).foregroundStyle(.red) }
            }
        }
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

    private var batchFormatName: String {
        switch batchOutput {
        case .png: "PNG"
        case .preset(let id): exportChoices.presets.first { $0.id == id }?.title ?? "JPEG"
        case .jpeg: "JPEG"
        }
    }

    /// Who the batch's people are: all of them, and photo by photo where that is someone else.
    private var batchPeopleRows: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                HStack(spacing: 2) {
                    Text("People").rowName()
                    StudioInfo("Everyone in a photo is taken for the same. For one with men, women and children together, open it and choose face by face under Who Is Who.")
                }
                .frame(width: Self.nameWidth, alignment: .leading)
                PanelTabs(selection: $batchEveryone, options: [PersonKind?.none] + PersonKind.allCases.map { .some($0) }, height: 26) {
                    $0?.plural ?? String(localized: "Anyone")
                }
                .accessibilityElement(children: .contain).accessibilityLabel("People")
            }
            if !batchFiles.isEmpty {
                // The scroller goes in the card's own margin.
                PanelScrollView(margin: 12) {
                    LazyVStack(alignment: .leading, spacing: 2) {
                        ForEach(batchFiles, id: \.self) { file in
                            HStack(spacing: 8) {
                                Text(file.lastPathComponent).font(PanelText.note).lineLimit(1).truncationMode(.middle)
                                Spacer(minLength: 0)
                                StudioPopUp("People", selection: Binding(get: { batchPeople[file] }, set: { batchPeople[file] = $0 }),
                                            shows: batchPeople[file].map { $0?.plural ?? String(localized: "Anyone") } ?? String(localized: "As above")) {
                                    Text("As above").tag(PersonKind??.none)
                                    Text("Anyone").tag(PersonKind??.some(nil))
                                    ForEach(PersonKind.allCases, id: \.self) { Text($0.plural).tag(PersonKind??.some($0)) }
                                }
                                .controlSize(.small).fixedSize()
                            }
                        }
                    }
                }
                .frame(height: min(120, CGFloat(batchFiles.count) * 22))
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
        pageWithFoot {
            HStack(spacing: 6) {
                presetTile(.daily, "Everyday", symbol: "sun.max",
                           help: "Neutral gray for light and shade, the skin brushed smooth, and the inspection views")
                presetTile(.studio, "Studio", symbol: "camera.aperture",
                           help: "Frequency separation, neutral gray and dual curves for retouching by hand, and the inspection views")
            }
            PanelCard {
                VStack(alignment: .leading, spacing: 8) {
                    PanelSwitchRow(isOn: $options.frequencySeparation, title: "Frequency Separation",
                                   note: "Low frequency for tone and color, high frequency for texture and blemishes (Linear Light)") {
                        radiusRow("Radius", indent: Self.indent, auto: $autoFrequency, value: $frequencyRadius, range: 0.5...200,
                                  help: "The blur that splits them; Auto takes a 200th of the face’s width")
                        Button { previewFrequencies(session) } label: { Label("Preview…", systemImage: "eye") }
                            .controlSize(.small).disabled(!session.canPreviewFrequencies)
                            .help("Drag the radius and see the low and high layers before they are made")
                    }
                    PanelSwitchRow(isOn: $options.skinSmoothing, title: "Skin Smoothing",
                                   note: "A smoothed copy behind a black mask: paint white where the skin should be smoothed") {
                        smoothingRows(session, indent: Self.indent)
                    }
                    PanelSwitchRow(isOn: $options.neutralGray, title: "Neutral Gray",
                                   note: "50% gray in Soft Light: paint white to lighten, black to darken")
                    PanelSwitchRow(isOn: $options.dualCurves, title: "Dual Curves",
                                   note: "A lightening and a darkening curve, each behind a black mask to paint on")
                    PanelSwitchRow(isOn: $options.inspection, title: "Inspection Layers",
                                   note: "Hidden black-and-white and color views, tuned to the face, for checking light and skin tone")
                }
            }
        } foot: {
            HStack(spacing: 8) {
                Button { create(in: session) } label: { Text("Create").frame(maxWidth: .infinity) }
                    .buttonStyle(.studioPrimary).controlSize(.large)
                    .disabled(!session.canBuildPortraitRetouch || options.isEmpty)
                if session.isProjectBusy { ProgressView().controlSize(.small) }
            }
        }
    }

    /// How the skin is smoothed. With a smoothing in the project, letting go of a slider works that one out again, behind its
    /// mask as it was painted.
    private func smoothingRows(_ session: EditorSession, indent: CGFloat = 0) -> some View {
        let settings = $state.smoothing
        let redo = { if session.skinSmoothingSettings != nil { Task { await state.redoSmoothing(in: session) } } }
        return VStack(alignment: .leading, spacing: 6) {
            radiusRow("Blemish Size", indent: indent,
                      auto: Binding(get: { state.smoothing.radius == nil },
                                    set: { state.smoothing.radius = $0 ? nil : smoothingRadius; redo() }),
                      value: Binding(get: { state.smoothing.radius ?? smoothingRadius },
                                     set: { smoothingRadius = $0; if state.smoothing.radius != nil { state.smoothing.radius = $0; redo() } }),
                      range: 2...300, help: "About the size of what to smooth away; Auto takes a 60th of the face’s width")
            sliderRow("Strength", indent: indent, value: settings.amount, range: 0...100, reset: SkinSmoothingSettings().amount, unit: "%",
                      help: "How far spots, red marks and blotches go. Freckles, moles and hair stay", onRelease: redo)
            sliderRow("Texture", indent: indent, value: settings.texture, range: 0...100, reset: SkinSmoothingSettings().texture, unit: "%",
                      help: "How much of the skin’s finest texture, its pores, stays", onRelease: redo)
            sliderRow("Edges", indent: indent, value: settings.edges, range: 0...100, reset: SkinSmoothingSettings().edges, unit: "%",
                      help: "How well edges are kept, such as an eye, a lip or a strand of hair. Higher keeps fainter ones too, and smooths less; lower evens more out, and blurs the soft edges with it",
                      onRelease: redo)
            if session.skinSmoothingLayer != nil {
                HStack(spacing: 8) {
                    let asMade = session.skinSmoothingSettings != nil
                    if !asMade {
                        Text("Painted on since, or made before the project was opened: smooth again for the sliders to count.").noteStyle()
                    }
                    Spacer(minLength: 0)
                    Button("Smooth Again") { Task { await state.redoSmoothing(in: session, anyway: true) } }
                        .controlSize(.small).disabled(!session.canBuildPortraitRetouch)
                        .help("Makes the smoothed copy again from the photo as it is now, such as after healing it. The mask stays; what was painted on the copy itself is replaced")
                    if asMade { StudioInfo("The sliders change the smoothing already there. Your mask stays.").flushTrailing() }
                }
            }
        }
    }

    /// A preset as a tile, lit while the parts it switches on are the ones on.
    private func presetTile(_ preset: PortraitRetouchOptions, _ title: LocalizedStringKey, symbol: String,
                            help: LocalizedStringKey) -> some View {
        let on = matches(preset)
        return Button { self.preset(preset) } label: {
            Label(title, systemImage: symbol).studioTile(on)
        }
        .buttonStyle(.plain).accessibilityAddTraits(on ? .isSelected : [])
        .help(help)
    }

    /// The parts `preset` switches on are the ones on.
    private func matches(_ preset: PortraitRetouchOptions) -> Bool {
        options.frequencySeparation == preset.frequencySeparation && options.skinSmoothing == preset.skinSmoothing
            && options.neutralGray == preset.neutralGray && options.dualCurves == preset.dualCurves && options.inspection == preset.inspection
    }

    /// The brush set up for each part, Liquify's tools and the inspection views.
    private func tools(_ session: EditorSession) -> some View {
        let names = PortraitRetouchNames.self
        let built = RetouchBrush.allCases.contains { session.retouchLayer(for: $0) != nil }
        let liquifying = session.tool == .blur && session.blurMode == .liquify, painting = session.retouchBrush
        // It scrolls, as the Auto and Pro pages do: its cards are taller together than the page.
        return PanelScrollView(margin: 20) { VStack(alignment: .leading, spacing: 12) {
            PanelCard("Brush", symbol: "paintbrush.pointed") {
                if built {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack(spacing: 6) {
                            brushTile("Dodge & Burn", symbol: "circle.lefthalf.filled", .gray, painting: painting, session: session)
                                .help("The Brush on the neutral gray, soft at 6%: white lightens, X swaps to black, which darkens")
                            brushTile("Smooth Skin", symbol: "sparkles", .smoothing, painting: painting, session: session)
                                .help("The Brush on the skin smoothing’s mask, soft at 30%: each stroke smooths a little more")
                            brushTile("Lighten Curve", symbol: "sun.max", .lighten, painting: painting, session: session)
                            brushTile("Darken Curve", symbol: "moon", .darken, painting: painting, session: session)
                        }
                        // White does something else on each, so what the brush is on is said, and when it is on the wrong thing.
                        brushNote(painting).font(PanelText.note).fixedSize(horizontal: false, vertical: true)
                    }
                } else {
                    HStack(spacing: 8) {
                        Text("Create the retouch layers on the Set Up page first; the brushes for them are here.")
                            .noteStyle()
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
                        PanelTile(symbol: mode.symbol, title: mode.tileTitle, selected: liquifying && session.brushSettings.liquify == mode,
                                  height: 46, hint: mode.title) { session.selectLiquify(mode) }
                    }
                }
                .disabled(session.document == nil)
                .help("To freeze what shouldn’t move, as with Photoshop’s Freeze Mask, select what should first: everything outside the selection stays where it is")
                HStack(spacing: 6) {
                    Button { LiquifyWorkspace.openFilter(.faceLiquify, on: session) } label: { Text("Face-Aware Liquify…").frame(maxWidth: .infinity) }
                        .help("Finds the faces and reshapes their eyes, nose, mouth and face shape with sliders, without a brush")
                    Button { LiquifyWorkspace.openFilter(.bodyLiquify, on: session) } label: { Text("Body Liquify…").frame(maxWidth: .infinity) }
                        .help("Finds the body and slims the waist, shoulders, arms and legs, lengthens the legs and shrinks the head with sliders")
                }
                .controlSize(.large)
                .disabled(!session.canBeginFilter(.faceLiquify) || session.filterEdit != nil || session.hueSaturation != nil)
            }
            PanelCard("Background Blur", symbol: "camera.aperture") {
                let blurred = session.hasBackgroundBlur
                HStack(spacing: 8) {
                    Text("Strength").nameColumn()
                    // Worked out again when the slider is let go, or a number typed: its mask stays as it was painted.
                    let reblur = { _ = Task { await state.redoBlur(in: session) } }
                    AppSlider(value: $state.blur.amount, in: 5...100, step: 1, reset: BackgroundBlurSettings().amount) { editing in
                        if !editing { reblur() }
                    }
                    .accessibilityLabel("Strength")
                    number(Binding(get: { state.blur.amount }, set: { state.blur.amount = $0; reblur() }), 5...100)
                }
                Toggle("Blur farther things more", isOn: $state.blur.usesDepth).toggleStyle(.studio).font(PanelText.row).frame(minHeight: 22)
                    .help("Goes by the picture’s depth: what stands beside the person stays sharp. Uses a small depth model, downloaded the first time (about 2.6 MB); without it the whole background blurs alike")
                HStack(spacing: 6) {
                    Button { Task { await state.redoBlur(in: session, rebuild: true) } } label: {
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
                        .noteStyle()
                }
            }
            PanelCard("Inspect", symbol: "eye") {
                HStack(spacing: 6) {
                    Button { session.toggleInspection(blackWhite: true) } label: { Text("Black & White").frame(maxWidth: .infinity) }
                        .help("Shows or hides the black-and-white view, for light and dark patches")
                    Button { session.toggleInspection(blackWhite: false) } label: { Text("Color").frame(maxWidth: .infinity) }
                        .help("Shows or hides the color view: even skin shows gray, redness red, a cast under the eyes blue")
                }
                .controlSize(.large)
                .disabled(session.retouchLayer(marked: names.inspectionMark) == nil || !session.canEditLayers)
            }
        } }
    }

    /// A look for the person and another for the background, each a Color Lookup layer behind its own mask.
    private func looks(_ session: EditorSession) -> some View {
        let isPerson = lookTarget == .person
        let look = Binding(get: { isPerson ? personLook : backgroundLook },
                           set: { if isPerson { personLook = $0 } else { backgroundLook = $0 } })
        let on = Binding(get: { isPerson ? personLookOn : backgroundLookOn },
                         set: { if isPerson { personLookOn = $0 } else { backgroundLookOn = $0 } })
        let applied = session.portraitLooks
        return pageWithFoot {
            HStack(spacing: 8) {
                Text("Apply To").nameColumn()
                CompositorSegmentedPicker("Apply To", selection: $lookTarget, options: PortraitLookTarget.allCases) { Text($0.title) }
                    .buttonSizing(.flexible)
            }
            // In line with the rows inside the card.
            .padding(.horizontal, 12)
            PanelCard {
                HStack(spacing: 8) {
                    Toggle(isOn: on) { Text(isPerson ? "A look on the person" : "A look on the background").font(PanelText.heading) }.toggleStyle(.studio)
                    Spacer(minLength: 0)
                    StudioInfo("Each part is a Color Lookup layer with its own mask: double-click it to change the look, or paint its mask.").flushTrailing()
                }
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
        } foot: {
            HStack(spacing: 8) {
                Button {
                    Task {
                        await session.applyPortraitLooks(person: personLookOn ? personLook : nil,
                                                         background: backgroundLookOn ? backgroundLook : nil)
                    }
                } label: {
                    Text(applied.person != nil || applied.background != nil ? "Update" : "Apply").frame(maxWidth: .infinity)
                }
                .buttonStyle(.studioPrimary).controlSize(.large)
                .disabled(!session.canBuildPortraitRetouch || session.retouchPhotoLayer == nil
                          || (!personLookOn && !backgroundLookOn && applied.person == nil && applied.background == nil))
                if session.isProjectBusy { ProgressView().controlSize(.small) }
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
        let session = session
        return HStack(spacing: 8) {
            Text(title).nameColumn()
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
        // Wide enough for a part turned up by hand past what its slider reaches, so leaving the field keeps it.
        return TypedNumberField(title: "Value", value: shown,
                                range: min(range.lowerBound, shown)...max(range.upperBound, shown), unit: unit) { value.wrappedValue = $0 }
    }

    private func preset(_ preset: PortraitRetouchOptions) { options = preset }

    /// The two layers seen before they are made, on their own: then on to the tools for working on them.
    private func previewFrequencies(_ session: EditorSession) {
        session.beginFrequencyPreview(auto: autoFrequency, radius: frequencyRadius) { radius, auto in
            autoFrequency = auto
            frequencyRadius = radius
        } made: {
            state.read(session)
            page = .tools
        }
    }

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

    private func radiusRow(_ title: LocalizedStringKey, indent: CGFloat, auto: Binding<Bool>, value: Binding<Double>,
                           range: ClosedRange<Double>, help: LocalizedStringKey) -> some View {
        HStack(spacing: 8) {
            Text(title).nameColumn(indent: indent)
            Toggle("Auto", isOn: auto).font(PanelText.row)
            Spacer(minLength: 0)
            TextField(title, value: Binding(get: { value.wrappedValue }, set: { value.wrappedValue = min(range.upperBound, max(range.lowerBound, $0)) }),
                      format: .number.precision(.fractionLength(0...1)))
                .frame(width: CompositorFieldStyle.sliderWidth).textFieldStyle(.compositor).multilineTextAlignment(.trailing)
                .font(PanelText.row.monospacedDigit()).controlSize(.small)
                .unitSuffix("px")
                .disabled(auto.wrappedValue)
        }
        .help(help)
    }

    private func sliderRow(_ title: LocalizedStringKey, indent: CGFloat, value: Binding<Double>, range: ClosedRange<Double>, reset: Double,
                           unit: String, help: LocalizedStringKey, onRelease: @escaping () -> Void) -> some View {
        HStack(spacing: 8) {
            Text(title).nameColumn(indent: indent)
            AppSlider(value: value, in: range, step: 1, reset: reset) { editing in if !editing { onRelease() } }
                .accessibilityLabel(Text(title))
            number(Binding(get: { value.wrappedValue }, set: { value.wrappedValue = $0; onRelease() }), range, unit: unit)
        }
        .help(help)
    }

    private func brushTile(_ title: String, symbol: String, _ brush: RetouchBrush, painting: (brush: RetouchBrush, isReady: Bool)?,
                           session: EditorSession) -> some View {
        let layer = session.retouchLayer(for: brush)
        return PanelTile(symbol: symbol, title: title.localized, selected: painting?.brush == brush && painting?.isReady == true, height: 46) {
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
        return Text(text).foregroundStyle(painting?.isReady == false ? CompositorAppearance.warning : CompositorAppearance.secondaryText)
    }
}

/// Generative edits through an AI service the person has set up in Settings › AI: objects removed, a selection filled
/// from a description, the background replaced, or the canvas grown. A result goes in as a new layer whose mask shows it
/// only where it belongs, over the active layer; the other results stay a click away.
struct AIPanel: View {
    let workspace: ProjectWorkspace
    @State private var task = AIImageTask.remove
    /// Each task's own text, for as long as the panel is there: what one was told isn't sent with another.
    @State private var prompts: [AIImageTask: String] = [:]
    @State private var count = 2
    @State private var top = 0
    @State private var left = 0
    @State private var bottom = 0
    @State private var right = 0
    @FocusState private var promptFocused: Bool
    @Environment(\.openSettings) private var openSettings
    private var generation: AIGeneration { AIGeneration.shared }
    private var store: AIProviderStore { AIProviderStore.shared }
    private var session: EditorSession { workspace.current.session }

    var body: some View {
        let session = self.session, generation = self.generation, store = self.store
        VStack(alignment: .leading, spacing: 12) {
            // The service, set up in Settings › AI.
            HStack(spacing: 8) {
                Text("Service").nameColumn()
                StudioPopUp("Service", selection: Binding(get: { store.selectedID }, set: { store.selectedID = $0 }),
                            shows: store.selected?.name ?? String(localized: "None")) {
                    if store.providers.isEmpty { Text("None").tag(UUID?.none) }
                    ForEach(store.providers) { Text($0.name).tag(Optional($0.id)) }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                Button {
                    UserDefaults.standard.set(CompositorSettingsView.aiPage, forKey: CompositorSettingsView.pageKey)
                    openSettings()
                } label: { Label("Settings", systemImage: "gearshape") }
                .help("Add and set up AI services in Settings")
            }
            // What to do, a tile each.
            HStack(spacing: 8) {
                ForEach(AIImageTask.allCases, id: \.self) { kind in
                    PanelTile(symbol: Self.symbol(kind), title: kind.title, selected: task == kind) { task = kind }
                }
            }
            VStack(alignment: .leading, spacing: 8) {
                Text(hint).noteStyle()
                promptField
                if task == .expand { expandOptions(session: session) }
            }
            // The same for every task, as the panel is sized once: the prompt takes what the others leave.
            .frame(height: 150)
            HStack(spacing: 16) {
                Toggle("Larger Images", isOn: Binding(get: { store.sendsLargeImages }, set: { store.sendsLargeImages = $0 }))
                    .help("A large area goes at its own size to services that take one, for a sharper result. It can cost more.")
                Toggle("Match Color and Grain", isOn: Binding(get: { store.matchesResults }, set: { store.matchesResults = $0 }))
                    .help("What’s filled or removed is matched to the color and grain around it.")
            }
            .font(PanelText.row)
            HStack(spacing: 8) {
                Stepper(value: $count, in: 1...4) { Text("Results: \(count)").rowLabel() }
                // How it goes is said where the results will be; once they are there, here, and what went wrong at the foot.
                if generation.thumbnails.isEmpty || generation.error != nil { Spacer(minLength: 0) } else {
                    message.lineLimit(2).multilineTextAlignment(.trailing).frame(maxWidth: .infinity, alignment: .trailing).help(messageText)
                }
                if generation.isRunning {
                    ProgressView().controlSize(.small)
                    Button("Stop") { generation.stop() }.controlSize(.large)
                } else {
                    Button {
                        generation.start(task, prompt: prompts[task, default: ""], count: count,
                                         expansion: AIEdges(top: top, left: left, bottom: bottom, right: right), session: session)
                    } label: { Label("Generate", systemImage: "sparkles") }
                    .buttonStyle(.studioPrimary).controlSize(.large)
                    .keyboardShortcut(.return, modifiers: .command)
                    .disabled(session.document == nil || store.selected == nil)
                }
            }
            results(session: session)
            if let error = generation.error, !generation.thumbnails.isEmpty {
                Text(error).font(PanelText.note).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
            } else {
                Text(privacy(store.selected)).noteStyle()
            }
        }
        .padding(20)
        .frame(width: 420)
    }

    /// What to generate, in a box as tall as the task leaves it.
    private var promptField: some View {
        let task = self.task
        return TextField(placeholder, text: Binding(get: { prompts[task, default: ""] }, set: { prompts[task] = $0 }), axis: .vertical)
            .textFieldStyle(.plain).font(PanelText.row).focused($promptFocused)
            .lineLimit(task == .expand ? 1...2 : 1...5)
            .padding(.horizontal, 6).padding(.vertical, 5)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .contentShape(Rectangle())
            .onTapGesture { promptFocused = true }
            .fieldBox(focused: promptFocused)
            // Another field for each task, so letters still being composed in one don't end up in the next.
            .id(task)
    }

    /// What went wrong, or how it goes.
    private var messageText: String { generation.error ?? generation.status }
    private var message: some View {
        Text(messageText).font(PanelText.note).foregroundStyle(generation.error == nil ? CompositorAppearance.secondaryText : .red)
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
        HStack(alignment: .top, spacing: 8) {
            Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 6) {
                GridRow { edge("Top", $top); edge("Bottom", $bottom) }
                GridRow { edge("Left", $left); edge("Right", $right) }
            }
            Spacer(minLength: 0)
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

    /// Two cells of the edges' grid: the name and the field.
    @ViewBuilder private func edge(_ title: LocalizedStringKey, _ value: Binding<Int>) -> some View {
        Text(title).rowLabel()
        TextField(title, value: Binding(get: { value.wrappedValue }, set: { value.wrappedValue = min(20_000, max(0, $0)) }),
                  format: .number)
            .font(PanelText.row.monospacedDigit()).controlSize(.small)
            .frame(width: 72).textFieldStyle(.compositor).multilineTextAlignment(.trailing)
            .unitSuffix("px")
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

    /// The results as thumbnails, the one in use outlined; before any, a place saying where they'll be, how it goes and
    /// what went wrong.
    private func results(session: EditorSession) -> some View {
        let generation = self.generation
        let shape = RoundedRectangle(cornerRadius: PanelCorner.control, style: .continuous)
        return Group {
            if generation.thumbnails.isEmpty {
                VStack(spacing: 6) {
                    Image(systemName: "photo.on.rectangle.angled").font(.title2).foregroundStyle(.tertiary)
                    if messageText.isEmpty { Text("Results show here: click one to use it.").noteStyle() } else {
                        message.multilineTextAlignment(.center).lineLimit(3).padding(.horizontal, 12).help(messageText)
                    }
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
                        .frame(maxWidth: .infinity).frame(height: 88)
                        .overlay {
                            if generation.chosen == index { shape.strokeBorder(Studio.mark, lineWidth: 2) }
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

private extension View {
    /// A row's name on its one line, a little smaller where the English doesn't fit.
    func rowName() -> some View { rowLabel().lineLimit(1).allowsTightening(true).minimumScaleFactor(0.75) }

    /// A row's name, in the column all the pages' rows keep for it, so their sliders start together. `indent` is how far in
    /// the row starts itself, under the one it belongs to.
    func nameColumn(indent: CGFloat = 0) -> some View {
        rowName().frame(width: PortraitRetouchPanel.nameWidth - indent, alignment: .leading)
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
struct HoldToCompare: View {
    let session: EditorSession
    var isCompact = false
    /// In a window of its own, where the canvas doesn't hear the backslash.
    var hearsKey = false
    @State private var held = false
    @State private var keyMonitor: Any?
    @State private var panel = PanelWindow()

    var body: some View {
        let isHeld = held || session.isComparing
        HStack(spacing: 6) {
            HoldToCompareLabel(held: isHeld, isCompact: isCompact)
        }
            .holdButton(held: isHeld, height: 26)
            .opacity(session.canCompare || isHeld ? 1 : 0.45)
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
            .background { if hearsKey { PanelWindowReader(panel: panel) } }
            .onAppear {
                guard hearsKey, keyMonitor == nil else { return }
                keyMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .keyUp]) { [session, panel] event in
                    if event.type == .keyDown { guard let window = event.window, window === panel.window else { return event } }
                    return session.holdsCompare(event, typing: event.window?.firstResponder is NSText) ? nil : event
                }
            }
            .onDisappear {
                if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
                keyMonitor = nil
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
