import AppKit
import SwiftUI

/// The non-destructive Liquify window: its own preview session, opened from the document, creating or updating a
/// Liquify adjustment layer on OK, and leaving the document untouched on Cancel.
@MainActor
enum LiquifyWorkspace {
    private static var active: LiquifyWorkspaceController?
    private static var isPreparing = false

    /// A new Liquify adjustment layer over the active layer.
    static func openNew(on source: EditorSession, startingWith kind: FilterKind? = nil) {
        prepare(source: source, editing: nil, startingWith: kind)
    }

    /// The Liquify window on `id`, an existing Liquify adjustment layer.
    static func open(editing id: UUID, on source: EditorSession, startingWith kind: FilterKind? = nil) {
        prepare(source: source, editing: id, startingWith: kind)
    }

    /// Liquify… on the active layer: edits it when it is already a Liquify layer, otherwise makes a new one.
    static func openForActive(on source: EditorSession, startingWith kind: FilterKind? = nil) {
        if source.activeLayer?.isLiquifyLayer == true, let id = source.activeLayerID {
            open(editing: id, on: source, startingWith: kind)
        } else {
            openNew(on: source, startingWith: kind)
        }
    }

    /// Face-Aware or Body Liquify from a menu or button: a Liquify layer opens the Liquify window on that panel,
    /// while a photo layer keeps the ordinary filter panel.
    static func openFilter(_ kind: FilterKind, on source: EditorSession) {
        guard kind == .faceLiquify || kind == .bodyLiquify else { source.beginFilter(kind); return }
        if source.activeLayer?.isLiquifyLayer == true, let id = source.activeLayerID {
            open(editing: id, on: source, startingWith: kind)
        } else {
            source.beginFilter(kind)
        }
    }

    fileprivate static func finished(_ controller: LiquifyWorkspaceController) {
        if active === controller { active = nil }
    }

    private static func prepare(source: EditorSession, editing id: UUID?, startingWith kind: FilterKind?) {
        guard !isPreparing, active == nil else { return }
        guard source.document != nil, source.canEditLayers else { NSSound.beep(); return }
        guard let document = source.document else { return }
        let existing: ImageLayer?
        if let id {
            guard let layer = document.layers.first(where: { $0.id == id && $0.isLiquifyLayer }) else { NSSound.beep(); return }
            existing = layer
        } else {
            existing = nil
        }
        var anchorID: UUID?
        var anchorParentID: UUID?
        if existing == nil {
            guard let anchor = source.activeLayer, !anchor.isGroup else {
                source.brushError = String(localized: "Select a layer to add a Liquify adjustment layer above.")
                return
            }
            anchorID = anchor.id
            anchorParentID = anchor.parentID
        }
        let under: ProjectSnapshot?
        if let existing {
            under = source.snapshot(under: existing.id)
        } else if let anchorID {
            under = source.snapshot(through: anchorID)
        } else {
            under = nil
        }
        guard let under else {
            source.brushError = String(localized: "Couldn’t build the picture for Liquify.")
            return
        }
        guard let parent = documentWindow(), parent.attachedSheet == nil else { NSSound.beep(); return }
        isPreparing = true
        Task { @MainActor in
            defer { isPreparing = false }
            do {
                let raster = try await ImageExporter.shared.render(under)
                guard let parent = documentWindow(), parent.attachedSheet == nil else { return }
                let temp = EditorSession()
                let thumbnail = try PixelAdjust.thumbnail(of: raster.image)
                let base = ImageLayer(asset: ImportedImage(image: raster.image, thumbnail: thumbnail, name: "Liquify Preview"), origin: .zero)
                var layer = ImageLayer(name: existing?.name ?? AdjustmentKind.liquify.title, blankSize: document.size)
                if let existing {
                    layer.transform = source.displayedTransform(for: existing)
                }
                var adjustment = existing?.adjustment ?? LayerAdjustment(kind: .liquify)
                if adjustment.liquifySettings == nil { adjustment.liquifySettings = LiquifyLayerSettings(canvas: document.size) }
                layer.adjustment = adjustment
                temp.document = CanvasDocument(width: document.width, height: document.height, layers: [base, layer], resolution: document.resolution)
                temp.activeLayerID = layer.id
                temp.brushSettings = source.brushSettings
                temp.selectTool(.blur)
                temp.blurMode = .liquify
                temp.brushSettings.liquify = source.brushSettings.liquify
                temp.showsLiquifyMesh = source.showsLiquifyMesh
                let controller = LiquifyWorkspaceController(source: source, temp: temp, targetID: existing?.id, anchorID: anchorID,
                                                            anchorParentID: anchorParentID, startingWith: kind, parent: parent)
                active = controller
                source.isLiquifyWorkspaceOpen = true
                controller.show()
            } catch {
                source.brushError = error.localizedDescription
            }
        }
    }

    private static func documentWindow() -> NSWindow? {
        if let window = NSApp.mainWindow, !(window is NSPanel), window.isVisible, window.sheetParent == nil { return window }
        if let window = NSApp.keyWindow, !(window is NSPanel), window.isVisible, window.sheetParent == nil { return window }
        return NSApp.windows.first { $0.isVisible && !($0 is NSPanel) && $0.sheetParent == nil }
    }
}

/// One open Liquify window: the document's session it commits to, and the temporary preview session it works in.
@MainActor
@Observable
final class LiquifyWorkspaceController {
    let source: EditorSession
    let temp: EditorSession
    let targetID: UUID?
    let anchorID: UUID?
    let anchorParentID: UUID?
    let startingWith: FilterKind?
    @ObservationIgnored private let parent: NSWindow
    @ObservationIgnored private let sheetWindow: NSWindow
    var isCommitting = false
    @ObservationIgnored private var didStartInitialFilter = false
    @ObservationIgnored private var isClosed = false
    @ObservationIgnored private var heldBeforeFrom: Bool?
    /// The sheet window, for key events held over it.
    var window: NSWindow { sheetWindow }
    var isHoldingBefore: Bool { heldBeforeFrom != nil }

    init(source: EditorSession, temp: EditorSession, targetID: UUID?, anchorID: UUID?, anchorParentID: UUID?,
         startingWith: FilterKind?, parent: NSWindow) {
        self.source = source
        self.temp = temp
        self.targetID = targetID
        self.anchorID = anchorID
        self.anchorParentID = anchorParentID
        self.startingWith = startingWith
        self.parent = parent
        let screen = parent.screen?.visibleFrame ?? NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1280, height: 800)
        let size = NSSize(width: min(1120, max(880, screen.width - 80)), height: min(720, max(580, screen.height - 120)))
        let sheet = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.titled, .resizable],
                             backing: .buffered, defer: false)
        sheet.title = String(localized: "Liquify")
        sheet.contentMinSize = NSSize(width: 980, height: 700)
        sheet.isReleasedWhenClosed = false
        sheetWindow = sheet
        sheet.contentViewController = NSHostingController(rootView: LiquifyWorkspaceView(controller: self, session: temp))
    }

    func show() {
        parent.beginSheet(sheetWindow)
    }

    /// Starts the Face-Aware or Body panel the window was opened for, once the window is on screen.
    func beginInitialFilterIfNeeded() async {
        guard !didStartInitialFilter, let startingWith else { return }
        didStartInitialFilter = true
        await openFilter(startingWith)
    }

    func openFilter(_ kind: FilterKind) async {
        guard !isCommitting, temp.filterEdit == nil, temp.adjustmentEditingID == nil else { return }
        guard kind == .faceLiquify || kind == .bodyLiquify else { return }
        // The face and body panels work on the Liquify layer, which the Before view hides.
        if temp.document?.compareHidden.isEmpty == false { showBefore(false) }
        temp.brushError = nil
        temp.beginFilter(kind)
        guard let id = temp.adjustmentEditingID, temp.filterEdit == nil else { return }
        await temp.beginAdjustmentEditing(id)
    }

    func cancel() {
        close()
    }

    /// Shows the picture as it was before this window's Liquify, or as it is with it.
    func showBefore(_ before: Bool) {
        guard let id = temp.activeLayerID ?? temp.document?.layers.first(where: { $0.isLiquifyLayer })?.id else { return }
        temp.document?.compareHidden = before ? [id] : []
        temp.brushRevision += 1
    }

    /// Held: shows the picture before Liquify while the button or backslash stays down, then puts it back as it was.
    func beginHoldingBefore() {
        guard heldBeforeFrom == nil else { return }
        let was = temp.document?.compareHidden.isEmpty == false
        heldBeforeFrom = was
        if !was { showBefore(true) }
    }

    func endHoldingBefore() {
        guard let was = heldBeforeFrom else { return }
        heldBeforeFrom = nil
        showBefore(was)
    }

    /// Puts the window's Liquify layer, and any face or body panel still open, into the document as one undo step.
    func commit() async {
        guard !isCommitting, !isClosed else { return }
        isCommitting = true
        defer { if !isClosed { isCommitting = false } }
        guard temp.adjustmentEditingID == nil || temp.filterEdit != nil else { return }
        if temp.filterEdit != nil {
            await temp.commitFilter()
            guard temp.filterEdit == nil, temp.adjustmentEditingID == nil else { return }
        }
        guard let layer = temp.document?.layers.first(where: { $0.id == temp.activeLayerID && $0.isLiquifyLayer })
                ?? temp.document?.layers.first(where: { $0.isLiquifyLayer }),
              var adjustment = layer.adjustment, adjustment.kind == .liquify,
              adjustment.liquifySettings != nil else {
            temp.brushError = String(localized: "Liquify couldn’t be applied to the layer.")
            return
        }
        adjustment.liquifySettings?.placement = nil
        guard adjustment.isValid else {
            temp.brushError = String(localized: "Liquify couldn’t be applied to the layer.")
            return
        }
        if let targetID {
            guard source.document?.layers.contains(where: { $0.id == targetID }) == true else {
                temp.brushError = String(localized: "The Liquify layer is no longer in the document.")
                return
            }
            source.beginEdit("Liquify")
            source.activeLayerID = targetID
            source.updateAdjustment(targetID, value: adjustment)
            source.endEdit()
        } else if let anchorID, let document = source.document,
                  let index = document.layers.firstIndex(where: { $0.id == anchorID }) {
            source.beginEdit("Liquify")
            var newLayer = ImageLayer(name: layer.name, blankSize: document.size)
            newLayer.adjustment = adjustment
            newLayer.parentID = anchorParentID ?? document.layers[index].parentID
            source.document?.layers.insert(newLayer, at: index + 1)
            if let parent = newLayer.parentID { source.collapsedGroupIDs.remove(parent) }
            source.activeLayerID = newLayer.id
            source.endEdit()
        } else {
            temp.brushError = String(localized: "The layer to put Liquify over is no longer in the document.")
            return
        }
        close()
    }

    private func close() {
        guard !isClosed else { return }
        isClosed = true
        parent.endSheet(sheetWindow)
        sheetWindow.orderOut(nil)
        sheetWindow.contentViewController = nil
        if temp.filterEdit != nil { temp.cancelFilter() }
        source.isLiquifyWorkspaceOpen = false
        source.brushRevision += 1
        temp.selectTool(.move)
        temp.clearProject()
        LiquifyWorkspace.finished(self)
    }
}

/// The Liquify window's contents: its own preview canvas and the tools beside it.
struct LiquifyWorkspaceView: View {
    let controller: LiquifyWorkspaceController
    @Bindable var session: EditorSession
    @State private var errorDismissTask: Task<Void, Never>?
    @State private var keyMonitor: Any?
    @State private var eyePressed = false
    @State private var eyeHolding = false
    @State private var eyeHoldTask: Task<Void, Never>?

    /// True while the eye is crossed out: the picture is shown as it was before Liquify.
    private var showsBefore: Bool { session.document?.compareHidden.isEmpty == false }

    private var eyeButton: some View {
        Image(systemName: showsBefore ? "eye.slash" : "eye")
            .font(.system(size: 13, weight: .medium))
            .frame(width: 26, height: 22)
            .background(showsBefore ? Color.accentColor.opacity(0.22) : Color.primary.opacity(0.06),
                        in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .strokeBorder(showsBefore ? Color.accentColor.opacity(0.5) : Color.primary.opacity(0.12))
            }
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { _ in
                    guard !eyePressed else { return }
                    eyePressed = true
                    eyeHolding = false
                    eyeHoldTask?.cancel()
                    eyeHoldTask = Task { @MainActor in
                        try? await Task.sleep(for: .milliseconds(250))
                        guard !Task.isCancelled else { return }
                        eyeHolding = true
                        controller.beginHoldingBefore()
                    }
                }
                .onEnded { _ in
                    eyePressed = false
                    eyeHoldTask?.cancel()
                    eyeHoldTask = nil
                    if eyeHolding {
                        eyeHolding = false
                        controller.endHoldingBefore()
                    } else {
                        controller.showBefore(!showsBefore)
                    }
                })
            .help("Show the picture before or after Liquify · hold to compare, or hold the backslash key")
            .accessibilityElement()
            .accessibilityAddTraits(.isButton)
            .accessibilityLabel(Text("Before and After"))
            .accessibilityValue(Text(showsBefore ? "Before Liquify" : "After Liquify"))
            .accessibilityAction { controller.showBefore(!showsBefore) }
    }

    private var readyToCommit: Bool {
        guard !controller.isCommitting else { return false }
        if session.adjustmentEditingID != nil && session.filterEdit == nil { return false }
        if session.filterEdit?.committing == true { return false }
        return session.warpStroke == nil && session.brushStroke == nil
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            HStack(spacing: 0) {
                canvasArea
                Divider()
                sidebar
            }
        }
        .background(CompositorAppearance.editorBackground)
        .frame(minWidth: 980, minHeight: 700)
        .task {
            await controller.beginInitialFilterIfNeeded()
            session.canvasFocusRequest += 1
        }
        .onAppear { installKeyMonitor() }
        .onDisappear {
            removeKeyMonitor()
            eyeHoldTask?.cancel()
            controller.endHoldingBefore()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification)) { _ in
            controller.endHoldingBefore()
        }
        .onChange(of: session.brushError) { _, message in
            errorDismissTask?.cancel()
            guard let message else { return }
            errorDismissTask = Task { @MainActor in
                try? await Task.sleep(for: .seconds(7))
                guard !Task.isCancelled, session.brushError == message else { return }
                session.brushError = nil
            }
        }
    }

    private var header: some View {
        HStack(spacing: 10) {
            Text("Liquify").font(.system(size: 15, weight: .semibold))
            Label("Non-destructive", systemImage: "square.stack.3d.up")
                .font(.caption.weight(.medium))
                .padding(.horizontal, 8).padding(.vertical, 3)
                .background(Color.accentColor.opacity(0.16), in: Capsule())
                .foregroundStyle(Color.accentColor)
            Text("Saved as a Liquify adjustment layer")
                .font(.caption).foregroundStyle(.secondary)
            eyeButton
                .disabled(controller.isCommitting)
            Spacer()
            if controller.isCommitting { ProgressView().controlSize(.small) }
            // The face or body panel has its own Cancel and OK: only those show while it is open, so there is never
            // two pairs with different meanings (the window's own pair would close the whole window).
            if session.filterEdit == nil {
                Button("Cancel") { controller.cancel() }
                    .configuredNativeShortcut(.escape)
                    .disabled(controller.isCommitting)
                Button("OK") { Task { await controller.commit() } }
                    .configuredNativeShortcut(.return)
                    .buttonStyle(.borderedProminent)
                    .disabled(!readyToCommit)
            }
        }
        .padding(.horizontal, 16)
        .frame(height: 48)
        .background(CompositorAppearance.editorBackground)
    }

    private var canvasArea: some View {
        ZStack(alignment: .bottom) {
            EditorCanvas(session: session, allowsLiquifyLayerBrush: true)
            if let message = session.brushError {
                BrushErrorBanner(message: message) { session.brushError = nil }
                    .padding(.horizontal, 20)
                    .padding(.bottom, 18)
                    .transition(.opacity.combined(with: .move(edge: .bottom)))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .overlay(alignment: .topTrailing) {
            HStack(spacing: 6) {
                Button("Fit") { session.fit() }
                Button("100%") { session.zoom(to: 1) }
            }
            .buttonStyle(.bordered).controlSize(.small)
            .padding(12)
        }
        .overlay(alignment: .topLeading) {
            if session.document?.compareHidden.isEmpty == false {
                Text("Before Liquify")
                    .font(.caption.weight(.semibold))
                    .padding(.horizontal, 10).padding(.vertical, 5)
                    .background(Color.black.opacity(0.55), in: Capsule())
                    .foregroundStyle(.white)
                    .padding(12)
                    .allowsHitTesting(false)
            }
        }
        .overlay(alignment: .bottomLeading) {
            Text(hint)
                .font(.caption)
                .foregroundStyle(.white.opacity(0.85))
                .padding(.horizontal, 10).padding(.vertical, 6)
                .background(Color.black.opacity(0.35), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .padding(12)
                .allowsHitTesting(false)
        }
        .animation(.easeOut(duration: 0.18), value: session.brushError)
    }

    private var hint: String {
        if showsBefore {
            return String(localized: "Viewing before Liquify · click the eye to return to after · drawing switches back to after")
        }
        var parts: [String] = []
        if session.selection != nil { parts.append(String(localized: "Outside the selection is frozen")) }
        parts.append(String(localized: "Drag on the picture to liquify · [ ] or ⌃⌥-drag size · Shift-[ ] hardness · 1–0 strength · Space to pan"))
        return parts.joined(separator: " · ")
    }

    private var sidebar: some View {
        Group {
            if session.filterEdit != nil {
                ScrollView { FilterSheet(session: session) }
            } else if session.adjustmentEditingID != nil {
                VStack(spacing: 12) {
                    ProgressView().controlSize(.small)
                    Text("Preparing preview…").font(.callout).foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                manualSidebar
            }
        }
        .frame(width: 380)
        .background(Color(nsColor: .controlBackgroundColor))
    }

    private var manualSidebar: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 11) {
                sectionTitle("Liquify Tools")
                VStack(spacing: 2) {
                    ForEach(LiquifyMode.allCases, id: \.self) { mode in
                        modeButton(mode)
                    }
                }
                Divider()
                sectionTitle("Brush")
                VStack(spacing: 10) {
                    brushRow("Size", value: $session.brushSettings.diameter, in: 1...2000, step: 1, reset: 40)
                    brushRow("Hardness", value: $session.brushSettings.hardness, in: 0...1, step: 0.01, reset: 1, percent: true)
                    brushRow("Strength", value: $session.brushSettings.opacity, in: 0.01...1, step: 0.01, reset: 1, percent: true)
                }
                Divider()
                VStack(alignment: .leading, spacing: 10) {
                    Toggle(isOn: Binding(get: { session.showsLiquifyMesh }, set: { session.setLiquifyMesh($0) })) {
                        Label("Show Mesh", systemImage: "squareshape.split.3x3")
                    }
                    HStack(spacing: 10) {
                        Button { session.restoreLiquify() } label: {
                            Label("Restore All", systemImage: "arrow.uturn.backward.circle")
                        }
                        .disabled(!session.canRestoreLiquify)
                        Spacer()
                        Button { session.thawLiquify() } label: {
                            Label("Thaw All", systemImage: "sun.max.circle")
                        }
                        .disabled(!session.canThawLiquify)
                    }
                }
                Divider()
                sectionTitle("Face & Body")
                VStack(spacing: 8) {
                    Button { Task { await controller.openFilter(.faceLiquify) } } label: {
                        Label("Face-Aware Liquify…", systemImage: "face.smiling").frame(maxWidth: .infinity)
                    }
                    .disabled(session.filterEdit != nil || controller.isCommitting)
                    Button { Task { await controller.openFilter(.bodyLiquify) } } label: {
                        Label("Body Liquify…", systemImage: "figure.stand").frame(maxWidth: .infinity)
                    }
                    .disabled(session.filterEdit != nil || controller.isCommitting)
                }
                .controlSize(.large)
            }
            .padding(18)
        }
    }

    /// The backslash held over the Liquify window shows the picture before Liquify, and let go, as it is; the same key
    /// Camera Raw's panel uses. Ignored while typing in a field or with a modifier key.
    private func installKeyMonitor() {
        removeKeyMonitor()
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .keyUp]) { event in
            guard let window = event.window, window === controller.window else { return event }
            guard event.keyCode == CameraRawCompare.keyCode else { return event }
            if event.type == .keyUp {
                guard controller.isHoldingBefore else { return event }
                controller.endHoldingBefore()
                return nil
            }
            guard event.type == .keyDown, !(event.window?.firstResponder is NSText),
                  event.modifierFlags.intersection([.command, .control, .option, .shift]).isEmpty else { return event }
            if !event.isARepeat { controller.beginHoldingBefore() }
            return nil
        }
    }

    private func removeKeyMonitor() {
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        keyMonitor = nil
    }

    private func sectionTitle(_ title: LocalizedStringKey) -> some View {
        Text(title).font(.system(size: 13, weight: .semibold))
    }

    private func modeButton(_ mode: LiquifyMode) -> some View {
        let on = session.brushSettings.liquify == mode
        return Button { session.brushSettings.liquify = mode } label: {
            HStack(spacing: 10) {
                Image(systemName: mode.symbol).font(.system(size: 12, weight: .medium)).frame(width: 20)
                Text(mode.title)
                Spacer()
            }
            .padding(.horizontal, 8).padding(.vertical, 4)
            .foregroundStyle(on ? Color.accentColor : .primary)
            .background(on ? Color.accentColor.opacity(0.16) : .clear, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(mode.title).accessibilityLabel(mode.title)
        .accessibilityAddTraits(on ? .isSelected : [])
    }

    /// A brush slider with its number field. `percent` shows a 0–1 value as 0–100 beside it.
    private func brushRow(_ title: LocalizedStringKey, value: Binding<CGFloat>, in range: ClosedRange<CGFloat>, step: CGFloat,
                          reset: CGFloat, percent: Bool = false) -> some View {
        let factor: CGFloat = percent ? 100 : 1
        return HStack(spacing: 8) {
            Text(title).frame(width: 62, alignment: .leading)
            AppSlider(value: value, in: range, step: step, reset: reset)
                .frame(width: 140)
                .accessibilityLabel(title)
            TextField(title, value: Binding<Double>(
                get: { Double(value.wrappedValue * factor) },
                set: { typed in
                    let number = typed.isFinite ? typed : Double(reset * factor)
                    value.wrappedValue = min(range.upperBound, max(range.lowerBound, CGFloat(number) / factor))
                }), format: .number.precision(.fractionLength(0)))
                .frame(width: 50).textFieldStyle(.roundedBorder)
                .multilineTextAlignment(.trailing)
            if percent { Text("%").font(.caption).foregroundStyle(.secondary) }
        }
    }
}
