import AppKit
import SwiftUI
import Testing
@testable import Compositor

/// The window's right column: its pages, the dialogs in it, and who the keyboard is for. Nothing is put on the screen.
@MainActor @Suite(.serialized) struct StudioColumnTests {
    /// The editor in a window, as the app has it.
    @MainActor private final class Editor {
        let delegate = CompositorApplicationDelegate()
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1280, height: 860), styleMask: [.titled, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
        var workspace: ProjectWorkspace { delegate.workspace }
        var session: EditorSession { workspace.current.session }
        var column: StudioColumn { .shared }

        init(foldsLayers: Bool = false) async throws {
            window.isReleasedWhenClosed = false
            let defaults = HeldDefaults()
            defaults.set(foldsLayers, forKey: "studio.foldsLayersUnderPortrait")
            let host = NSHostingView(rootView: ProjectWorkspaceView(applicationDelegate: delegate).roundedControls().defaultAppStorage(foldsLayers ? defaults : .standard))
            host.sizingOptions = []
            window.contentView = host
            session.createDocument(width: 60, height: 40)
            let context = try BrushRaster.context(width: 60, height: 40, mask: false)
            context.setFillColor(CGColor(srgbRed: 0.7, green: 0.5, blue: 0.4, alpha: 1))
            context.fill(CGRect(x: 0, y: 0, width: 60, height: 40))
            let image = try #require(context.makeImage())
            session.insert(ImportedImage(image: image, thumbnail: image, name: "Photo"))
            try await until { self.canvas != nil && StudioColumn.shared.window === self.window }
        }

        var canvas: CanvasView? { FloatingPanelController.canvas(in: window) }

        /// The window laid out again until `done`, for as long as a busy machine takes.
        func until(_ location: SourceLocation = #_sourceLocation, _ done: () -> Bool) async throws {
            for _ in 0..<300 {
                window.layoutIfNeeded()
                if done() { return }
                try await Task.sleep(for: .milliseconds(10))
            }
            Issue.record("it never came", sourceLocation: location)
        }

        func rest() async throws {
            for _ in 0..<12 { window.layoutIfNeeded(); try await Task.sleep(for: .milliseconds(10)) }
        }

        /// A key as the app gives it to its window: to the buttons whose key it is, unless the column sends it past them.
        /// Whether a button took it.
        @discardableResult func press(_ code: UInt16, _ characters: String) throws -> Bool {
            let key = try event(code, characters)
            return !column.sendsPast(key) && window.performKeyEquivalent(with: key)
        }

        func event(_ code: UInt16, _ characters: String, _ flags: NSEvent.ModifierFlags = []) throws -> NSEvent {
            try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                                          context: nil, characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code))
        }

        /// The first field in `view` that can be typed in.
        static func field(in view: NSView) -> NSTextField? {
            if let field = view as? NSTextField, field.isEditable, field.isEnabled, !field.isHiddenOrHasHiddenAncestor { return field }
            return view.subviews.lazy.compactMap(field).first
        }

        func close() async throws {
            StudioColumn.shared.showLayers()
            window.contentView = nil
            for _ in 0..<5 { try await Task.sleep(for: .milliseconds(10)) }
        }
    }

    @Test func theHeightIsSharedOut() {
        typealias Column = StudioColumn
        #expect(Column.heights(in: 800, fit: nil) == (0, 800))
        // Camera Raw takes all but the line the layers fold to; unfolded, they have a list's height.
        #expect(Column.heights(in: 800, fit: .all, folded: true) == (800 - Studio.gap - Column.foldedHeight, Column.foldedHeight))
        #expect(Column.heights(in: 800, fit: .all, folded: false).layers == Column.layersHeight)
        // A dialog is as tall as its contents, and the layers have the rest, unless that is too little for a list.
        #expect(Column.heights(in: 800, fit: .contents, contents: 300) == (300, 800 - Studio.gap - 300))
        #expect(Column.heights(in: 800, fit: .contents, contents: 700) == (800 - Studio.gap - Column.foldedHeight, Column.foldedHeight))
        for total in stride(from: 0, through: 1400, by: 35) as StrideThrough<CGFloat> {
            for (fit, contents) in [(Column.Fit.all, nil), (.contents, nil), (.contents, 180), (.contents, 2000)] as [(Column.Fit, CGFloat?)] {
                for folded in [true, false] {
                    let heights = Column.heights(in: total, fit: fit, contents: contents, folded: folded)
                    #expect(heights.panel >= 0 && heights.layers >= 0)
                    #expect(heights.panel + heights.layers <= max(total, Column.foldedHeight + Studio.gap), "\(total) \(fit) \(folded)")
                }
            }
        }
    }

    @Test func aDialogOpensInTheColumnAndReturnAndEscapeAnswerIt() async throws {
        let editor = try await Editor(), session = editor.session
        editor.window.makeFirstResponder(editor.canvas)
        session.beginFilter(.gaussianBlur)
        try await editor.until { editor.column.edit?.holder != nil }
        #expect(NSApp.windows.allSatisfy { $0.identifier?.rawValue != "filterPanel" }, "no window of its own")
        #expect(editor.column.edit?.title == FilterKind.gaussianBlur.rawValue.localized)
        try await editor.rest()
        #expect(editor.window.firstResponder is NSText, "its first number is ready to type over")
        #expect(try editor.press(53, "\u{1b}"), "Escape is Cancel")
        try await editor.until { editor.column.edit == nil }
        #expect(session.filterEdit == nil)
        try await editor.rest()
        #expect(editor.window.firstResponder === editor.canvas, "the canvas has the keyboard again")

        // Return, with the keyboard on the canvas: still OK.
        session.beginFilter(.gaussianBlur)
        try await editor.until { editor.column.edit?.holder != nil }
        try await editor.rest()
        editor.window.makeFirstResponder(editor.canvas)
        let steps = session.history.undoCount
        #expect(try editor.press(36, "\r"))
        try await editor.until { editor.column.edit == nil && session.filterEdit == nil }
        #expect(session.history.undoCount == steps + 1, "applied, in one step")
        try await editor.close()
    }

    /// Frequency Separation's first number has the keyboard as it opens, and Auto is still on.
    @Test func theKeyboardInTheRadiusLeavesAutoOn() async throws {
        let editor = try await Editor(), session = editor.session
        session.beginFrequencyPreview()
        guard case .frequency(let model) = session.panelEdit else { Issue.record("it didn't open"); return }
        try await editor.until { editor.column.edit?.holder != nil && !model.isPreparing }
        try await editor.rest()
        #expect(editor.window.firstResponder is NSText && !model.isManual && model.radius == model.autoRadius)
        session.cancelPanelEdit()
        try await editor.close()
    }

    /// A stroke, an outline or typing somewhere else has its own Escape and Return: neither closes the dialog, with what was set
    /// in it lost.
    @Test func theKeysAreNotTheDialogsWhileSomethingElseHasThem() async throws {
        let editor = try await Editor(), session = editor.session
        session.beginFilter(.gaussianBlur)
        try await editor.until { editor.column.edit?.holder != nil }
        try await editor.rest()
        editor.window.makeFirstResponder(editor.canvas)
        for (code, key) in [(53, "\u{1b}"), (36, "\r")] as [(UInt16, String)] {
            session.lassoDraft = LassoDraft(points: [.zero, CGPoint(x: 9, y: 9)], mode: .replace, kind: .polygonal)
            #expect(editor.canvas?.answersKeysItself == true)
            #expect(try !editor.press(code, key))
            #expect(session.lassoDraft == nil, "the outline had the key")
        }
        let elsewhere = NSTextField(string: "a name")
        editor.window.contentView?.addSubview(elsewhere)
        editor.window.makeFirstResponder(elsewhere)
        #expect(try !editor.press(36, "\r") && !editor.press(53, "\u{1b}"))
        elsewhere.removeFromSuperview()
        #expect(session.filterEdit != nil && editor.column.edit != nil)
        editor.window.makeFirstResponder(editor.canvas)
        #expect(try editor.press(53, "\u{1b}"), "and after that they are again")
        try await editor.close()
    }

    /// After a click on the canvas meant for the dialog, the field that was being typed in has the keyboard again.
    @Test func theDialogGetsTheKeyboardBack() async throws {
        let editor = try await Editor(), session = editor.session
        session.beginFilter(.gaussianBlur)
        try await editor.until { editor.column.edit?.holder?.hasKeyboard == true }
        editor.window.makeFirstResponder(editor.canvas)
        #expect(editor.column.edit?.holder?.hasKeyboard == false)
        FloatingPanelController.refocus(NSUserInterfaceItemIdentifier("filterPanel"))
        #expect(editor.column.edit?.holder?.hasKeyboard == true)
        session.cancelFilter()
        try await editor.close()
    }

    /// Tab goes round in the dialog, forward and back, and not on to the layers and the options bar.
    @Test func tabStaysInTheDialog() async throws {
        let editor = try await Editor(), session = editor.session
        session.selectTool(.brush)
        session.beginLevels()
        try await editor.until { editor.column.edit?.holder?.hasKeyboard == true }
        try await editor.rest()
        for flags in [[], .shift] as [NSEvent.ModifierFlags] {
            for step in 0..<8 {
                let tab = try editor.event(48, "\t", flags)
                if !editor.column.goesRound(tab) { editor.window.sendEvent(tab) }
                for _ in 0..<3 { editor.window.layoutIfNeeded(); try await Task.sleep(for: .milliseconds(5)) }
                #expect(editor.column.edit?.holder?.hasKeyboard == true, "Tab \(step + 1)")
            }
        }
        session.cancelLevels()
        try await editor.close()
    }

    /// The field that had the keyboard went with its page: the tools' keys work again without a click on the canvas.
    @Test func theCanvasHasTheKeyboardWhenNothingElseHas() async throws {
        let editor = try await Editor(), column = editor.column
        RetouchPanels.showPortrait(editor.workspace)
        try await editor.until { column.portrait?.holder != nil }
        try await editor.rest()
        let field = try #require(column.portrait.flatMap { Editor.field(in: $0.view) })
        #expect(editor.window.makeFirstResponder(field) && column.portrait?.holder?.hasKeyboard == true)
        column.showLayers()
        try await editor.until { editor.window.firstResponder === editor.canvas }
        try await editor.close()
    }

    /// A frame on the canvas has its own Escape and Return; and no crop is begun under a dialog, which couldn't be told from it.
    @Test func aTransformHasItsKeysUnderADialog() async throws {
        let editor = try await Editor(), session = editor.session
        session.addEffect(.shadow)
        try await editor.until { editor.column.edit?.holder != nil }
        try await editor.rest()
        editor.window.makeFirstResponder(editor.canvas)
        session.selectTool(.crop)
        #expect(session.tool != .crop && session.cropRect == nil && session.notice != nil)
        session.selectTool(.move)
        session.beginTransform()
        if session.transformEdit != nil {
            #expect(try !editor.press(53, "\u{1b}"))
            try await editor.rest()
            #expect(session.transformEdit == nil && session.effectsEditing != nil && editor.column.edit != nil)
        }
        session.finishEffectsEditing(commit: false)
        try await editor.close()
    }

    /// A layer's name is typed in the list: folded away under the portrait panel, it opens for it and folds again.
    @Test func theLayersUnfoldForAName() async throws {
        let editor = try await Editor(foldsLayers: true), session = editor.session
        RetouchPanels.showPortrait(editor.workspace)
        try await editor.until { editor.column.portrait?.holder != nil }
        try await editor.rest()
        func list(_ view: NSView) -> NSTableView? { view as? NSTableView ?? view.subviews.lazy.compactMap(list).first }
        #expect(editor.window.contentView.flatMap(list) == nil, "one line")
        session.renamingLayerID = session.activeLayerID
        try await editor.until { editor.window.firstResponder is NSText }
        #expect(editor.window.contentView.flatMap(list) != nil)
        session.renamingLayerID = nil
        try await editor.close()
    }

    private static let dialogs: [String: (EditorSession) async -> Void] = [
        "Gaussian Blur": { if $0.canBeginFilter(.gaussianBlur) { $0.beginFilter(.gaussianBlur) } },
        "Camera Raw": { if $0.canBeginFilter(.cameraRaw) { $0.beginFilter(.cameraRaw) } },
        "Levels": { if $0.canAdjustColors { $0.beginLevels() } },
        "Hue/Saturation": { if $0.canAdjustColors { $0.beginHueSaturation() } },
        "Color Range": { if $0.canSelectColorRange { await $0.beginColorRange() } },
        "Feather": { $0.promptSelectionAmount(.feather) },
        "Refine Edge": { if $0.canRefineEdge { $0.beginRefineEdge() } },
        "Remove Stray Hairs": { if $0.canRemoveStrayHairs { $0.beginRemoveStrayHairs() } },
        "Match Color": { if $0.canMatchColor { $0.beginMatchColor() } },
        "Frequency Separation": { $0.beginFrequencyPreview() },
        "Stroke": { $0.addEffect(.stroke) },
        "Curves layer": { if $0.canEditLayers { $0.addAdjustment(.curves) } }
    ]

    /// The column has room for one: a second dialog, whichever two they are, isn't begun over the first, whose OK and Cancel would
    /// be out of reach and hold up everything.
    @Test func aSecondDialogDoesntOpenOverTheFirst() async throws {
        for (first, open) in Self.dialogs {
            let session = try photo()
            session.selectAll()
            await open(session)
            func isOpen() -> [Bool] {
                [session.filterEdit != nil, session.levels != nil, session.hueSaturation != nil, session.colorRange != nil,
                 session.selectionAmountOperation != nil, session.panelEdit != nil, session.effectsEditing != nil, session.adjustmentEditingID != nil]
            }
            let before = isOpen()
            #expect(before.filter(\.self).count == 1 && session.openPanelTitle != nil, "\(first)")
            for (second, other) in Self.dialogs where second != first {
                await other(session)
                #expect(isOpen() == before, "\(second) over \(first)")
            }
            // As its row in the list or the Layer menu asks for it.
            if session.effectsEditing != nil, let id = session.activeLayerID {
                session.adjustmentEditingID = id
                await session.beginAdjustmentEditing(id)
                #expect(isOpen() == before, "an adjustment layer over \(first)")
            }
            session.notice = nil
            LiquifyWorkspace.openNew(on: session)
            #expect(session.notice != nil && !session.isLiquifyWorkspaceOpen, "Liquify's window over \(first)")
            session.cancelFilter(); session.cancelLevels(); session.cancelHueSaturation(); session.cancelColorRange()
            session.cancelPanelEdit(); session.finishEffectsEditing(commit: false)
        }
    }

    private func photo() throws -> EditorSession {
        let session = EditorSession()
        session.createDocument(width: 60, height: 40)
        let context = try BrushRaster.context(width: 60, height: 40, mask: false)
        context.setFillColor(CGColor(srgbRed: 0.7, green: 0.5, blue: 0.4, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 60, height: 40))
        let image = try #require(context.makeImage())
        session.insert(ImportedImage(image: image, thumbnail: image, name: "Photo"))
        return session
    }

    /// In a small window a column dragged wide leaves the photo and the tool's options as much.
    @Test func theColumnMakesWayInASmallWindow() {
        #expect(StudioColumn.width(480, in: 1440) == 480 && StudioColumn.width(200, in: 1440) == 340)
        #expect(StudioColumn.width(480, in: 800) == 380 && StudioColumn.width(350, in: 800) == 350)
        #expect(StudioColumn.width(480, in: 600) == 340)
    }

    @Test func theColumnsPagesKeepTheirPanels() async throws {
        let editor = try await Editor(), column = editor.column
        RetouchPanels.showPortrait(editor.workspace)
        try await editor.until { column.portrait?.holder != nil }
        let view = try #require(column.portrait?.view)
        // A dialog over it, then back; the layers, then back; another project in front: the very same panel each time.
        editor.session.beginFilter(.gaussianBlur)
        try await editor.until { column.edit?.holder != nil }
        #expect(column.shown?.id == column.edit?.id && view.window == nil)
        #expect(!RetouchPanels.isPortraitInWindow)
        RetouchPanels.showPortrait(editor.workspace)
        #expect(column.edit != nil && !RetouchPanels.isPortraitInWindow, "nothing leaves a dialog but its OK or Cancel")
        editor.session.cancelFilter()
        try await editor.until { column.edit == nil && view.window === editor.window }
        column.showLayers()
        try await editor.until { view.window == nil }
        RetouchPanels.showPortrait(editor.workspace)
        try await editor.until { view.window === editor.window }
        editor.workspace.newCanvas()
        try await editor.rest()
        try await editor.until { view.window === editor.window && column.portrait?.holder?.window === editor.window }
        #expect(column.portrait?.view === view && column.shown?.id == column.portrait?.id)
        try await editor.close()
    }

    /// Canvas Only is the photo by itself, until the portrait panel is asked for there: then the same panel is beside it, without
    /// the layers, and goes again when it's asked for once more.
    @Test func canvasOnlyShowsThePortraitPanelWhenAsked() async throws {
        let editor = try await Editor(), column = editor.column
        RetouchPanels.showPortrait(editor.workspace)
        try await editor.until { column.portrait?.holder != nil }
        let view = try #require(column.portrait?.view)
        editor.session.canvasOnly = true
        try await editor.until { view.window == nil && editor.canvas?.frame.width == editor.window.contentView?.frame.width }
        RetouchPanels.showPortrait(editor.workspace)
        try await editor.until { view.window === editor.window }
        RetouchPanels.showPortrait(editor.workspace)
        try await editor.until { view.window == nil }
        RetouchPanels.showPortrait(editor.workspace)
        try await editor.until { view.window === editor.window }
        #expect(column.portrait?.view === view && !RetouchPanels.isPortraitInWindow)
        func list(_ view: NSView) -> NSTableView? { view as? NSTableView ?? view.subviews.lazy.compactMap(list).first }
        #expect(editor.window.contentView.flatMap(list) == nil)
        editor.session.canvasOnly = false
        try await editor.until { editor.window.contentView.flatMap(list) != nil }
        #expect(column.portrait?.holder?.window === editor.window)
        editor.session.canvasOnly = true
        try await editor.until { view.window == nil }
        editor.session.canvasOnly = false
        try await editor.close()
    }

    /// One effect's dialog straight after another's, in the same place: Return and Escape are the second one's.
    @Test func aDialogInAnothersPlaceHasItsKeys() async throws {
        let editor = try await Editor(), session = editor.session
        session.addEffect(.stroke)
        try await editor.until { editor.column.edit?.holder != nil }
        try await editor.rest()
        let first = editor.column.edit?.id
        session.addEffect(.shadow)
        try await editor.until { editor.column.edit?.holder != nil && editor.column.edit?.id != first }
        try await editor.rest()
        #expect(session.effectsEditing?.kind == .shadow)
        #expect(try editor.press(53, "\u{1b}"))
        try await editor.until { editor.column.edit == nil }
        #expect(session.effectsEditing == nil)
        try await editor.close()
    }

    /// The Camera Raw page opens on the layer's picture, its mask selected or not, and says so when the layer is hidden.
    @Test func theCameraRawPageMeansThePicture() throws {
        let session = try photo()
        session.addMask()
        #expect(session.isMaskSelected)
        session.openCameraRaw()
        #expect(session.filterEdit?.kind == .cameraRaw && !session.isMaskSelected && session.notice == nil)
        session.cancelFilter()
        let id = try #require(session.activeLayerID)
        session.selectLayerTarget(id, mask: true)
        session.toggleLayerVisibility(id)
        session.openCameraRaw()
        #expect(session.filterEdit == nil && session.isMaskSelected && session.notice != nil)
    }

    /// In Canvas Only the column is there for a dialog alone, and goes with it.
    @Test func canvasOnlyShowsADialogBesideTheCanvas() async throws {
        let editor = try await Editor(), session = editor.session
        session.canvasOnly = true
        try await editor.rest()
        let whole = try #require(editor.canvas?.frame.width)
        #expect(whole == editor.window.contentView?.frame.width)
        session.beginLevels()
        try await editor.until { editor.column.edit?.holder != nil }
        try await editor.until { (editor.canvas?.frame.width ?? 0) < whole - StudioColumn.widths.lowerBound }
        #expect(NSApp.windows.allSatisfy { $0.identifier?.rawValue != "levelsPanel" })
        session.cancelLevels()
        try await editor.until { editor.canvas?.frame.width == whole }
        try await editor.close()
    }

    /// A project taken out of the window with a dialog open leaves none in the column, where it would hold up everything.
    @Test func aDialogGoesWithItsWindow() async throws {
        let editor = try await Editor()
        editor.session.beginFilter(.gaussianBlur)
        try await editor.until { editor.column.edit?.holder != nil }
        editor.window.contentView = nil
        try await editor.until { editor.column.edit == nil }
        try await editor.close()
    }

    /// How wide a panel comes out in the column at its narrowest: wider, and its right edge is cut off, OK and all.
    private func width(_ content: some View) -> CGFloat {
        NSHostingController(rootView: content.environment(\.isInColumn, true).roundedControls().toggleStyle(.studio))
            .sizeThatFits(in: NSSize(width: StudioColumn.widths.lowerBound, height: 4000)).width
    }

    @Test func everyFilterFitsTheColumn() async throws {
        let editor = try await Editor(), session = editor.session
        for kind in FilterKind.allCases where !kind.isAutomatic {
            session.beginFilter(kind)
            guard session.filterEdit != nil else { continue }
            #expect(width(FilterSheet(session: session)) <= StudioColumn.widths.lowerBound, "\(kind.rawValue)")
            session.cancelFilter()
        }
        try await editor.close()
    }

    @Test func everyOtherDialogFitsTheColumn() async throws {
        let editor = try await Editor(), session = editor.session, narrowest = StudioColumn.widths.lowerBound
        session.beginLevels()
        #expect(width(LevelsSheet(session: session)) <= narrowest, "Levels")
        session.cancelLevels()
        session.beginHueSaturation()
        #expect(width(HueSaturationSheet(session: session)) <= narrowest, "Hue/Saturation")
        session.cancelHueSaturation()
        for kind in LayerEffectKind.allCases {
            session.addEffect(kind)
            #expect(width(EffectsSheet(session: session, kind: kind)) <= narrowest, "\(kind.rawValue)")
            session.finishEffectsEditing(commit: false)
        }
        for page in PortraitPanelPage.allCases {
            #expect(width(PortraitRetouchPanel(workspace: editor.workspace, page: page)) <= narrowest, "Portrait, \(page.rawValue)")
        }
        #expect(width(ColorRangeSheet(session: session)) <= narrowest && width(SelectionAmountSheet(session: session, operation: .feather)) <= narrowest)
        try await editor.close()
    }
}
