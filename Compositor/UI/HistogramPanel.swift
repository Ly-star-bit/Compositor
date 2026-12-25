import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// The View menu's panel of scopes: the whole picture's tones and colors, there for as long as it is open, apart from the
/// filter dialogs' own histograms.
@MainActor enum HistogramPanels {
    private static let controller = FloatingPanelController(name: "Histogram")
    /// Kept while the app runs, with its reference, though the panel is closed.
    static let scopes = DocumentScopes()
    /// Whether the panel is open, kept between launches: it is a view to leave on, as the Navigator is.
    static let visibleKey = "histogram.visible"
    /// The app is quitting, and every window is being closed on the way out.
    static var isTerminating = false

    static var isVisible: Bool { UserDefaults.standard.bool(forKey: visibleKey) }

    /// A close button: the panel has no Cancel or Done to close it by, as the edit dialogs do.
    static func show(_ workspace: ProjectWorkspace) {
        // Not while the app is quitting: its windows are closed on the way out, which is not the person closing this.
        controller.onClose = {
            scopes.stop()
            if !isTerminating { UserDefaults.standard.set(false, forKey: visibleKey) }
        }
        controller.onResize = { [weak workspace] in workspace.map { giveKeysBack(to: $0) } }
        follower = follower ?? NotificationCenter.default.addObserver(forName: NSWindow.didResignKeyNotification, object: nil, queue: nil) { note in
            MainActor.assumeIsolated { gaveUpKeys(note.object as? NSWindow) }
        }
        let least = HistogramPanelView.size(for: HistogramPanelView.storedModes)
        controller.show(title: String(localized: "Histogram and Scopes"), content: HistogramPanelView(workspace: workspace), showsCloseButton: true,
                        sizing: .init(least: HistogramPanelView.least, opening: least, key: "histogram.size"))
        UserDefaults.standard.set(true, forKey: visibleKey)
    }

    static func hide() {
        UserDefaults.standard.set(false, forKey: visibleKey)
        controller.close()
        // The panel only leaves the screen: its views stay, and don't hear of it.
        scopes.stop()
    }

    /// The window that had the keyboard before the panel took it.
    private static weak var typedIn: NSWindow?
    private static var follower: NSObjectProtocol?
    static func gaveUpKeys(_ window: NSWindow?) {
        // Nor the dialog a reference is chosen in, which opens from the panel.
        guard let window, window.identifier != controller.identifier, !(window is NSSavePanel) else { return }
        typedIn = window
    }
    static func keyboardOwner(of workspace: ProjectWorkspace) -> NSWindow? { typedIn.flatMap { $0.isVisible ? $0 : nil } ?? workspace.window }
    /// Once something in the panel has been used the keyboard goes back to where it was, so the tools' keys, or a dialog's
    /// Return, go on working.
    static func giveKeysBack(to workspace: ProjectWorkspace) {
        guard controller.isKey else { return }
        keyboardOwner(of: workspace)?.makeKey()
    }

    /// More scopes have been ticked: the panel grows to hold them.
    static func makeRoom(for modes: [CameraRawScopeMode]) { controller.grow(to: HistogramPanelView.size(for: modes)) }

    static func setVisible(_ visible: Bool, workspace: ProjectWorkspace) {
        if visible { show(workspace) } else { hide() }
    }

    /// Opens the panel again when a window appears and it was left open: not while tests host the app, and not
    /// when it is open already.
    static func restore(_ workspace: ProjectWorkspace) {
        guard isVisible, !controller.isVisible, !CompositorApplicationDelegate.runsTests else { return }
        show(workspace)
    }

    /// ⌘W closes the panel then, as it does Settings, not the project behind it.
    static func contains(_ window: NSWindow) -> Bool { window.identifier == controller.identifier }
}

struct HistogramPanelView: View {
    let workspace: ProjectWorkspace
    var scopes = HistogramPanels.scopes
    /// Which scopes the panel shows, kept between launches with the panel itself; and the one it showed in the versions that
    /// had it show one alone.
    @AppStorage(Self.modesKey) private var modesStored = ""
    @AppStorage(Self.modeKey) private var modeStored = ""
    @AppStorage("histogram.region") private var regionStored = ScopeRegion.whole.rawValue
    @AppStorage("histogram.zoom") private var zoomStored = 1
    @AppStorage(ScopeGraph.skinLineKey) private var showsSkinLine = true
    @Environment(\.colorScheme) private var colorScheme
    private var palette: ToneGraph.Palette { ToneGraph.Palette(light: colorScheme == .light) }
    private var session: EditorSession { workspace.current.session }
    /// The pixels drawn in place of a layer's own, by identity: a movie's current frame and a shape's color being
    /// chosen. Neither is in the document, so neither leaves a revision behind.
    private var previewedImages: [ObjectIdentifier] {
        [session.moviePreview?.frame.image, session.shapeColorPreview?.image].compactMap { $0.map(ObjectIdentifier.init) }
    }

    private static let modesKey = "histogram.scopes", modeKey = "histogram.scope"
    /// The scopes ticked, in the menu's order: never none.
    static func modes(_ stored: String, before: String) -> [CameraRawScopeMode] {
        let named = Set(stored.split(separator: ",").map(String.init)), found = CameraRawScopeMode.allCases.filter { named.contains($0.rawValue) }
        return found.isEmpty ? [CameraRawScopeMode(rawValue: before) ?? .histogram] : found
    }
    static var storedModes: [CameraRawScopeMode] {
        modes(UserDefaults.standard.string(forKey: modesKey) ?? "", before: UserDefaults.standard.string(forKey: modeKey) ?? "")
    }
    private var modes: [CameraRawScopeMode] { Self.modes(modesStored, before: modeStored) }
    private var region: ScopeRegion { ScopeRegion(rawValue: regionStored) ?? .whole }
    private var zoom: Int { [1, 2, 4].contains(zoomStored) ? zoomStored : 1 }

    /// The panel's content with these scopes as it opens, and the least it can be made.
    static func size(for modes: [CameraRawScopeMode]) -> CGSize {
        let around: CGFloat = 100
        switch modes.count {
        case 0, 1: return CGSize(width: 340, height: (modes.first ?? .histogram).height + around)
        case 2: return CGSize(width: 360, height: modes.reduce(0) { $0 + min($1.height, 200) + 20 } + around)
        default: return CGSize(width: 620, height: 2 * 220 + around)
        }
    }
    static let least = CGSize(width: 300, height: 190)
    /// How many columns `count` scopes go in, in `size`: as many as leave each the largest, one being about half as wide again
    /// as it's high.
    static func columns(_ count: Int, in size: CGSize) -> Int {
        guard count > 1 else { return 1 }
        func room(_ columns: Int) -> CGFloat {
            min(size.width / CGFloat(columns) / 1.5, size.height / CGFloat((count + columns - 1) / columns))
        }
        return (1...count).max { room($0) < room($1) } ?? 1
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            header
            graphs
            clipping
            notes
            if let info = session.exposureInfo { exposure(info) }
        }
        .padding(14)
        .frame(minWidth: Self.least.width, maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .onAppear { follow() }
        // A stroke or a dragged slider changes the picture many times a second.
        .onChange(of: session.brushRevision) { _, _ in scopes.measure() }
        // So does an edit that leaves no stroke behind: an opacity, a blend mode, a layer shown or hidden, Undo.
        .onChange(of: session.history.currentRevision) { _, _ in scopes.measure() }
        // And one being tried before it is committed: the opacity slider, and the blend menu's preview.
        .onChange(of: session.activeLayer?.opacity) { _, _ in scopes.measure() }
        .onChange(of: session.blendPreview?.mode) { _, _ in scopes.measure() }
        // And what the canvas draws that leaves nothing in the history: an effect panel's sliders, the frame a movie
        // is showing, a shape's color being chosen, and the layers held back while a photo is compared.
        .onChange(of: session.editingEffects) { _, _ in scopes.measure() }
        .onChange(of: session.document?.compareHidden) { _, _ in scopes.measure() }
        .onChange(of: previewedImages) { _, _ in scopes.measure() }
        // A layer being moved, which is an edit only once it's let go.
        .onChange(of: session.transformEdit?.draft) { _, _ in scopes.measure() }
        // Closed, the panel is only off screen: its views still hear of this.
        .onChange(of: workspace.selectedID) { _, _ in if scopes.isOpen { follow() } }
        .onChange(of: [modesStored, modeStored, regionStored, String(zoomStored)]) { _, _ in scopes.show(modes, zoom: zoom, region: region) }
        .background { ScopeRegionFollower(scopes: scopes) }
    }

    /// Does something in the panel, and leaves the keyboard where it was.
    private func act(_ body: () -> Void) {
        body()
        HistogramPanels.giveKeysBack(to: workspace)
    }

    private func follow() {
        scopes.follow(session)
        scopes.show(modes, zoom: zoom, region: region)
    }

    /// The scopes ticked, what they count, and the reference.
    private var header: some View {
        HStack(spacing: 10) {
            Menu { scopeChoices } label: {
                Text(modes.count == 1 ? modes[0].title : String(localized: "Scopes")).font(.system(size: 13, weight: .semibold))
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .help("Choose what the panel shows: one scope or several at once.")
            .accessibilityLabel("Scope options")
            ScopeRegionMenu(region: region != .whole && scopes.has(region) ? region : .whole, isFinding: scopes.findsSkin, has: { scopes.has($0) }) { chosen in
                act {
                    regionStored = chosen.rawValue
                    scopes.show(modes, zoom: zoom, region: chosen)
                }
            }
            Spacer(minLength: 0)
            ScopePointerReadout(scopes: scopes)
            Menu {
                Button("Use Current Picture as Reference") { act { scopes.keepAsReference(named: workspace.current.title) } }.disabled(scopes.scope == nil)
                Button("Choose Reference Photo…") { act(chooseReference) }
                Divider()
                Toggle("Show Reference", isOn: Binding(get: { scopes.showsReference }, set: { shows in act { scopes.showsReference = shows } })).disabled(scopes.reference == nil)
                Button("Remove Reference") { act(scopes.removeReference) }.disabled(scopes.reference == nil)
            } label: {
                Text(Image(systemName: "photo.on.rectangle")).foregroundStyle(scopes.reference == nil || !scopes.showsReference ? AnyShapeStyle(.primary) : AnyShapeStyle(palette.reference))
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .help("A picture to match this one by: its scopes are drawn under this one’s.")
            .accessibilityLabel("Reference")
        }
    }

    @ViewBuilder private var scopeChoices: some View {
        ForEach(CameraRawScopeMode.allCases, id: \.self) { mode in Toggle(mode.title, isOn: scopeBinding(mode)) }
        if modes.contains(.vectorscope) {
            Divider()
            Toggle("Skin Line", isOn: Binding(get: { showsSkinLine }, set: { shows in act { showsSkinLine = shows } }))
        }
    }

    /// One of the menu's scopes, ticked while it is shown. The last one stays.
    private func scopeBinding(_ mode: CameraRawScopeMode) -> Binding<Bool> {
        Binding(get: { modes.contains(mode) }, set: { shows in
            let wanted = CameraRawScopeMode.allCases.filter { $0 == mode ? shows : modes.contains($0) }
            act {
                guard !wanted.isEmpty else { return }
                modesStored = wanted.map(\.rawValue).joined(separator: ",")
                if shows { HistogramPanels.makeRoom(for: wanted) }
            }
        })
    }

    private var graphs: some View {
        GeometryReader { room in
            let modes = modes, columns = Self.columns(modes.count, in: room.size)
            VStack(spacing: 8) {
                ForEach(Array(stride(from: 0, to: modes.count, by: columns)), id: \.self) { first in
                    HStack(spacing: 8) {
                        ForEach(modes[first..<min(modes.count, first + columns)], id: \.self) { graph($0, isNamed: modes.count > 1) }
                    }
                }
            }
        }
        .frame(minHeight: 60)
        .contextMenu { scopeChoices }
    }

    private func graph(_ mode: CameraRawScopeMode, isNamed: Bool) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            if isNamed { Text(mode.title).font(.caption).foregroundStyle(.secondary) }
            // The tones of a small copy fall in clumps, which a larger sample does not even out: the line is evened twice
            // here, so the panel reads the picture's shape rather than each bin's own count.
            ScopeGraph(mode: mode, scope: scopes.scope, reference: scopes.showsReference ? scopes.referenceScope : nil, showsSkinLine: showsSkinLine, evened: 2)
                .toneGraphWell(palette)
                .overlay { ScopePointer(scopes: scopes, mode: mode) }
                .overlay(alignment: .topTrailing) {
                    if mode == .vectorscope { ScopeZoomButton(zoom: zoom) { zoom in act { zoomStored = zoom } } }
                }
                .help(mode.help)
        }
    }

    private func chooseReference() {
        scopes.referenceMessage = nil
        let panel = NSOpenPanel()
        panel.allowedContentTypes = UTType.importableImages.filter { $0 != .svg }
        panel.allowsMultipleSelection = false
        panel.message = String(localized: "Choose a photo to compare the scopes with")
        guard panel.runModal() == .OK, let url = panel.url else { return }
        Task { await scopes.chooseReference(url) }
    }

    /// The reference, and what could not be counted as asked.
    @ViewBuilder private var notes: some View {
        if let reference = scopes.reference {
            HStack(spacing: 6) {
                Image(decorative: reference.image, scale: 1).resizable().interpolation(.high).scaledToFill()
                    .frame(width: 26, height: 20).clipShape(RoundedRectangle(cornerRadius: 3, style: .continuous))
                Text(reference.name).lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 0)
                Button { act { scopes.showsReference.toggle() } } label: { Image(systemName: scopes.showsReference ? "eye" : "eye.slash") }
                    .help("Show or hide the reference in the scopes.")
                    .accessibilityLabel("Show Reference")
                    .accessibilityValue(scopes.showsReference ? Text("On") : Text("Off"))
                Button { act(scopes.removeReference) } label: { Image(systemName: "xmark") }
                    .help("Remove Reference")
                    .accessibilityLabel("Remove Reference")
            }
            .buttonStyle(.plain)
            .font(.caption)
            .foregroundStyle(.secondary)
        }
        if let message = scopes.referenceMessage { note(Text(message)) }
        if region == .skin {
            if let message = scopes.skinMessage { note(Text("\(message) The whole picture is counted.")) }
            else if scopes.showsReference, scopes.referenceHasNoSkin { note(Text("The reference shows no skin: all of it is counted.")) }
        }
        if scopes.showsReference {
            if scopes.referenceIsWhole { note(Text("All of the reference is counted: it has no such part of its own.")) }
            else if scopes.referenceAloneIsKept { note(Text("The reference is still counted only in the part it was kept with.")) }
        }
    }
    private func note(_ text: Text) -> some View {
        text.font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }

    /// How much of the picture is cut off at each end, as Capture One prints it under its histogram.
    private var clipping: some View {
        HStack(spacing: 6) {
            clipped(shadows: true, share: scopes.scope?.shadowClipping ?? 0)
            Spacer(minLength: 0)
            clipped(shadows: false, share: scopes.scope?.highlightClipping ?? 0)
        }
        .font(.caption.monospacedDigit())
        .foregroundStyle(.secondary)
    }

    private func clipped(shadows: Bool, share: Double) -> some View {
        let tint = shadows ? Color(red: 0.24, green: 0.48, blue: 1) : Color(red: 1, green: 0.28, blue: 0.26)
        // A share under a tenth of a percent rounds to nothing, and "0%" would say there is no clipping at all.
        let text = share > 0 && share < 0.001 ? String(localized: "Under 0.1%")
            : share.formatted(.percent.precision(.fractionLength(0...1)))
        let label = shadows ? String(localized: "Shadows \(text)") : String(localized: "Highlights \(text)")
        return HStack(spacing: 4) {
            if shadows { triangle(tint, lit: share > 0) }
            Text(label)
            if !shadows { triangle(tint, lit: share > 0) }
        }
        .help(shadows ? "How much of what is counted reaches black in a channel: the highest of the three channels' shares, each pixel counted by its opacity."
              : "How much of what is counted reaches white in a channel: the highest of the three channels' shares, each pixel counted by its opacity.")
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(label)
    }

    /// The key that marks each end, in the color Camera Raw paints the clipped pixels when its own is switched on.
    private func triangle(_ tint: Color, lit: Bool) -> some View {
        Image(systemName: "triangle.fill")
            .font(.system(size: 7, weight: .bold))
            .foregroundStyle(lit ? tint : palette.ink.opacity(0.35))
    }

    /// What the camera recorded, as Capture One prints it under its histogram: ISO, shutter and aperture.
    private func exposure(_ info: ExposureInfo) -> some View {
        HStack(spacing: 14) {
            ForEach([info.isoText, info.shutterText, info.apertureText].compactMap { $0 }, id: \.self) { Text($0) }
            Spacer(minLength: 0)
        }
        .font(.caption.monospacedDigit())
        .foregroundStyle(.secondary)
        .help("What the camera recorded when the picture was taken.")
    }
}

/// Has the scopes count again when the selection or the mask they are kept to changes. By itself, as it reads the layers.
private struct ScopeRegionFollower: View {
    let scopes: DocumentScopes
    var body: some View { Color.clear.onChange(of: scopes.keptTo) { _, _ in scopes.count() } }
}

/// The color under the pointer in one of the scopes, in its own body: moving the pointer redraws it alone.
private struct ScopePointer: View {
    let scopes: DocumentScopes
    let mode: CameraRawScopeMode
    var body: some View {
        if let mark = scopes.mark { ScopeMarks(mode: mode, mark: mark, zoom: scopes.zoom) }
    }
}

/// And in numbers, among the menus: a line of its own would move the scopes as the pointer comes and goes.
private struct ScopePointerReadout: View {
    let scopes: DocumentScopes
    var body: some View {
        if let mark = scopes.mark {
            Text(verbatim: "R \(mark.red)  G \(mark.green)  B \(mark.blue)").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                .lineLimit(1).minimumScaleFactor(0.7).help("Red, green, and blue under the pointer, evened over the pixels next to it in a large picture.")
        }
    }
}
