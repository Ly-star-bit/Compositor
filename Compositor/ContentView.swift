import SwiftUI
import UniformTypeIdentifiers

struct ContentView: View {
    /// The right column's width, remembered across launches.
    @AppStorage(StudioColumn.widthKey) private var columnWidth = StudioColumn.width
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
    /// The window's width, which limits the column's. Until it's known, the least there is: a column too wide at first
    /// has the toolbar put what is over it in a menu.
    @State private var windowWidth: CGFloat = 800
    /// What was dragged, as far as this window has room for it.
    private var shownColumnWidth: Binding<Double> {
        Binding(get: { StudioColumn.width(columnWidth, in: windowWidth) }, set: { columnWidth = StudioColumn.width($0, in: windowWidth) })
    }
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
            }
            if session.tool.isBrushTool {
                BrushControls(session: session)
            }
            if session.tool.isSelectionTool {
                LassoControls(session: session)
            }
            if session.tool == .gradient {
                GradientControls(session: session)
            }
            if session.tool == .type {
                TypeControls(session: session)
            }
            if session.tool == .shape {
                ShapeControls(session: session)
            }
            if session.tool == .eyedropper {
                HStack(spacing: 0) {
                    Text("Eyedropper").toolTitle()
                    Toggle("Sample Ring", isOn: $session.showsSampleRing).fixedSize().padding(.trailing, StudioOption.gap)
                    ToolHint(session: session).frame(maxWidth: .infinity, alignment: .leading)
                }.toolHeaderBar()
            }
            if session.tool == .hand || session.tool == .zoom {
                NavigationToolHeader(session: session)
            }
            if session.tool == .crop {
                CropControls(session: session)
            }
            // No tool (A) keeps the header, so the canvas doesn't jump.
            if session.tool == .idle {
                HStack(spacing: 0) {
                    Text("Select a tool").toolTitle()
                    ToolHint(session: session).frame(maxWidth: .infinity, alignment: .leading)
                }.toolHeaderBar()
            }
        }
    }

    @ViewBuilder private var editorStack: some View {
        HStack(spacing: 0) {
            table
            if !session.canvasOnly || StudioColumn.shared.edit != nil {
                PanelResizeEdge(width: shownColumnWidth, range: StudioColumn.widths)
                StudioColumnView(session: session)
                    .frame(width: shownColumnWidth.wrappedValue)
                    .padding(.trailing, Studio.margin).padding(.vertical, session.canvasOnly ? Studio.margin : 0)
                    .padding(.bottom, session.canvasOnly ? 0 : Studio.margin)
            }
        }
        .modifier(WidthReader(width: $windowWidth))
    }

    /// All but the column: the tool's options over the rail and the canvas, and the bar with the zoom under the canvas.
    @ViewBuilder private var table: some View {
        VStack(spacing: 0) {
            if !session.canvasOnly, session.hasDocument {
                // Options with no room are behind the bar's "…": it never pushes the column out.
                toolHeaders.frame(minWidth: 0, maxWidth: .infinity, alignment: .leading).clipped()
            }
            HStack(spacing: 0) {
                if !session.canvasOnly { ToolRail(session: session) }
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
                            BrushErrorNote(session: session)
                        }
                        .onGeometryChange(for: CGRect.self) { $0.frame(in: .named("editor")) } action: { canvasFrame = $0 }
                    }
                    .studioTable(rounded: !session.canvasOnly)
                    if !session.canvasOnly {
                        EditorTimelines(session: session)
                        EditorStatusBar(session: session)
                    }
                }
            }
        }
        .frame(minWidth: 0, maxWidth: .infinity)
    }

    // Split again for 1.1: the chain outgrew the type checker once more.
    @ViewBuilder private var editorChrome: some View {
        editorStack
        .background(CompositorAppearance.editorBackground, ignoresSafeAreaEdges: [])
        .background {
            StudioColumnPlace().frame(width: 0, height: 0)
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
                RoundedRectangle(cornerRadius: 8).strokeBorder(Studio.mark, lineWidth: 3)
                    .frame(width: max(0, canvasFrame.width - 6), height: max(0, canvasFrame.height - 6))
                    .position(x: canvasFrame.midX, y: canvasFrame.midY)
                    .allowsHitTesting(false)
            }
        }
        .onAppear { applicationDelegate?.showEditor = { openWindow(id: "editor") } }
        .onDisappear { StudioColumn.shared.closeEdit() }
        // Canvas Only (F): the canvas runs up under where the title bar was, so no gray strip is left across the top.
        // The toolbar itself is hidden and shown by the window (see `toggleCanvasOnly`), which lays its buttons out
        // again properly; hidden here instead, it came back with the tabs over the window buttons.
        .ignoresSafeArea(.container, edges: session.canvasOnly ? .top : [])
        .navigationTitle(documentTitle)
        .toolbar {
            if let workspace = applicationDelegate?.workspace {
                ToolbarItem(placement: .navigation) {
                    ProjectTabStrip(workspace: workspace, newButton: AnyView(newCanvasButton))
                        // The toolbar gives it the room left between the traffic lights and the column's pages, in the
                        // same pass as it places those, so nothing shifts as the window is resized. A width worked out
                        // here from the window's arrived a pass late. Tabs with no room are behind a menu of their own.
                        .frame(minWidth: 200, maxWidth: .infinity, alignment: .leading)
                        .frame(height: 34)
                        .background(ToolbarItemStretch())
                }
                .sharedBackgroundVisibility(.hidden)
            } else {
                ToolbarItem(placement: .navigation) { newCanvasButton }.sharedBackgroundVisibility(.hidden)
            }
            // Absorb all remaining navigation-toolbar width before what is over the column.
            // Without this spacer, the growing tab strip pushes the primary actions left.
            ToolbarSpacer(.flexible, placement: .navigation)
            ToolbarItem(placement: .primaryAction) {
                StudioColumnBar(session: session, workspace: applicationDelegate?.workspace)
                    .frame(width: shownColumnWidth.wrappedValue)
            }
            .sharedBackgroundVisibility(.hidden)
        }
        // The window's color shows there instead (see `ProjectWindowView`).
        .toolbarBackgroundVisibility(.hidden, for: .windowToolbar)
    }

    var body: some View {
        editorChrome
        .onChange(of: session.levels == nil) { _, closed in
            if closed { levelsPanel.close() }
            else {
                levelsPanel.onClose = { session.cancelLevels() }
                levelsPanel.show(title: String(localized: "Levels"), content: LevelsSheet(session: session), column: true)
            }
        }
        .onChange(of: session.colorRange == nil) { _, closed in
            if closed { colorRangePanel.close() }
            else {
                colorRangePanel.onClose = { session.cancelColorRange() }
                colorRangePanel.show(title: String(localized: "Color Range"), content: ColorRangeSheet(session: session), column: true)
            }
        }
        .onChange(of: session.hueSaturation == nil) { _, closed in
            if closed { adjustmentPanel.close() }
            else {
                adjustmentPanel.onClose = { session.cancelHueSaturation() }
                adjustmentPanel.show(title: String(localized: "Hue/Saturation"), content: HueSaturationSheet(session: session), column: true)
            }
        }
        .onChange(of: session.effectsEditing) { _, selection in
            if let selection {
                effectsPanel.onClose = { session.finishEffectsEditing(commit: false) }
                effectsPanel.show(title: selection.kind.rawValue.localized, content: EffectsSheet(session: session, kind: selection.kind), column: true)
            } else { effectsPanel.close() }
        }
        .background { EffectsEditingWatcher(session: session); AdjustmentOpener(session: session) }
        .modifier(PanelEditPanels(session: session))
        .onChange(of: session.selectionAmountOperation) { _, operation in
            if let operation {
                selectionAmountPanel.onClose = { session.selectionAmountOperation = nil }
                selectionAmountPanel.show(title: (operation.rawValue + " Selection").localized,
                    content: SelectionAmountSheet(session: session, operation: operation), column: true)
            } else { selectionAmountPanel.close() }
        }
        // Last Filter applies without the panel.
        .onChange(of: session.filterEdit == nil || session.filterEdit?.repeating == true) { _, closed in
            if closed { filterPanel.close() }
            else {
                filterPanel.onClose = { session.cancelFilter() }
                let isCameraRaw = session.filterEdit?.kind == .cameraRaw
                filterPanel.show(title: session.filterEdit?.kind.rawValue.localized ?? String(localized: "Filter"), content: FilterSheet(session: session),
                                 placement: isCameraRaw ? .dockedToMainWindowRight : .automatic, column: !isCameraRaw)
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
        .alert("This project is over the size limit", isPresented: Binding(get: { session.sizeWarning != nil },
            set: { if !$0 { session.sizeWarning = nil } })) {
            } message: { Text(session.sizeWarning ?? "") }
        .alert("Couldn’t crop", isPresented: Binding(get: { session.cropError != nil },
            set: { if !$0 { session.cropError = nil } })) {
            } message: { Text(session.cropError ?? "") }
    }
    private var newCanvasButton: some View {
        Button { requestNewCanvas() } label: {
            Image(systemName: "plus").font(.system(size: 13, weight: .medium)).foregroundStyle(CompositorAppearance.rowText)
                .frame(width: 28, height: 28).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("New canvas")
        .help("New canvas (⌘N)").accessibilityIdentifier("newCanvasToolbar")
        .disabled(session.isImporting || session.showsBusy || session.levels != nil)
        .modifier(NewProjectDropTarget(workspace: applicationDelegate?.workspace))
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

/// What went wrong, at the foot of the photo and in nobody's way: a brush that couldn't paint, a selection that couldn't be
/// made, a text box over the limit. It goes when dismissed or after a few seconds. Apart from the window's own views, whose
/// chain of modifiers is as long as the type checker takes.
struct BrushErrorNote: View {
    let session: EditorSession

    var body: some View {
        ZStack(alignment: .bottom) {
            if let message = session.brushError {
                note(message).padding(.horizontal, 24).padding(.bottom, 14)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                    .transition(.opacity.combined(with: .move(edge: .bottom)))
            }
        }
        .animation(.easeOut(duration: 0.18), value: session.brushError)
        .task(id: session.brushError) {
            guard session.brushError != nil else { return }
            try? await Task.sleep(for: .seconds(7))
            if !Task.isCancelled { session.brushError = nil }
        }
    }

    private func note(_ message: String) -> some View {
        let shape = RoundedRectangle(cornerRadius: Studio.corner, style: .continuous)
        return HStack(alignment: .top, spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(CompositorAppearance.warning).padding(.top, 1)
            Text(message).multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
            Button { session.brushError = nil } label: {
                Image(systemName: "xmark").font(.system(size: 10, weight: .semibold)).foregroundStyle(.secondary)
                    .frame(width: 18, height: 18).contentShape(Rectangle())
            }
            .buttonStyle(.plain).help("Dismiss").accessibilityLabel("Dismiss")
        }
        .font(PanelText.row)
        .padding(.leading, 14).padding(.trailing, 9).padding(.vertical, 9)
        .fixedSize(horizontal: false, vertical: true)
        .background(Studio.raised, in: shape)
        .overlay { StudioEdge(shape: shape) }
        .shadow(color: .black.opacity(0.3), radius: 10, y: 4)
        .frame(maxWidth: 560)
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
    @State private var width: CGFloat = 1000
    /// What there is to say now is said whole: sooner than for a hint, the rest gives way to it.
    private var isTight: Bool { width < (session.notice == nil ? 560 : 900) }

    var body: some View {
        HStack(spacing: 16) {
            // Under a narrow canvas what is to be read now has the zoom's place too.
            if session.document != nil, session.notice == nil || !isTight { StudioZoom(session: session) }
            texts
            // The zoom and this stay whole; what is between them gives way.
            StudioCompare(session: session, isCompact: isTight).layoutPriority(1)
        }
        .font(.system(size: 11).monospacedDigit()).foregroundStyle(CompositorAppearance.secondaryText).lineLimit(1)
        .environment(\.isOnFrame, true)
        .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading).frame(height: Studio.viewBarHeight).clipped()
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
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

    /// Each whole, or left out where there's no room for all of them; what the app has to say stays longest.
    private var texts: some View {
        FittingRow(endsWithLast: true) {
            if let document = session.document {
                Text(verbatim: "\(document.width) × \(document.height) px").accessibilityIdentifier("canvasDimensions").fitting(rank: 60, isWhole: true)
                if let draft = session.shapeDraft, let size = session.dragOutSize {
                    Text(draft.kind == .line ? String(localized: "Line \(size.text)") : String(localized: "Shape \(size.text)"))
                        .accessibilityIdentifier("shapeDimensions").fitting(rank: 80, isWhole: true)
                } else if let size = session.selectionSize {
                    Text(session.selectionFeather.map { String(localized: "Selection \(String(size.width)) × \(String(size.height)) px · Feather \(String($0)) px") }
                         ?? String(localized: "Selection \(String(size.width)) × \(String(size.height)) px"))
                        .accessibilityIdentifier("selectionDimensions").fitting(rank: 80, isWhole: true)
                }
                Text(session.colorSpaceSummary).fitting(rank: 50, isWhole: true)
                if showingHistoryNotice {
                    Text("Older undo steps were dropped to stay within memory.")
                        .accessibilityIdentifier("historyTrimmed").fitting(rank: 90, isWhole: true)
                }
            } else if session.notice == nil { Text("Ready when you are").fitting(rank: 60, isWhole: true) }
            if let notice = session.notice {
                Text(notice.text).truncationMode(.tail).help(notice.text)
                    .accessibilityIdentifier("editorNotice").fitting(rank: FittingRow.always, isWhole: true)
            }
            if session.showsBusy {
                busy("Working…")
            } else if session.isImporting {
                busy("Importing images…")
            } else if !ToolHint.isInToolBar(session) {
                ToolHint(session: session).fitting(rank: 0)
            } else {
                Color.clear.frame(width: 0, height: 0).fitting(rank: 0)
            }
        }
    }

    private func busy(_ text: LocalizedStringKey) -> some View {
        HStack(spacing: 8) {
            ProgressView().controlSize(.mini)
            Text(text)
        }
        .fitting(rank: FittingRow.always, isWhole: true)
    }
}

/// The keys and gestures of the tool in use: in the bar under the canvas, or for a tool without options of its own, where
/// those would be. One line, of as many of them as there's room for; the whole of it is in the tooltip.
struct ToolHint: View {
    let session: EditorSession

    static func isInToolBar(_ session: EditorSession) -> Bool { [.hand, .zoom, .eyedropper, .idle].contains(session.tool) }

    var body: some View {
        let text = text, parts = text.components(separatedBy: " · ")
        FittingRow {
            ForEach(parts.indices, id: \.self) { index in
                Text(verbatim: (index > 0 ? " · " : "") + parts[index]).lineLimit(1).fitting(rank: -index, gap: 0, isWhole: true)
            }
        }
        .font(PanelText.note).foregroundStyle(CompositorAppearance.secondaryText).help(text)
        .accessibilityElement(children: .ignore).accessibilityLabel(text).accessibilityAddTraits(.isStaticText)
    }

    private var text: String {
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
                : session.brushKind == .light && !session.isMaskSelected
                ? session.lightBrushAction + " · " + String(localized: "D black and white · X swap · [ ] or ⌃⌥-drag size · Shift-[ ] hardness · 1–0 opacity · Escape cancel")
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

/// The gap beside the column, which resizes it: drag left to widen, right to narrow, within `range`.
private struct PanelResizeEdge: View {
    @Binding var width: Double
    let range: ClosedRange<Double>
    @State private var startWidth: Double?

    var body: some View {
        Color.clear.frame(width: Studio.gap).overlay {
            Color.clear.frame(width: 10).contentShape(Rectangle())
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
    /// The app's push buttons, and pop-up menus with corners to match. Borderless and plain buttons (the tool rail, the
    /// Layers panel footer) say so themselves, so they're unaffected.
    func roundedControls() -> some View { buttonStyle(.studio).buttonBorderShape(.roundedRectangle(radius: PanelCorner.control)) }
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
    /// The field's: one in another window keeps its focus there, and its keys are its own.
    private weak var window: NSWindow?

    /// Takes Up and Down while the field holds focus: one step, or ten with Shift.
    func listen(step: Double) {
        guard monitor == nil else { return }
        window = NSApp.keyWindow
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            // Only while a field really is being edited: a field left behind (its tool bar swapped out, say) must not
            // keep taking Up and Down from the canvas, where they nudge the layer.
            // Nor from a slider used since.
            guard let self, self.editing, event.keyCode == 126 || event.keyCode == 125, SliderArrows.current == nil,
                  self.window == nil || event.window === self.window,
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
            .onDisappear {
                stepper.stopListening()
                // Nor is what the field changes kept by a field that is gone.
                stepper.value = { 0 }
                stepper.change = { _ in }
            }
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
