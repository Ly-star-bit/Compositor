import SwiftUI
import UniformTypeIdentifiers
import Sparkle

@main
struct CompositorApp: App {
    @NSApplicationDelegateAdaptor(CompositorApplicationDelegate.self) private var applicationDelegate
    @AppStorage("navigator.visible") private var showsNavigator = false
    @AppStorage(HistogramPanels.visibleKey) private var showsHistogram = false
    @AppStorage(HistoryPanels.visibleKey) private var showsHistory = false
    private var session: EditorSession { applicationDelegate.session }
    private func filterMenuItem(_ kind: FilterKind) -> some View {
        Button(kind.title + "…") { LiquifyWorkspace.openFilter(kind, on: session) }
            .assignableShortcut(kind.rawValue)
            .disabled(!session.canBeginFilter(kind))
    }
    /// Filter › Liquify: the Liquify window, the Liquify tool in each of its modes, and the commands that act on what
    /// it has done.
    private var liquifyMenu: some View {
        Menu("Liquify") {
            Button(AdjustmentKind.liquify.title + "…") { LiquifyWorkspace.openForActive(on: session) }
                .assignableShortcut("Liquify Window").disabled(session.activeLayer?.isGroup == true)
            Divider()
            ForEach(LiquifyMode.allCases, id: \.self) { mode in
                Button(mode.title) { session.selectLiquify(mode) }.assignableShortcut(mode.shortcutTitle)
            }
            Divider()
            Button("Restore All") { session.restoreLiquify() }.assignableShortcut("Liquify Restore All").disabled(!session.canRestoreLiquify)
            Button("Thaw All") { session.thawLiquify() }.assignableShortcut("Liquify Thaw All").disabled(!session.canThawLiquify)
            Toggle("Show Mesh", isOn: Binding(get: { session.showsLiquifyMesh }, set: { session.setLiquifyMesh($0) }))
                .assignableShortcut("Liquify Show Mesh")
        }
            .disabled(!session.hasDocument)
    }
    var body: some Scene {
        let filterGroups = FilterMenuSettings.shared.visibleGroups
        let filterLayers = FilterMenuSettings.shared.visibleAdjustments
        Window("Compositor", id: "editor") {
            ProjectWorkspaceView(applicationDelegate: applicationDelegate).roundedControls()
        }
            .defaultSize(width: 1180, height: 780)
            // Files opened from Finder or dropped on the Dock icon go to the app delegate, which imports them into
            // the open window. Left to SwiftUI, each one builds a throwaway window and fades the editor out and back.
            .handlesExternalEvents(matching: [])
            // A first launch fills the screen (without going full screen); after that macOS reopens the window at the
            // size it was left.
            .defaultWindowPlacement { _, context in
                WindowPlacement(size: context.defaultDisplay.visibleRect.size)
            }
            // The project's name is already on its tab, so the toolbar doesn't repeat it as a window title.
            .windowToolbarStyle(.unifiedCompact(showsTitle: false))
            .commands {
                CommandGroup(replacing: .undoRedo) {
                    // The Liquify window undoes its own strokes and settings.
                    let session = LiquifyWorkspace.session(over: self.session)
                    // Dialog text fields keep native text undo; document history
                    // is unavailable while an import or modal edit is active.
                    if session.textDraft != nil || session.levels != nil || session.isProjectBusy || session.showsNewDocument || session.showsImporter || session.renamingLayerID != nil {
                        Button("Undo") {
                            if NSApp.isEditingText {
                                NSApp.sendAction(NSSelectorFromString("undo:"), to: nil, from: nil)
                            }
                        }
                            .configuredKeyboardShortcut("z")
                        Button("Redo") {
                            if NSApp.isEditingText {
                                NSApp.sendAction(NSSelectorFromString("redo:"), to: nil, from: nil)
                            }
                        }
                            .configuredKeyboardShortcut("z", modifiers: [.command, .shift])
                    } else if session.transformPhase.isPersistent {
                        // With the transform box up, Undo takes back its last adjustment (`EditorSession.undo`), as
                        // Photoshop's does, and a Move bar field being typed in undoes its typing; the document's own
                        // history waits for Return or Escape.
                        Button("Undo") {
                            if NSApp.isEditingText { NSApp.sendAction(NSSelectorFromString("undo:"), to: nil, from: nil) }
                            else { session.undo(); session.refreshCanvasPreview?() }
                        }
                            .configuredKeyboardShortcut("z")
                        Button("Redo") {
                            if NSApp.isEditingText { NSApp.sendAction(NSSelectorFromString("redo:"), to: nil, from: nil) }
                        }
                            .configuredKeyboardShortcut("z", modifiers: [.command, .shift])
                    } else if session.filterEdit != nil {
                        // A filter's panel has its own undo, of its settings, apart from the document's. A field being
                        // typed in gives up its typing first, so it shows the settings undone.
                        Button("Undo") {
                            NSApp.keyWindow?.makeFirstResponder(nil)
                            session.undoFilterChange()
                        }
                            .configuredKeyboardShortcut("z").disabled(!session.canUndoFilterChange)
                        Button("Redo") {
                            NSApp.keyWindow?.makeFirstResponder(nil)
                            session.redoFilterChange()
                        }
                            .configuredKeyboardShortcut("z", modifiers: [.command, .shift]).disabled(!session.canRedoFilterChange)
                    } else if session.hueSaturation != nil {
                        // Hue/Saturation's panel undoes its own settings too.
                        Button("Undo") {
                            NSApp.keyWindow?.makeFirstResponder(nil)
                            session.undoHueSaturationChange()
                        }
                            .configuredKeyboardShortcut("z").disabled(!session.canUndoHueSaturationChange)
                        Button("Redo") {
                            NSApp.keyWindow?.makeFirstResponder(nil)
                            session.redoHueSaturationChange()
                        }
                            .configuredKeyboardShortcut("z", modifiers: [.command, .shift]).disabled(!session.canRedoHueSaturationChange)
                    } else {
                        // A Save or Open panel's name field undoes its own typing (see `isEditingText`).
                        Button(session.history.canUndo ? String(localized: "Undo \(session.history.undoName.localized)") : String(localized: "Undo")) {
                            if NSApp.keyWindow is NSSavePanel { NSApp.sendAction(NSSelectorFromString("undo:"), to: nil, from: nil) }
                            else { session.undo() }
                        }
                            .configuredKeyboardShortcut("z").disabled(!session.canUndo)
                        Button(session.history.canRedo ? String(localized: "Redo \(session.history.redoName.localized)") : String(localized: "Redo")) {
                            if NSApp.keyWindow is NSSavePanel { NSApp.sendAction(NSSelectorFromString("redo:"), to: nil, from: nil) }
                            else { session.redo() }
                        }
                            .configuredKeyboardShortcut("z", modifiers: [.command, .shift]).disabled(!session.canRedo)
                    }
                }
                CommandGroup(replacing: .newItem) {
                    Button("New Canvas…") {
                        applicationDelegate.showEditor?()
                        Task { await applicationDelegate.projects.newCanvas() }
                    }.configuredKeyboardShortcut("n")
                        .disabled(!applicationDelegate.projects.canStart)
                    Button("Open…") {
                        applicationDelegate.showEditor?()
                        Task { await applicationDelegate.projects.open() }
                    }
                        .configuredKeyboardShortcut("o").disabled(!applicationDelegate.projects.canStart)
                    Menu("Open Recent") {
                        Button("Browse Recent Files…") {
                            applicationDelegate.showEditor?()
                            RecoveredProjectsPanel.show(applicationDelegate.workspace)
                        }
                            .assignableShortcut("Browse Recent Files")
                        Divider()
                        ForEach(RecentProjects.shared.urls, id: \.self) { url in
                            Button(url.deletingPathExtension().lastPathComponent) {
                                applicationDelegate.showEditor?()
                                Task { await applicationDelegate.projects.open(url) }
                            }
                        }
                        Divider()
                        Button("Clear Menu") { RecentProjects.shared.clear() }
                            .assignableShortcut("Clear Open Recent")
                            .disabled(RecentProjects.shared.urls.isEmpty && RecentFiles.shared.entries.isEmpty)
                    }
                        .disabled(!applicationDelegate.projects.canStart)
                    Button("Import…") { session.showsImporter = true }
                        .assignableShortcut("Import")
                        .disabled(session.levels != nil || session.showsBusy || session.isImporting || session.showsNewDocument)
                }
                CommandGroup(replacing: .saveItem) {
                    Button("Save") { Task { await applicationDelegate.projects.save() } }
                        .configuredKeyboardShortcut("s").disabled(!session.hasDocument || !applicationDelegate.projects.canStart)
                    Button("Save As…") { Task { await applicationDelegate.projects.save(asNew: true) } }
                        .configuredKeyboardShortcut("s", modifiers: [.command, .shift])
                        .disabled(!session.hasDocument || !applicationDelegate.projects.canStart)
                    Divider()
                    Button("Export PNG…") { Task { await applicationDelegate.projects.exportPNG() } }
                        .configuredKeyboardShortcut("e", modifiers: [.command, .shift])
                        .disabled(!session.hasDocument || !applicationDelegate.projects.canStart)
                    // Still images or GIF timelines, sized and previewed; ⌥⇧⌘S, Photoshop's long-standing Save for Web, beside
                    // Save and Save As. Its newer Export As key, ⌥⇧⌘W, works too (see the app delegate).
                    Button("Export As…") { Task { await applicationDelegate.projects.exportAs() } }
                        .configuredKeyboardShortcut("s", modifiers: [.command, .option, .shift])
                        .disabled(!session.hasDocument || !applicationDelegate.projects.canStart)
                    // The same files again without the dialog: after a change, or for the next photo.
                    Button("Export Again") { Task { await applicationDelegate.projects.exportAgain() } }
                        .assignableShortcut("Export Again")
                        .disabled(!session.hasDocument || !applicationDelegate.projects.canStart)
                    Button("Export All Open Photos…") { Task { await applicationDelegate.workspace.chooseAndExportOpenPhotos() } }
                        .assignableShortcut("Export All Open Photos")
                        .disabled(!applicationDelegate.workspace.canExportOpenPhotos)
                    Divider()
                    Button("Close Project") {
                        if let window = NSApp.keyWindow,
                           window.identifier == SettingsWindowMarker.identifier || RetouchPanels.contains(window)
                            || HistogramPanels.contains(window) || HistoryPanels.contains(window) || RecoveredProjectsPanel.contains(window) {
                            window.close()
                            return
                        }
                        if let window = applicationDelegate.projects.window {
                            Task { await applicationDelegate.projects.close(window) }
                        }
                    }.configuredKeyboardShortcut("w").disabled(!applicationDelegate.projects.canStart)
                }
                // Grouped: a commands builder takes at most ten items.
                Group {
                    CommandGroup(after: .appInfo) {
                        Button("Check for Updates…") { applicationDelegate.updater.checkForUpdates() }
                            .assignableShortcut("Check for Updates")
                    }
                    CommandGroup(after: .toolbar) {
                        Button("Search Commands…") {
                            CommandPaletteController.shared.toggle(session: session, over: applicationDelegate.projects.window)
                        }
                        .configuredKeyboardShortcut("f", modifiers: [.command])
                        // A plain F, shown as menus show keys; the app hands an F meant for a text field to the field
                        // first (see CompositorApplicationDelegate).
                        Toggle("Toggle Fullscreen", isOn: Binding(get: { session.canvasOnly },
                                                            set: { _ in applicationDelegate.toggleCanvasOnly() }))
                            .keyboardShortcut("f", modifiers: [])
                            .disabled(!session.canToggleCanvasOnly)
                        Divider()
                        // With a dialog's preview open (Export As), these zoom that preview rather than the canvas.
                        Button("Fit Canvas") {
                            if let preview = session.previewZoom { preview(.fit) } else { session.fit() }
                        }.configuredKeyboardShortcut("0").disabled(!session.hasDocument)
                        Button("Actual Pixels") {
                            if let preview = session.previewZoom { preview(.actual) } else { session.zoom(to: 1) }
                        }.configuredKeyboardShortcut("1").disabled(!session.hasDocument)
                        Button("Zoom In") {
                            guard !(NSApp.keyWindow?.firstResponder is NSText) else { return }
                            if let preview = session.previewZoom { preview(.zoomIn) } else { session.zoomKeyboard(by: 1) }
                        }
                            .configuredKeyboardShortcut("=").disabled(!session.hasDocument)
                        Button("Zoom Out") {
                            guard !(NSApp.keyWindow?.firstResponder is NSText) else { return }
                            if let preview = session.previewZoom { preview(.zoomOut) } else { session.zoomKeyboard(by: -1) }
                        }
                            .configuredKeyboardShortcut("-").disabled(!session.hasDocument)
                        Toggle("Navigator (300% and above)", isOn: $showsNavigator)
                            .assignableShortcut("Navigator")
                        Toggle("Pixel Grid (800% and above)", isOn: Binding(get: { session.showsPixelGrid },
                                                                              set: { session.showsPixelGrid = $0 }))
                            .assignableShortcut("Pixel Grid")
                        // The whole picture's tones and colors, apart from the filter dialogs' own histograms.
                        Toggle("Histogram and Scopes", isOn: Binding(get: { showsHistogram },
                                                          set: { HistogramPanels.setVisible($0, workspace: applicationDelegate.workspace) }))
                            .assignableShortcut("Histogram")
                        Toggle("History", isOn: Binding(get: { showsHistory },
                                                        set: { HistoryPanels.setVisible($0, workspace: applicationDelegate.workspace) }))
                            .assignableShortcut("History")
                        // ⌘H: the Move tool's transform box there; the selection's outline and the guides everywhere else.
                        if session.tool == .move {
                            Toggle("Show Transform Controls", isOn: Binding(get: { session.showsTransformControls },
                                                                              set: { session.showsTransformControls = $0 }))
                                .configuredKeyboardShortcut("h").disabled(!session.hasDocument)
                        } else {
                            Toggle("Show Extras", isOn: Binding(get: { session.showsExtras }, set: { session.showsExtras = $0 }))
                                .configuredKeyboardShortcut("h").disabled(!session.hasDocument)
                        }
                        Divider()
                        // Print: the canvas as the chosen CMYK profile will print it, tucked in a submenu as few need it. No
                        // shortcuts (Photoshop's ⌘Y sits by ⌘U and would be hit by mistake); Search Commands finds them.
                        Menu("CMYK") {
                            Toggle("Proof Colors", isOn: Binding(get: { session.proofsColors }, set: { session.proofsColors = $0 }))
                                .assignableShortcut("CMYK Proof Colors")
                                .disabled(!session.hasDocument)
                            Toggle("Gamut Warning", isOn: Binding(get: { session.showsGamutWarning },
                                                                  set: { session.showsGamutWarning = $0 }))
                                .assignableShortcut("CMYK Gamut Warning")
                                .disabled(!session.hasDocument)
                            Divider()
                            Menu("Profile") {
                                let profiles = CMYK.installed()
                                let current = session.proofProfile ?? CMYK.chosen(from: profiles)
                                ForEach(profiles) { profile in
                                    Toggle(profile.name, isOn: Binding(get: { current?.name == profile.name },
                                                                       set: { if $0 { session.proofProfile = profile } }))
                                }
                                Divider()
                                Button("Load Profile…") { loadCMYKProfile() }
                                    .assignableShortcut("Load CMYK Profile")
                            }
                        }
                        Group {
                            Divider()
                            Menu("Show") {
                                Toggle("Grid", isOn: Binding(get: { session.showsGrid }, set: { session.showsGrid = $0 }))
                                    .configuredKeyboardShortcut("'").disabled(!session.hasDocument)
                                Toggle("Guides", isOn: Binding(get: { session.showsGuides }, set: { session.showsGuides = $0 }))
                                    .configuredKeyboardShortcut(";").disabled(!session.hasDocument)
                                Toggle("Distances", isOn: Binding(get: { session.showsDistances }, set: { session.showsDistances = $0 }))
                                    .assignableShortcut("Show Distances")
                                    .disabled(!session.hasDocument)
                            }
                            Button("Grid Settings…") { applicationDelegate.projects.gridSettings() }
                                .assignableShortcut("Grid Settings")
                                .disabled(!session.hasDocument)
                            Toggle("Rulers", isOn: Binding(get: { session.showsRulers }, set: { session.showsRulers = $0 }))
                                .configuredKeyboardShortcut("r").disabled(!session.hasDocument)
                            Divider()
                            Toggle("Snap", isOn: Binding(get: { session.snapEnabled }, set: { session.snapEnabled = $0 }))
                                .configuredKeyboardShortcut(";", modifiers: [.command, .shift]).disabled(!session.hasDocument)
                            Menu("Snap To") {
                                Toggle("Guides", isOn: Binding(get: { session.snapToGuides }, set: { session.snapToGuides = $0 }))
                                    .assignableShortcut("Snap to Guides")
                                    .disabled(!session.hasDocument)
                                Toggle("Grid", isOn: Binding(get: { session.snapToGrid }, set: { session.snapToGrid = $0 }))
                                    .assignableShortcut("Snap to Grid")
                                    .disabled(!session.hasDocument)
                                Toggle("Layers", isOn: Binding(get: { session.snapToLayers }, set: { session.snapToLayers = $0 }))
                                    .assignableShortcut("Snap to Layers")
                                    .disabled(!session.hasDocument)
                                Toggle("Document Bounds", isOn: Binding(get: { session.snapToDocumentBounds },
                                                                        set: { session.snapToDocumentBounds = $0 }))
                                    .assignableShortcut("Snap to Document Bounds")
                                    .disabled(!session.hasDocument)
                            }
                            Divider()
                            Toggle("Lock Guides", isOn: Binding(get: { session.locksGuides }, set: { session.locksGuides = $0 }))
                                .configuredKeyboardShortcut(";", modifiers: [.command, .option]).disabled(!session.hasDocument)
                            Button("Clear Guides") { session.clearGuides() }
                                .assignableShortcut("Clear Guides")
                                .disabled(!session.canClearGuides)
                        }
                    }
                    // ⌘H toggles the transform controls or extras instead of hiding the app, so Hide keeps its
                    // place in the app menu without the shortcut.
                    CommandGroup(replacing: .appVisibility) {
                        Button("Hide Compositor") { NSApp.hide(nil) }
                            .assignableShortcut("Hide Compositor")
                        Button("Hide Others") { NSApp.hideOtherApplications(nil) }
                            .configuredKeyboardShortcut("h", modifiers: [.command, .option])
                        Button("Show All") { NSApp.unhideAllApplications(nil) }
                            .assignableShortcut("Show All")
                    }
                    // No Services: it acts on selected text and files, which an image editor rarely has.
                    CommandGroup(replacing: .systemServices) {}
                }
                CommandGroup(replacing: .pasteboard) {
                    // Canvas pixels when the canvas has focus; text fields keep their own editing.
                    // Cut, Copy and Paste check when chosen rather than through .disabled: what they depend on
                    // (the pasteboard, the copied pixels, the busy flag) isn't observed, so a disabled state could
                    // go stale — the first Paste after a Copy used to beep until something else refreshed the menu.
                    Button("Cut") {
                        if NSApp.isEditingText { NSApp.sendAction(#selector(NSText.cut(_:)), to: nil, from: nil) }
                        else if session.selection != nil, session.canCopyPixels { Task { await session.cutSelection() } }
                        else { NSSound.beep() }
                    }
                        .configuredKeyboardShortcut("x")
                    Button("Copy") {
                        if NSApp.isEditingText { NSApp.sendAction(#selector(NSText.copy(_:)), to: nil, from: nil) }
                        else if session.canCopyPixels || session.canCopyLayer { session.copySelection() }
                        else { NSSound.beep() }
                    }
                        .configuredKeyboardShortcut("c")
                    Button("Copy Merged") { session.copyMergedSelection() }
                        .configuredKeyboardShortcut("c", modifiers: [.command, .shift]).disabled(!session.canCopyMerged)
                    Button("Paste") {
                        // On the New canvas screen an image on the clipboard makes the canvas, even with a size field
                        // being typed in; a size copied as text still goes into the field.
                        if session.canPasteImageAsNewCanvas { Task { await session.pasteImageAsNewCanvas() } }
                        else if NSApp.isEditingText { NSApp.sendAction(#selector(NSText.paste(_:)), to: nil, from: nil) }
                        else if applicationDelegate.workspace.pasteCopiedLayer() { }
                        else if session.canPaste { session.paste() }
                        else { NSSound.beep() }
                    }
                        .configuredKeyboardShortcut("v")
                }
                CommandGroup(after: .pasteboard) {
                    Divider()
                    // Photoshop's fill shortcuts; in a text field they keep their text meaning.
                    Button("Fill with Foreground Color") {
                        if NSApp.isEditingText {
                            NSApp.sendAction(#selector(NSResponder.deleteWordBackward(_:)), to: nil, from: nil)
                        } else { Task { await session.fillSelection(with: .foreground) } }
                    }
                        .configuredKeyboardShortcut(.delete, modifiers: .option).disabled(!session.canEditPixels)
                    Button("Fill with Background Color") {
                        if NSApp.isEditingText {
                            NSApp.sendAction(#selector(NSResponder.deleteToBeginningOfLine(_:)), to: nil, from: nil)
                        } else { Task { await session.fillSelection(with: .background) } }
                    }
                        .configuredKeyboardShortcut(.delete, modifiers: .command).disabled(!session.canEditPixels)
                    Button("Clear Selection Pixels") { Task { await session.clearSelectedPixels() } }
                        .assignableShortcut("Clear Selection Pixels")
                        .disabled(session.selection == nil || !session.canEditPixels)
                    Button("Content-Aware Fill…") { session.beginFilter(.contentAwareFill) }
                        .configuredKeyboardShortcut(.delete, modifiers: .shift).disabled(!session.canContentAwareFill)
                    Divider()
                    KeyboardShortcutsMenuItem()
                }
                CommandMenu("Select") {
                    // A field being edited keeps its own Select All: offer it to the responder chain
                    // first, which covers every kind of text control rather than NSTextView alone,
                    // and select the canvas only when nothing there wanted it.
                    Button("All") {
                        if NSApp.sendAction(#selector(NSText.selectAll(_:)), to: nil, from: nil) { return }
                        guard session.hasDocument else { return }
                        session.selectAll()
                    }
                        // Never disabled: on macOS this menu item is what binds Cmd-A to selectAll:, so
                        // switching it off takes Select All away from every text field too. With no
                        // document and nothing being edited the action simply does nothing.
                        .configuredKeyboardShortcut("a")
                    Button("Deselect") { session.deselect() }
                        .configuredKeyboardShortcut("d").disabled(session.selection == nil || !session.canEditSelection)
                    Button("Inverse") { session.invertSelection() }
                        .configuredKeyboardShortcut("i", modifiers: [.command, .shift])
                        .disabled(session.selection == nil || !session.canEditSelection)
                    Button("Layer's Pixels") {
                        if let id = session.activeLayerID { session.loadLayerSelection(layerID: id) }
                    }
                        .assignableShortcut("Layer's Pixels")
                        .disabled(session.activeLayer?.asset == nil || !session.canEditSelection)
                    Button("Subject") { Task { await session.selectSubject() } }
                        .configuredKeyboardShortcut("a", modifiers: [.command, .option])
                        .disabled(!session.canSelectSubject)
                    Button("Skin") { Task { await session.selectPeople(.skin) } }
                        .assignableShortcut("Select Skin")
                        .disabled(!session.canSelectSubject)
                    Button("Hair") { Task { await session.selectPeople(.hair) } }
                        .assignableShortcut("Select Hair")
                        .disabled(!session.canSelectSubject)
                    Button("Lips") { Task { await session.selectPeople(.lips) } }
                        .assignableShortcut("Select Lips")
                        .disabled(!session.canSelectSubject)
                    Button("Color Range…") { Task { await session.beginColorRange() } }
                        .assignableShortcut("Color Range")
                        .disabled(!session.canSelectColorRange)
                    Button("Mask's Black Areas") {
                        if let id = session.activeLayerID { session.loadMaskSelection(layerID: id) }
                    }
                        .assignableShortcut("Mask's Black Areas")
                        .disabled(session.activeLayer.flatMap { session.selectedMask(for: $0) } == nil || !session.canEditSelection)
                    Divider()
                    Group {
                        Button("Select and Mask…") { session.beginRefineEdge() }
                            .configuredKeyboardShortcut("r", modifiers: [.command, .option]).disabled(!session.canRefineEdge)
                        Divider()
                    }
                    Button("Expand…") { session.promptSelectionAmount(.expand) }
                        .assignableShortcut("Expand")
                        .disabled(!session.canModifySelection)
                    Button("Contract…") { session.promptSelectionAmount(.contract) }
                        .assignableShortcut("Contract")
                        .disabled(!session.canModifySelection)
                    Button("Feather…") { session.promptSelectionAmount(.feather) }
                        .assignableShortcut("Feather")
                        .disabled(!session.canModifySelection)
                }
                CommandMenu("Image") {
                    Button("Curves…") { session.beginFilter(.curves) }
                        .configuredKeyboardShortcut("m").disabled(!session.canAdjustColors || session.hueSaturation != nil)
                    Button("Levels…") { session.beginLevels() }
                        .configuredKeyboardShortcut("l").disabled(!session.canAdjustColors || session.hueSaturation != nil)
                    Button("Hue/Saturation…") { session.beginHueSaturation() }
                        .configuredKeyboardShortcut("u").disabled(!session.canAdjustColors)
                    ForEach(FilterKind.imageMenu, id: \.self) { kind in
                        Button(kind.title + "…") { session.beginFilter(kind) }
                            .assignableShortcut(kind.rawValue)
                            .disabled(!session.canAdjustColors || session.hueSaturation != nil)
                    }
                    Button("Match Color…") { session.beginMatchColor(projects: applicationDelegate.workspace.matchColorProjects(besides: session)) }
                        .assignableShortcut("Match Color")
                        .disabled(!session.canMatchColor)
                    Button(session.isMaskSelected ? "Invert Mask" : "Invert") { Task { await session.invertPixels() } }
                        .configuredKeyboardShortcut("i")
                        .disabled(!session.canInvert)
                    Divider()
                    Button("Canvas Size…") { Task { await applicationDelegate.projects.canvasSize() } }
                        .configuredKeyboardShortcut("c", modifiers: [.command, .option])
                        .disabled(!session.hasDocument || !applicationDelegate.projects.canStart)
                    Button("Image Size…") { Task { await applicationDelegate.projects.imageSize() } }
                        .configuredKeyboardShortcut("i", modifiers: [.command, .option])
                        .disabled(!session.hasDocument || !applicationDelegate.projects.canStart)
                    Button("Trim…") { Task { await applicationDelegate.projects.trim() } }
                        .assignableShortcut("Trim")
                        .disabled(!session.hasDocument || !applicationDelegate.projects.canStart)
                    Group {
                        Divider()
                        Button("Rotate Canvas 90° Clockwise") { session.rotateCanvas(clockwise: true) }
                            .assignableShortcut("Rotate Canvas 90° Clockwise")
                            .disabled(!session.canEditLayers)
                        Button("Rotate Canvas 90° Counterclockwise") { session.rotateCanvas(clockwise: false) }
                            .assignableShortcut("Rotate Canvas 90° Counterclockwise")
                            .disabled(!session.canEditLayers)
                        Button("Flip Canvas Horizontal") { session.flipCanvas(horizontally: true) }
                            .assignableShortcut("Flip Canvas Horizontal")
                            .disabled(!session.canEditLayers)
                        Button("Flip Canvas Vertical") { session.flipCanvas(horizontally: false) }
                            .assignableShortcut("Flip Canvas Vertical")
                            .disabled(!session.canEditLayers)
                    }
                }
                CommandMenu("Filter") {
                    Button(session.lastFilter.map { String(localized: "Last Filter: \($0.title)") } ?? String(localized: "Last Filter")) {
                        Task { await session.repeatLastFilter() }
                    }
                        // ⌃⌘F, as in Photoshop; ⌘F is the command palette.
                        .configuredKeyboardShortcut("f", modifiers: [.command, .control]).disabled(!session.canRepeatLastFilter)
                    Divider()
                    // Opens with no document too: a RAW file can be opened in the window itself.
                    Button("Film Simulation…") { FilmLab.show(session) }
                        .assignableShortcut("Film Simulation")
                    ForEach(filterGroups, id: \.self) { group in
                        Divider()
                        ForEach(group, id: \.self) { kind in
                            filterMenuItem(kind)
                            // Liquify beside Face-Aware Liquify, where Photoshop's Filter menu keeps it.
                            if kind == .faceLiquify { liquifyMenu }
                        }
                    }
                    // A tool, not a filter that can be hidden: it stays when Face-Aware Liquify is.
                    if FilterMenuSettings.shared.hidden.contains(.faceLiquify) {
                        Divider()
                        liquifyMenu
                    }
                    Divider()
                    Button("Background Blur") { Task { await session.buildBackgroundBlur(amount: 40) } }
                        .assignableShortcut("Background Blur")
                        .disabled(!session.canBuildPortraitRetouch || session.retouchPhotoLayer == nil)
                    Button("Remove Stray Hairs…") { session.beginRemoveStrayHairs() }.assignableShortcut("Remove Stray Hairs").disabled(!session.canRemoveStrayHairs)
                }
                Group {
                CommandMenu("Layer") {
                    Menu("New Adjustment Layer") {
                        // The Image menu's adjustments, then the Filter menu's filters.
                        ForEach(AdjustmentKind.imageAdjustments, id: \.self) { kind in
                            Button(kind.title + (kind.isEditable ? "…" : "")) { session.addAdjustment(kind) }
                                .assignableShortcut(kind.shortcutTitle)
                        }
                        if !filterLayers.isEmpty {
                            Divider()
                            ForEach(filterLayers, id: \.self) { kind in
                                Button(kind == .cameraRaw ? String(localized: "Camera Raw Adjustment Layer…") : kind.title + "…") {
                                    session.addAdjustment(kind)
                                }
                                    .assignableShortcut(kind.shortcutTitle)
                            }
                        }
                        Divider()
                        Button(AdjustmentKind.liquify.title + "…") { LiquifyWorkspace.openNew(on: session) }
                            .assignableShortcut(AdjustmentKind.liquify.shortcutTitle)
                    }.disabled(!session.canEditLayers || !session.hasDocument)
                    Button("Edit Adjustment…") {
                        if session.activeLayer?.adjustment?.kind == .liquify, let id = session.activeLayerID {
                            LiquifyWorkspace.open(editing: id, on: session)
                        } else {
                            session.adjustmentEditingID = session.activeLayerID
                        }
                    }.assignableShortcut("Edit Adjustment").disabled(!session.canEditLayers || session.activeLayer?.adjustment == nil)
                    Button("Apply to All Open Photos") { applicationDelegate.workspace.applyToOpenPhotosCommand() }
                        .assignableShortcut("Apply to All Open Photos")
                        .disabled(!applicationDelegate.workspace.canApplyToOpenPhotos)
                    Divider()
                    Button(session.canTransformSelection ? "Free Transform Selection" : "Free Transform") { session.transformCommand() }
                        .configuredKeyboardShortcut("t").disabled(!session.canTransform && !session.canTransformSelection)
                    // Photoshop's Edit › Transform › Warp: the mesh over the selected pixels, or the layer.
                    Button(session.transformPhase.isFloating || session.canTransformSelection ? "Warp Selection" : "Warp Layer") {
                        session.beginWarp()
                    }
                    .assignableShortcut("Warp Layer / Selection")
                    .disabled(!session.canStartWarp)
                    // Photoshop's Edit › Puppet Warp: pins on the selected pixels, or the layer.
                    Button("Puppet Warp") { session.beginPuppetWarp() }
                        .assignableShortcut("Puppet Warp")
                        .disabled(!session.canStartWarp)
                    Button(session.selection == nil ? "Duplicate Layer" : "Layer via Copy") { session.layerViaCopy() }
                        .configuredKeyboardShortcut("j").disabled(!session.canCopyPixels && !(session.selection == nil && session.canEditLayers && session.activeLayer != nil))
                    Divider()
                    Button(session.selectedClippingTitle) { session.toggleSelectedClipping() }
                    .configuredKeyboardShortcut("g", modifiers: [.command, .option])
                    .disabled(!session.canToggleSelectedClipping)
                    Divider()
                    Button("Group Selected Layers") { session.groupSelectedLayers() }
                        .configuredKeyboardShortcut("g").disabled(!session.canEditLayers)
                    Button("Ungroup Layers") { session.ungroupLayers() }
                        .configuredKeyboardShortcut("g", modifiers: [.command, .shift]).disabled(!session.canUngroupLayers)
                    Button("Move Out of Folder") { session.moveActiveLayerOutOfGroup() }
                        .assignableShortcut("Move Out of Folder")
                        .disabled(!session.canEditLayers || session.activeLayer?.parentID == nil)
                    Button("New Blank Layer") { session.addBlankLayer() }
                        .configuredKeyboardShortcut("n", modifiers: [.command, .shift]).disabled(!session.canEditLayers)
                    Button("Rename Layer…") { session.renamingLayerID = session.activeLayerID }
                        .assignableShortcut("Rename Layer")
                        .disabled(!session.canEditLayers || session.activeLayer == nil)
                    Button(session.visibilityTitle) {
                        session.toggleSelectedLayersVisibility()
                    }.assignableShortcut("Show / Hide Layers").disabled(!session.canEditLayers || session.activeLayer == nil)
                    Divider()
                    Button("Move Layer Up") { session.moveActiveLayer(by: 1) }
                        .configuredKeyboardShortcut("]").disabled(!session.canMoveActiveLayer(by: 1))
                    Button("Move Layer Down") { session.moveActiveLayer(by: -1) }
                        .configuredKeyboardShortcut("[").disabled(!session.canMoveActiveLayer(by: -1))
                    Group {
                        Button(session.mergeTitle) { Task { await session.mergeLayers() } }
                            .configuredKeyboardShortcut("e").disabled(!session.canMergeLayers)
                        // Photoshop's ⌥⇧⌘E: everything showing as a new layer on top, the others kept.
                        Button("Stamp Visible") { Task { await session.stampVisible() } }
                            .configuredKeyboardShortcut("e", modifiers: [.command, .option, .shift]).disabled(!session.canStampVisible)
                        // As in the Layers panel's menu: whichever would change a selected layer, both for a mix.
                        if session.canConvertToSixteenBit || !session.canConvertToEightBit {
                            Button("Convert to 16-Bit") { session.convertLayers(toSixteenBit: true) }
                                .assignableShortcut("Convert to 16-Bit")
                                .disabled(!session.canConvertToSixteenBit)
                        }
                        if session.canConvertToEightBit {
                            Button("Convert to 8-Bit") { session.convertLayers(toSixteenBit: false) }
                                .assignableShortcut("Convert to 8-Bit")
                        }
                        Divider()
                        Button("Flip Layer Horizontal") { session.flipLayers(horizontally: true) }
                            .assignableShortcut("Flip Layer Horizontal")
                            .disabled(!session.canTransform)
                        Button("Flip Layer Vertical") { session.flipLayers(horizontally: false) }
                            .assignableShortcut("Flip Layer Vertical")
                            .disabled(!session.canTransform)
                        Menu("Align") {
                            ForEach(LayerAlignment.allCases, id: \.self) { alignment in
                                Button(alignment.title) { session.alignLayers(alignment) }
                                    .assignableShortcut(alignment.shortcutTitle)
                            }
                        }
                            .disabled(!session.canAlignLayers)
                        Menu("Distribute") {
                            ForEach(LayerDistribution.allCases, id: \.self) { distribution in
                                Button(distribution.title) { session.distributeLayers(distribution) }
                                    .assignableShortcut(distribution.shortcutTitle)
                            }
                        }
                            .disabled(!session.canDistributeLayers)
                    }
                    Divider()
                    Button(session.selectedEffect.map { String(localized: "Delete \($0.kind.title)") } ?? (session.isMaskSelected && session.activeLayer.flatMap({ session.selectedMask(for: $0) }) != nil ? String(localized: "Delete Layer Mask") : session.selectedLayerIDs.count > 1 ? String(localized: "Delete Layers") : String(localized: "Delete Layer"))) {
                        session.deleteLayerOrMask()
                    }
                        .assignableShortcut("Delete Layer / Mask / Effect")
                        .disabled(!session.canEditLayers || session.activeLayer == nil)
                }
                // Portrait work: the panel that sets a retouch up in one go, the AI panel, and each part on its own.
                CommandMenu("Retouch") {
                    Button("Portrait Retouch Panel…") { RetouchPanels.showPortrait(applicationDelegate.workspace) }
                        .assignableShortcut("Portrait Retouch Panel")
                    Button("AI Panel…") { RetouchPanels.showAI(applicationDelegate.workspace) }
                        .assignableShortcut("AI Panel")
                    Divider()
                    Button("Frequency Separation…") { session.beginFrequencyPreview() }
                        .assignableShortcut("Frequency Separation")
                        .disabled(!session.canPreviewFrequencies)
                    Button("Skin Smoothing") { buildRetouch { $0.skinSmoothing = true } }
                        .assignableShortcut("Skin Smoothing")
                        .disabled(!session.canBuildPortraitRetouch || session.retouchPhotoLayer == nil)
                    Button("Neutral Gray Layer") { buildRetouch { $0.neutralGray = true } }
                        .assignableShortcut("Neutral Gray Layer")
                        .disabled(!session.canBuildPortraitRetouch)
                    Button("Dual Curves") { buildRetouch { $0.dualCurves = true } }
                        .assignableShortcut("Dual Curves")
                        .disabled(!session.canBuildPortraitRetouch)
                    Button("Inspection Layers") { buildRetouch { $0.inspection = true } }
                        .assignableShortcut("Inspection Layers")
                        .disabled(!session.canBuildPortraitRetouch)
                }
                }
            }
        Settings {
            CompositorSettingsView(updater: applicationDelegate.updater).roundedControls()
        }
    }

    /// One part of a portrait retouch, from the Retouch menu, with its settings left automatic.
    private func buildRetouch(_ part: (inout PortraitRetouchOptions) -> Void) {
        var options = PortraitRetouchOptions(frequencySeparation: false, skinSmoothing: false, neutralGray: false,
                                             dualCurves: false, inspection: false)
        part(&options)
        let session = session
        Task { await session.buildPortraitRetouch(options) }
    }

    /// View › CMYK › Profile › Load Profile: a CMYK ICC profile picked from anywhere, kept and chosen.
    private func loadCMYKProfile() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [UTType(filenameExtension: "icc") ?? .data, UTType(filenameExtension: "icm") ?? .data]
        panel.message = String(localized: "Choose a CMYK ICC profile, such as the one your printer gave you")
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do { session.proofProfile = try CMYK.load(url) }
        catch { session.importError = error.localizedDescription }
    }
}

extension NSApplication {
    /// Whether the keyboard is in a text field, so Cut, Copy, Paste, Undo and the fill shortcuts act on its text rather
    /// than the canvas. A Save or Open panel counts: the sandbox runs it in another process, so its file name field
    /// isn't a text view of ours, and copying or pasting a name there reached the canvas instead.
    var isEditingText: Bool { keyWindow?.firstResponder is NSTextView || keyWindow is NSSavePanel }
}
