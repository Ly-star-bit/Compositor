import SwiftUI
import UniformTypeIdentifiers

struct ContentView: View {
    /// The Layers panel's width, remembered across launches.
    @AppStorage("layersPanelWidth") private var layersPanelWidth = 261.0
    @AppStorage("navigator.visible") private var showsNavigator = false
    @Bindable var session: EditorSession
    var applicationDelegate: CompositorApplicationDelegate? = nil
    @Environment(\.openWindow) private var openWindow
    @State private var canvasFrame: CGRect = .zero
    @State private var levelsPanel = FloatingPanelController(name: "levelsPanel", sharing: "editPanel")
    @State private var adjustmentPanel = FloatingPanelController(name: "adjustmentPanel", sharing: "editPanel")
    @State private var selectionAmountPanel = FloatingPanelController(name: "selectionAmountPanel", sharing: "editPanel")
    @State private var colorRangePanel = FloatingPanelController(name: "colorRangePanel", sharing: "editPanel")
    @State private var filterPanel = FloatingPanelController(name: "filterPanel", sharing: "editPanel")
    @State private var effectsPanel = FloatingPanelController(name: "effectsPanel", sharing: "editPanel")
    @State private var isDropTargeted = false
    /// Clears the error banner after a few seconds.
    @State private var errorDismissTask: Task<Void, Never>?
    /// The window's width, so the tab strip can use the toolbar's free space.
    @State private var windowWidth: CGFloat = 1180
    /// A layer dragged from this canvas's own tab has nowhere to go, so the canvas doesn't light up for it.
    private var acceptsDrop: Bool {
        guard let workspace = applicationDelegate?.workspace else { return true }
        return workspace.canReceiveDrag(into: workspace.current.id)
    }

    /// The window's title: the active tab's name, including an imported photo's or an artboard's, not only a saved
    /// project's file name.
    private var documentTitle: String {
        if let workspace = applicationDelegate?.workspace,
           let tab = workspace.tabs.first(where: { $0.session === session }) { return tab.title }
        return session.projectURL?.deletingPathExtension().lastPathComponent ?? DefaultName.untitled
    }
    // Extracted from `body`: as one expression the type checker times out (Xcode 26.1).
    @ViewBuilder private var toolHeaders: some View {
        Group {
            if session.tool == .move {
                TransformInspector(session: session)
                Divider()
            }
            if session.tool.isBrushTool {
                BrushControls(session: session)
                Divider()
            }
            if session.tool.isSelectionTool {
                LassoControls(session: session)
                Divider()
            }
            if session.tool == .gradient {
                GradientControls(session: session)
                Divider()
            }
            if session.tool == .type {
                TypeControls(session: session)
                Divider()
            }
            if session.tool == .shape {
                ShapeControls(session: session)
                Divider()
            }
            if session.tool == .eyedropper {
                HStack(spacing: 16) {
                    Text("Eyedropper").font(ToolHeaderStyle.titleFont)
                    Toggle("Sample Ring", isOn: $session.showsSampleRing).toggleStyle(.checkbox)
                    Spacer()
                }.padding(.horizontal, 18).toolHeaderBar()
                Divider()
            }
            if session.tool == .hand || session.tool == .zoom {
                NavigationToolHeader(session: session)
                Divider()
            }
            if session.tool == .crop {
                CropControls(session: session)
                Divider()
            }
            // No tool (A) keeps the header, so the canvas doesn't jump.
            if session.tool == .idle {
                HStack(spacing: 16) {
                    Text("Select a tool").font(ToolHeaderStyle.titleFont)
                    Spacer()
                }.padding(.horizontal, 18).toolHeaderBar()
                Divider()
            }
        }
    }

    @ViewBuilder private var editorStack: some View {
        VStack(spacing: 0) {
            if !session.canvasOnly, session.hasDocument { toolHeaders }
            HStack(spacing: 0) {
                if !session.canvasOnly {
                    ToolRail(session: session)
                    Divider()
                }
                VStack(spacing: 0) {
                    if session.showsRulers, session.hasDocument, !session.canvasOnly {
                        HStack(spacing: 0) {
                            CanvasRulerCorner()
                            CanvasRulerView(session: session, axis: .horizontal)
                                .frame(height: CanvasRuler.thickness)
                        }
                    }
                    HStack(spacing: 0) {
                        if session.showsRulers, session.hasDocument, !session.canvasOnly {
                            CanvasRulerView(session: session, axis: .vertical)
                                .frame(width: CanvasRuler.thickness)
                        }
                        ZStack {
                            EditorCanvas(session: session)
                            if !session.hasDocument { welcome }
                            if session.maskAloneLayer != nil || ((session.proofsColors || session.showsGamutWarning) && session.hasDocument) {
                                // At the foot of the canvas, clear of the transform box's rotation handle.
                                VStack(spacing: 8) {
                                    if session.proofsColors { ProofBadge(session: session).fixedSize() }
                                    if session.showsGamutWarning { ProofBadge(session: session, gamut: true).fixedSize() }
                                    if let layer = session.maskAloneLayer { MaskAloneBadge(session: session, layer: layer).fixedSize() }
                                }
                                .padding(.bottom, 14)
                                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                            }
                            if showsNavigator, !session.canvasOnly { NavigatorCorner(session: session) }
                        }
                        .onGeometryChange(for: CGRect.self) { $0.frame(in: .named("editor")) } action: { canvasFrame = $0 }
                    }
                    if !session.canvasOnly { EditorTimelines(session: session) }
                }
                if !session.canvasOnly {
                    PanelResizeEdge(width: $layersPanelWidth, range: LayersPanel.widths)
                    // Clamped: a width saved when the panel could go narrower is brought into range.
                    LayersPanel(session: session, width: min(LayersPanel.widths.upperBound, max(LayersPanel.widths.lowerBound, layersPanelWidth)))
                        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { session.layersPanelFrame = $0 }
                }
            }
            if !session.canvasOnly {
                Divider()
                // Keeps its own height however short the window gets; the tools scroll instead.
                EditorStatusBar(session: session).fixedSize(horizontal: false, vertical: true)
                    .modifier(WidthReader(width: $windowWidth))
            }
        }
    }

    // Split again for 1.1: the chain outgrew the type checker once more.
    @ViewBuilder private var editorChrome: some View {
        editorStack
        .background(CompositorAppearance.editorBackground)
        .background {
            if let applicationDelegate, applicationDelegate.projects.workspace == nil {
                ProjectWindowBridge(controller: applicationDelegate.projects).frame(width: 0, height: 0)
            }
        }
        .frame(minWidth: 800, minHeight: 520)
        .coordinateSpace(name: "editor")
        .onDrop(of: [UTType.fileURL.identifier, UTType.image.identifier, ProjectWorkspace.layerType],
                delegate: EditorDropDelegate(session: session, targeted: $isDropTargeted) { providers, location in
            guard session.levels == nil, !session.isProjectBusy, !session.showsNewDocument, !session.showsImporter, session.renamingLayerID == nil else { return false }
            if let workspace = applicationDelegate?.workspace {
                let destination = workspace.current.id
                guard workspace.canSwitch, workspace.canReceiveDrag(into: destination) else { return false }
                Task { await workspace.receiveProviders(providers, into: destination) }
            } else {
                Task { await ImageFileDrop.importProviders(providers, into: session, at: nil) }
            }
            return true
        })
        .overlay {
            if isDropTargeted, acceptsDrop {
                RoundedRectangle(cornerRadius: 8).strokeBorder(Color.accentColor, lineWidth: 3)
                    .frame(width: max(0, canvasFrame.width - 6), height: max(0, canvasFrame.height - 6))
                    .position(x: canvasFrame.midX, y: canvasFrame.midY)
                    .allowsHitTesting(false)
            }
        }
        .onAppear { applicationDelegate?.showEditor = { openWindow(id: "editor") } }
        // Canvas Only (F): the canvas runs up under where the title bar was, so no gray strip is left across the top.
        // The toolbar itself is hidden and shown by the window (see `toggleCanvasOnly`), which lays its buttons out
        // again properly; hidden here instead, it came back with the tabs over the window buttons.
        .ignoresSafeArea(.container, edges: session.canvasOnly ? .top : [])
        .navigationTitle(documentTitle)
        .toolbar {
            ToolbarItem(placement: .navigation) {
                Button { requestNewCanvas() } label: {
                    Image(systemName: "plus")
                }
                    .buttonStyle(EditorToolbarPillStyle(circular: true))
                    .accessibilityLabel("New canvas")
                    .help("New canvas (⌘N)").accessibilityIdentifier("newCanvasToolbar")
                    .disabled(session.isImporting || session.showsBusy || session.levels != nil)
                    .modifier(NewProjectDropTarget(workspace: applicationDelegate?.workspace))
            }
            .sharedBackgroundVisibility(.hidden)
            ToolbarSpacer(.fixed, placement: .navigation)
            if let workspace = applicationDelegate?.workspace {
                ToolbarItem(placement: .navigation) {
                    ProjectTabStrip(workspace: workspace)
                        // As wide as the toolbar allows: the window less the traffic lights and New button before it
                        // and the zoom controls after it. Bounded, so adding tabs never pushes those aside; the
                        // strip scrolls instead.
                        .frame(width: max(200, windowWidth - 352), height: 34, alignment: .center)
                }
                .sharedBackgroundVisibility(.hidden)
            }
            // Absorb all remaining navigation-toolbar width before the zoom controls.
            // Without this spacer, the growing tab strip pushes the primary actions left.
            ToolbarSpacer(.flexible, placement: .navigation)
            ToolbarItem(placement: .primaryAction) {
                HStack(spacing: 6) {
                    Button("Fit") { session.fit() }
                        .help("Fit canvas in window (⌘0)").accessibilityIdentifier("fitCanvas")
                    Button { session.zoom(to: 1) } label: {
                        Text("100%").padding(.horizontal, 8)
                    }
                        .help("Actual pixels (⌘1)").accessibilityIdentifier("actualPixels")
                    Button { session.zoomKeyboard(by: 1) } label: {
                        Image(systemName: "plus.magnifyingglass")
                    }
                    .help("Zoom in (⌘+)").accessibilityLabel("Zoom in")
                    Button { session.zoomKeyboard(by: -1) } label: {
                        Image(systemName: "minus.magnifyingglass")
                    }
                    .help("Zoom out (⌘−)").accessibilityLabel("Zoom out")
                }
                .buttonStyle(EditorToolbarPillStyle())
                .disabled(!session.hasDocument)
            }
            .sharedBackgroundVisibility(.hidden)
        }
    }

    var body: some View {
        editorChrome
        .onChange(of: session.levels == nil) { _, closed in
            if closed { levelsPanel.close() }
            else {
                levelsPanel.onClose = { session.cancelLevels() }
                levelsPanel.show(title: String(localized: "Levels"), content: LevelsSheet(session: session))
            }
        }
        .onChange(of: session.colorRange == nil) { _, closed in
            if closed { colorRangePanel.close() }
            else {
                colorRangePanel.onClose = { session.cancelColorRange() }
                colorRangePanel.show(title: String(localized: "Color Range"), content: ColorRangeSheet(session: session))
            }
        }
        .onChange(of: session.hueSaturation == nil) { _, closed in
            if closed { adjustmentPanel.close() }
            else {
                adjustmentPanel.onClose = { session.cancelHueSaturation() }
                adjustmentPanel.show(title: String(localized: "Hue/Saturation"), content: HueSaturationSheet(session: session))
            }
        }
        .onChange(of: session.effectsEditing) { _, selection in
            if let selection {
                effectsPanel.onClose = { session.finishEffectsEditing(commit: false) }
                effectsPanel.show(title: selection.kind.rawValue.localized, content: EffectsSheet(session: session, kind: selection.kind))
            } else { effectsPanel.close() }
        }
        .background { EffectsEditingWatcher(session: session); AdjustmentOpener(session: session) }
        .modifier(PanelEditPanels(session: session))
        .onChange(of: session.selectionAmountOperation) { _, operation in
            if let operation {
                selectionAmountPanel.onClose = { session.selectionAmountOperation = nil }
                selectionAmountPanel.show(title: (operation.rawValue + " Selection").localized,
                    content: SelectionAmountSheet(session: session, operation: operation))
            } else { selectionAmountPanel.close() }
        }
        // Last Filter applies without the panel.
        .onChange(of: session.filterEdit == nil || session.filterEdit?.repeating == true) { _, closed in
            if closed { filterPanel.close() }
            else {
                filterPanel.onClose = { session.cancelFilter() }
                let placement: FloatingPanelPlacement = session.filterEdit?.kind == .cameraRaw ? .dockedToMainWindowRight : .automatic
                filterPanel.show(title: session.filterEdit?.kind.rawValue.localized ?? String(localized: "Filter"), content: FilterSheet(session: session),
                                 placement: placement)
            }
        }
        .onChange(of: session.hasDocument) { _, open in
            if open { session.canvasFocusRequest += 1 }
        }
        // The Histogram and History panels are views to leave on, so they come back with the editor when they were left open.
        .onAppear {
            guard let workspace = applicationDelegate?.workspace else { return }
            HistogramPanels.restore(workspace)
            HistoryPanels.restore(workspace)
        }
        // A folder brings in the images directly inside it.
        .fileImporter(isPresented: $session.showsImporter,
                      allowedContentTypes: UTType.importableImages + [.quickTimeMovie, .mpeg4Movie, .folder], allowsMultipleSelection: true) { result in
            switch result {
            case .success(let urls): Task { await session.importImages(urls) }
            case .failure(let error):
                if (error as NSError).code != NSUserCancelledError { session.importError = error.localizedDescription }
            }
        }
        .alert("Import couldn’t finish", isPresented: Binding(
            get: { session.importError != nil }, set: { if !$0 { session.importError = nil } })) {
                // No buttons: SwiftUI's own single OK, which clears the error through the binding. A button of ours got a
                // second OK beside it.
            } message: { Text(session.importError ?? "") }
        .overlay(alignment: .bottom) {
            if let message = session.brushError {
                BrushErrorBanner(message: message) { session.brushError = nil }
                    .padding(.horizontal, 24)
                    .padding(.bottom, 34)
                    .transition(.opacity.combined(with: .move(edge: .bottom)))
            }
        }
        .animation(.easeOut(duration: 0.18), value: session.brushError)
        .onChange(of: session.brushError) { _, message in
            errorDismissTask?.cancel()
            guard let message else { return }
            errorDismissTask = Task { @MainActor in
                try? await Task.sleep(for: .seconds(7))
                guard !Task.isCancelled else { return }
                if session.brushError == message { session.brushError = nil }
            }
        }
        .alert("This project is over the size limit", isPresented: Binding(get: { session.sizeWarning != nil },
            set: { if !$0 { session.sizeWarning = nil } })) {
            } message: { Text(session.sizeWarning ?? "") }
        .alert("Couldn’t crop", isPresented: Binding(get: { session.cropError != nil },
            set: { if !$0 { session.cropError = nil } })) {
            } message: { Text(session.cropError ?? "") }
    }
    private func requestNewCanvas() {
        if let applicationDelegate { Task { await applicationDelegate.projects.newCanvas() } }
        else { session.clearProject() }
    }
    private var welcome: some View {
        NewCanvasSheet(session: session,
            onOpen: { Task { await applicationDelegate?.projects.open() } })
    }
}

/// A non-blocking banner over the bottom of the editor for what went wrong: a brush that couldn't paint, a selection
/// that couldn't be made, a text box over the limit. It goes when dismissed or after a few seconds.
struct BrushErrorBanner: View {
    let message: String
    let dismiss: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.yellow)
                .padding(.top, 1)
            Text(message).font(.callout).multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
            Button(action: dismiss) { Image(systemName: "xmark") }
                .buttonStyle(.borderless)
                .accessibilityLabel("Dismiss")
                .help("Dismiss")
        }
        .padding(.horizontal, 14).padding(.vertical, 10)
        .frame(maxWidth: 560)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Color.primary.opacity(0.12)))
        .shadow(color: .black.opacity(0.2), radius: 10, y: 4)
    }
}

/// Closes the effects panel once the layer or effect it edits is gone. Only looks at the layers while one is being edited.
private struct EffectsEditingWatcher: View {
    let session: EditorSession
    var body: some View {
        if session.effectsEditing != nil {
            Color.clear
                .onChange(of: session.document?.layers) { _, layers in
                    if let editing = session.effectsEditing,
                       layers?.first(where: { $0.id == editing.layerID })?.effects?.contains(editing.kind) != true {
                        session.closeEffectsPanel()
                    }
                }
        }
    }
}

/// Opens the panel of the adjustment layer that is to be edited. Not in the Layers panel, which Canvas Only takes away: a layer
/// made there would wait for its panel, and everything else for the layer.
private struct AdjustmentOpener: View {
    let session: EditorSession
    var body: some View {
        Color.clear.task(id: session.adjustmentEditingID) {
            if let id = session.adjustmentEditingID {
                await session.beginAdjustmentEditing(id)
                await session.startSkinTone()
            }
        }
    }
}

/// The movie or GIF timeline of the layer selected. Apart, so an edit to a layer updates only this and not the window.
private struct EditorTimelines: View {
    let session: EditorSession
    var body: some View {
        if let layer = session.activeLayer, let movie = layer.movie {
            Divider()
            MovieTimeline(session: session, layer: layer, link: movie).id(layer.id)
        }
        if let gifLayerID = session.gifTimelineLayerID,
           session.activeLayerID == gifLayerID,
           session.document?.layers.contains(where: { $0.id == gifLayerID }) == true,
           !session.gifTimelineFrames.isEmpty {
            Divider()
            GIFTimeline(frames: session.gifTimelineFrames,
                        selectedFrameIndex: session.gifTimelineSelectedFrameIndex,
                        isPlaying: session.gifTimelineIsPlaying,
                        canPlay: session.gifTimelineCanPlay,
                        timing: session.gifTimelineTiming,
                        canEditFrames: session.gifTimelineCanEditFrames,
                        canEditTiming: session.gifTimelineCanEditTiming,
                        onSelectFrame: { index in
                            guard session.activeLayerID == gifLayerID else { return }
                            await session.selectGIFTimelineFrame(index)
                        },
                        onTogglePlayback: { session.toggleGIFPlayback(for: gifLayerID) },
                        onStopPlayback: { session.stopGIFPlayback(for: gifLayerID) },
                        onChangeTiming: { session.setGIFFrameTiming($0, for: gifLayerID) },
                        onDuplicateFrame: { await session.duplicateGIFFrame(at: $0, for: gifLayerID) },
                        onDeleteFrame: { await session.deleteGIFFrames(at: [$0], for: gifLayerID) })
                .id(gifLayerID)
                .releasesFocusOnCommit(session)
        }
    }
}

/// The navigator, once the canvas is zoomed in far enough: apart, as the status bar is, so only it follows the zoom.
private struct NavigatorCorner: View {
    let session: EditorSession
    var body: some View {
        if session.viewport.zoom >= NavigatorMinimap.zoomShown {
            NavigatorMinimap(session: session)
                .padding(12)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
        }
    }
}

/// The bar under the canvas. A view of its own: the zoom and the sizes it shows change with every step of a gesture, and
/// only it should be updated for them, not the whole window.
private struct EditorStatusBar: View {
    let session: EditorSession
    /// The note that the history dropped steps for memory, shown for a few seconds after it happened.
    @State private var showingHistoryNotice = false

    var body: some View {
        HStack(spacing: 16) {
            if let document = session.document {
                Text(session.viewport.zoom, format: .percent.precision(.fractionLength(0...1)))
                    .frame(width: 62, alignment: .leading).accessibilityIdentifier("zoomStatus")
                Text("\(document.width) × \(document.height) px").accessibilityIdentifier("canvasDimensions")
                if let draft = session.shapeDraft, let size = session.dragOutSize {
                    Text(draft.kind == .line ? String(localized: "Line \(size.text)") : String(localized: "Shape \(size.text)"))
                        .accessibilityIdentifier("shapeDimensions")
                } else if let size = session.selectionSize {
                    Text(session.selectionFeather.map { String(localized: "Selection \(String(size.width)) × \(String(size.height)) px · Feather \(String($0)) px") }
                         ?? String(localized: "Selection \(String(size.width)) × \(String(size.height)) px"))
                        .accessibilityIdentifier("selectionDimensions")
                }
                Text(session.colorSpaceSummary)
                if showingHistoryNotice {
                    Text("Older undo steps were dropped to stay within memory.")
                        .accessibilityIdentifier("historyTrimmed")
                }
                if let notice = session.notice {
                    Text(notice.text).lineLimit(1).truncationMode(.tail).help(notice.text)
                        .accessibilityIdentifier("editorNotice")
                }
            } else { Text("Ready when you are") }
            Spacer()
            if session.showsBusy {
                ProgressView().controlSize(.mini)
                Text("Working…")
            } else if session.isImporting {
                ProgressView().controlSize(.mini)
                Text("Importing images…")
            } else {
                // One line, cut off at the end when the window is narrow; the whole of it is in the tooltip.
                Text(toolHint)
                    .lineLimit(1).truncationMode(.tail)
                    .help(toolHint)
            }
        }
        .font(.system(size: 11).monospacedDigit()).foregroundStyle(.secondary)
        .padding(.horizontal, 18).frame(height: 30)
        .accessibilityElement(children: .contain)
        .task(id: session.notice?.id) {
            guard session.notice != nil else { return }
            try? await Task.sleep(for: .seconds(10))
            if !Task.isCancelled { session.notice = nil }
        }
        // Steps the history dropped for memory: said here for a few seconds, rather than not at all.
        .task(id: session.history.trimmedForMemory) {
            guard session.history.trimmedForMemory > 0 else { showingHistoryNotice = false; return }
            showingHistoryNotice = true
            try? await Task.sleep(for: .seconds(8))
            guard !Task.isCancelled else { return }
            showingHistoryNotice = false
        }
    }
    /// The status bar's keys and gestures for the tool in use.
    private var toolHint: String {
        switch session.tool {
        case .marquee:
            session.marqueeKind == .ellipse
                ? String(localized: "Drag an ellipse · Shift add · Option subtract · Shift again mid-drag circle · Drag inside to move · Delete clears · ⌘D deselect")
                : String(localized: "Drag a rectangle · Shift add · Option subtract · Shift again mid-drag square · Drag inside to move · ⌘-drag moves pixels · Delete clears · ⌘D deselect")
        case .wand:
            session.wandMode == .object
                ? String(localized: "Click an object to select its outline · Tab for Wand · Shift add · Option subtract · Drag inside to move · ⌘-drag moves pixels · Delete clears · ⌘D deselect")
                : String(localized: "Click to select similar colors · Tab for Object · Shift add · Option subtract · Drag inside to move · ⌘-drag moves pixels · Delete clears · ⌘D deselect")
        case .lasso:
            session.lassoKind == .freehand
                ? String(localized: "Drag to select · Drag inside to move · Shift add · Option subtract · Delete clears · ⌥⌫/⌘⌫ fill · ⌘D deselect")
                : String(localized: "Click corners · Click start, double-click or Enter to close · Delete removes corner · Escape cancel")
        case .brush:
            session.brushMode == .erase
                ? String(localized: "Drag to erase · [ ] or ⌃⌥-drag size · Shift-[ ] hardness · 1–0 opacity · Escape cancel · Space to pan")
                : String(localized: "Drag to paint · [ ] or ⌃⌥-drag size · Shift-[ ] hardness · 1–0 opacity · Escape cancel · Space to pan")
        case .blur:
            session.blurMode == .blur
                ? String(localized: "Drag to soften · [ ] or ⌃⌥-drag size · Shift-[ ] hardness · 1–0 strength · Space to pan")
                : session.blurMode == .smudge
                ? String(localized: "Drag to smudge · [ ] or ⌃⌥-drag size · Shift-[ ] hardness · 1–0 strength · Space to pan")
                // Liquify holds still what's outside a selection, so the hint says so first.
                : (session.selection != nil ? String(localized: "Outside the selection is frozen") + " · " : "")
                + (session.brushSettings.liquify == .bloat
                ? String(localized: "Hold to swell pixels out from the brush’s center · [ ] or ⌃⌥-drag size · Shift-[ ] hardness · 1–0 strength · Space to pan")
                : session.brushSettings.liquify == .pucker
                ? String(localized: "Hold to draw pixels in toward the brush’s center · [ ] or ⌃⌥-drag size · Shift-[ ] hardness · 1–0 strength · Space to pan")
                : session.brushSettings.liquify == .twirlClockwise
                ? String(localized: "Hold to twirl pixels clockwise around the brush’s center · [ ] or ⌃⌥-drag size · Shift-[ ] hardness · 1–0 strength · Space to pan")
                : session.brushSettings.liquify == .twirlCounterclockwise
                ? String(localized: "Hold to twirl pixels counterclockwise around the brush’s center · [ ] or ⌃⌥-drag size · Shift-[ ] hardness · 1–0 strength · Space to pan")
                : session.brushSettings.liquify == .reconstruct
                ? String(localized: "Drag or hold to put pixels back where they were before Liquify moved them · [ ] or ⌃⌥-drag size · Shift-[ ] hardness · 1–0 strength · Space to pan")
                : session.brushSettings.liquify == .smooth
                ? String(localized: "Drag or hold to even out the kinks Liquify left · [ ] or ⌃⌥-drag size · Shift-[ ] hardness · 1–0 strength · Space to pan")
                : session.brushSettings.liquify == .freezeMask
                ? String(localized: "Paint red over what Liquify should leave alone · [ ] or ⌃⌥-drag size · Shift-[ ] hardness · 1–0 strength · Space to pan")
                : session.brushSettings.liquify == .thawMask
                ? String(localized: "Paint the red away, so Liquify can move it again · [ ] or ⌃⌥-drag size · Shift-[ ] hardness · 1–0 strength · Space to pan")
                : session.brushSettings.liquify == .pushLeft
                ? String(localized: "Drag to push pixels to the left of the brush’s way: dragging down pushes them right · [ ] or ⌃⌥-drag size · Shift-[ ] hardness · 1–0 strength · Space to pan")
                : String(localized: "Drag to push pixels · [ ] or ⌃⌥-drag size · Shift-[ ] hardness · 1–0 strength · Space to pan"))
        case .cloneStamp:
            String(localized: "Option-click to set the source · Drag to clone · [ ] or ⌃⌥-drag size · Shift-[ ] hardness · 1–0 opacity · Space to pan")
        case .spotHealing:
            String(localized: "Drag over blemishes to heal · [ ] or ⌃⌥-drag size · Shift-[ ] hardness · Escape cancel · Space to pan")
        case .type:
            String(localized: "Drag a text box · Click text to edit · Drag box handles to resize · ⌘Return finish · Escape cancel")
        case .shape:
            session.shapeKind == .line
                ? String(localized: "Drag to draw a shape on a new layer · Shift 45° · Option from center · Shift-U or Tab for the next shape · Escape cancel · Space to pan")
                : session.shapeKind == .rectangle
                ? String(localized: "Drag to draw a shape on a new layer · Shift square · Option from center · Shift-U or Tab for the next shape · Escape cancel · Space to pan")
                : String(localized: "Drag to draw a shape on a new layer · Shift circle · Option from center · Shift-U or Tab for the next shape · Escape cancel · Space to pan")
        case .gradient:
            String(localized: "Drag to draw · Drag ends to adjust · Shift 45° · 1–0 opacity · Enter apply · Escape cancel")
        case .crop:
            session.cropPerspective
                ? String(localized: "Drag each corner onto the edge of something square · Drag inside to move · Enter apply · Escape cancel")
                : session.cropStraightens
                ? String(localized: "Drag along something that should be level or upright · Escape cancel · Space to pan")
                : String(localized: "Drag to crop · Enter apply · Escape cancel · Space to pan")
        case .move:
            String(localized: "Drag to move · Handles to resize · Circle to rotate · 1–0 layer opacity · Space to pan")
        case .hand:
            String(localized: "Drag to pan · Pinch to zoom")
        case .idle:
            String(localized: "No tool selected · Press a tool's key to pick one · Space to pan")
        default:
            String(localized: "Click to zoom in · Option-click to zoom out · Drag right or left to zoom smoothly · Space to pan")
        }
    }
}

/// A panel's divider that resizes the panel to its right: drag left to widen, right to narrow, within `range`.
private struct PanelResizeEdge: View {
    @Binding var width: Double
    let range: ClosedRange<Double>
    @State private var startWidth: Double?

    var body: some View {
        Divider().overlay {
            Color.clear.frame(width: 8).contentShape(Rectangle())
                .pointerStyle(.columnResize)
                .gesture(DragGesture(minimumDistance: 1, coordinateSpace: .global)
                    .onChanged { value in
                        let start = startWidth ?? width
                        startWidth = start
                        width = min(range.upperBound, max(range.lowerBound, (start - value.translation.width).rounded()))
                    }
                    .onEnded { _ in startWidth = nil })
                .help("Drag to resize the panel")
        }
    }
}

extension View {
    /// Bordered buttons and pop-up menus drawn as capsules throughout the app. Borderless and plain buttons (the tool
    /// rail, the Layers panel footer) have no border to shape, so they're unaffected.
    func roundedControls() -> some View { buttonBorderShape(.capsule) }
}

extension View {
    /// Return or Escape in a property field gives up its focus and hands it back to the canvas, so a tool's key
    /// works straight away instead of typing into the field.
    func releasesFocusOnCommit(_ session: EditorSession) -> some View {
        onSubmit { session.canvasFocusRequest += 1 }
            .onExitCommand { session.canvasFocusRequest += 1 }
    }
}

/// What a field's key monitor reads. The monitor outlives the view value that installed it, so reading the value
/// and applying the step go through here, refreshed on every redraw.
@MainActor final class ArrowStepper {
    var editing = false
    var value: () -> Double = { 0 }
    var change: (Double) -> Void = { _ in }
    private var monitor: Any?

    /// Takes Up and Down while the field holds focus: one step, or ten with Shift.
    func listen(step: Double) {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            // Only while a field really is being edited: a field left behind (its tool bar swapped out, say) must not
            // keep taking Up and Down from the canvas, where they nudge the layer.
            guard let self, self.editing, event.keyCode == 126 || event.keyCode == 125,
                  NSApp.keyWindow?.firstResponder is NSTextView else { return event }
            let amount = step * (event.modifierFlags.contains(.shift) ? 10 : 1)
            self.change(self.value() + (event.keyCode == 126 ? amount : -amount))
            return nil
        }
    }
    func stopListening() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        editing = false
    }
    deinit {
        if let monitor { NSEvent.removeMonitor(monitor) }
    }
}

/// Up and Down nudge the value in a focused property field, Shift by ten times as much — a text field takes the
/// arrow keys for its insertion point, so they are caught while it holds focus.
private struct ArrowStepping: ViewModifier {
    let step: Double
    let value: () -> Double
    let change: (Double) -> Void
    @FocusState private var focused: Bool
    @State private var stepper = ArrowStepper()
    func body(content: Content) -> some View {
        content
            .focused($focused)
            .onChange(of: focused) { _, editing in
                stepper.editing = editing
                editing ? stepper.listen(step: step) : stepper.stopListening()
            }
            .onDisappear { stepper.stopListening() }
            .onAppear { refresh() }
            .onChange(of: value()) { _, _ in refresh() }
    }
    private func refresh() {
        stepper.value = value
        stepper.change = change
    }
}

enum ArrowStep {
    /// What Up and Down add in a field over `range`: 1, unless that would cross a narrow range in a few presses
    /// (Gamma, an offset), then a tenth or a hundredth.
    static func step(in range: ClosedRange<Double>) -> Double {
        let span = range.upperBound - range.lowerBound
        return span >= 10 ? 1 : span > 1 ? 0.1 : 0.01
    }
}

extension View {
    /// Up and Down step this field's value; each field's own binding keeps it in range.
    func arrowSteps(_ step: Double = 1, value: @escaping () -> Double, change: @escaping (Double) -> Void) -> some View {
        modifier(ArrowStepping(step: step, value: value, change: change))
    }
    /// The same, for a field that already owns its focus: it says when it is being edited.
    func arrowSteps(_ step: Double = 1, editing: Bool, stepper: ArrowStepper,
                    value: @escaping () -> Double, change: @escaping (Double) -> Void) -> some View {
        onAppear { stepper.value = value; stepper.change = change }
            .onChange(of: value()) { _, _ in stepper.value = value; stepper.change = change }
            .onChange(of: editing) { _, active in
                stepper.editing = active
                stepper.value = value
                stepper.change = change
                active ? stepper.listen(step: step) : stepper.stopListening()
            }
            .onDisappear { stepper.stopListening() }
    }
}

/// Reports the width it is laid out at. Kept out of the editor's body, whose type-checking is already near its limit.
private struct WidthReader: ViewModifier {
    @Binding var width: CGFloat
    func body(content: Content) -> some View {
        content.onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
    }
}

/// Files, images and layers dropped on the editor. A layer drag over the Layers panel's list or its blend and opacity
/// controls is the list's own: those take it themselves, and in any sliver between them the editor leaves it alone,
/// rather than flashing the "+" of a copy into this document for a frame.
private struct EditorDropDelegate: DropDelegate {
    let session: EditorSession
    @Binding var targeted: Bool
    let perform: ([NSItemProvider], CGPoint) -> Bool
    private func isListDrag(_ info: DropInfo) -> Bool {
        guard info.hasItemsConforming(to: [ProjectWorkspace.layerType]), !session.layersPanelFrame.isEmpty,
              let window = NSApp.windows.first(where: { $0.isVisible && $0.frame.contains(NSEvent.mouseLocation) }),
              let content = window.contentView else { return false }
        let inWindow = window.convertPoint(fromScreen: NSEvent.mouseLocation)
        let point = CGPoint(x: inWindow.x, y: content.bounds.height - inWindow.y)
        // Within the panel, from the controls' top edge down; above them a drag is free to copy elsewhere.
        let top = session.layerControlsFrame.isEmpty ? session.layersPanelFrame.minY : session.layerControlsFrame.minY
        return session.layersPanelFrame.contains(point) && point.y >= top
    }
    func validateDrop(info: DropInfo) -> Bool { !isListDrag(info) }
    func dropEntered(info: DropInfo) { targeted = !isListDrag(info) }
    func dropExited(info: DropInfo) { targeted = false }
    func dropUpdated(info: DropInfo) -> DropProposal? {
        targeted = !isListDrag(info)
        return isListDrag(info) ? DropProposal(operation: .cancel) : nil
    }
    func performDrop(info: DropInfo) -> Bool {
        targeted = false
        guard !isListDrag(info) else { return false }
        return perform(info.itemProviders(for: [UTType.fileURL.identifier, UTType.image.identifier, ProjectWorkspace.layerType]), info.location)
    }
}
