import AppKit
import SwiftUI

private extension NSRect {
    var area: CGFloat { isNull ? 0 : width * height }
}

/// Where a panel opens the first time (or each time, for docked styles).
enum FloatingPanelPlacement: Sendable {
    /// Straddling the canvas's right edge, where the layers panel begins, centered on the canvas top to bottom, or the
    /// last position the user left the panel.
    case automatic
    /// The same, but clear of the panels up already: two that were left open come back together, and neither covers the other.
    case besideOthers
    /// On the canvas, against its right edge: clear of the column, for a panel whose own buttons open dialogs there.
    case besideColumn
    /// Over the middle of the document window: a panel to choose what to work on from. It goes under that window while it
    /// asks something, and under another in use, such as Settings: it would hide them.
    case centered
    /// Full height of the main document window, flush against its right edge.
    case dockedToMainWindowRight
}

/// A movable, non-modal panel for tool dialogs: it never dims the editor, opens over the canvas's right edge the
/// first time, so the picture's middle stays in view, and reopens wherever it was last left (for the app session).
/// A window close reports through `onClose` so callers can treat it as Cancel.
@MainActor
final class FloatingPanelController: NSObject, NSWindowDelegate {
    /// Where a panel was left, in screen coordinates: its top corner on the side it was moved toward, so a wider
    /// panel opening there grows away from that side of the screen rather than off it.
    private struct Position {
        let corner: NSPoint
        let right: Bool
    }
    /// A panel whose size is the person's to set: no smaller than `least`, `opening` to begin with, then as it was left, kept
    /// between launches under `key`.
    struct Sizing {
        let least: NSSize, opening: NSSize
        let key: String
        /// The size it opens at, with `room` for it on the screen: it may have been left on a larger one.
        static func size(_ sizing: Self, stored: String?, in room: NSSize?) -> NSSize {
            let size = stored.map(NSSizeFromString) ?? sizing.opening, isSize = size.width > 0 && size.height > 0
            let wanted = isSize ? size : sizing.opening, room = room ?? wanted
            return NSSize(width: max(sizing.least.width, min(wanted.width, room.width)), height: max(sizing.least.height, min(wanted.height, room.height)))
        }
    }
    private var sizing: Sizing?
    /// Per panel, or per group of panels that share one (`sharing`), so a panel reopens where it was left.
    private static var positions: [String: Position] = [:]
    let identifier: NSUserInterfaceItemIdentifier
    private let name: String
    /// The key its position is remembered under: its own name, or a group's.
    private let positionKey: String
    var onClose: (() -> Void)?
    /// The person has made it larger or smaller.
    var onResize: (() -> Void)?
    private var panel: NSPanel?
    private var dismissing = false
    private var placement: FloatingPanelPlacement = .automatic
    private var frameObservers: [NSObjectProtocol] = []
    /// The document window a docked panel is copied from. Kept so a move still tracks that window
    /// after the panel itself has become key.
    private weak var dockedWindow: NSWindow?

    /// Panels given the same `sharing` open where any of them was last left: the edit dialogs, used one after another,
    /// all go where the person moved the last one.
    init(name: String, sharing: String? = nil) {
        self.name = name
        positionKey = sharing ?? name
        identifier = NSUserInterfaceItemIdentifier(name)
    }

    /// `showsCloseButton` for a panel with no Cancel or Done of its own to close it by, such as the Retouch menu's.
    /// `sizing` for one that can be made larger. `column` for a dialog that goes in the window's right column, where it covers
    /// none of the photo; without a column to go in it opens as the others do.
    func show(title: String, content: some View, placement: FloatingPanelPlacement = .automatic, showsCloseButton: Bool = false, sizing: Sizing? = nil,
              column: Bool = false) {
        if column, StudioColumn.shared.open(identifier, title: title, content: content) { return }
        self.placement = placement
        self.sizing = sizing
        let panel = self.panel ?? makePanel()
        let wasVisible = panel.isVisible
        let topLeft = NSPoint(x: panel.frame.minX, y: panel.frame.maxY)
        // A hosting *view* sized once, not a controller with `.preferredContentSize`:
        // that option makes AppKit measure the SwiftUI view during its constraint pass,
        // and SwiftUI's measurement invalidates layout re-entrantly, which AppKit treats
        // as a fatal exception.
        let host = NSHostingView(rootView: AnyView(content.roundedControls().panelSurface()
            .toggleStyle(.studio).panelTitle(title)))
        // Docked panels fill the window we size. An intrinsic SwiftUI height of zero (a scroll view
        // waiting for a proposed height) must not collapse the content.
        if placement == .dockedToMainWindowRight || sizing != nil {
            host.sizingOptions = []
            host.autoresizingMask = [.width, .height]
        }
        panel.contentView = host
        PanelTitleBar.install(in: panel, title: title, showsCloseButton: showsCloseButton)
        if placement == .dockedToMainWindowRight {
            applyDockedFrame(panel: panel)
            installFrameObserver(for: panel)
        } else {
            removeFrameObserver()
            // The content reaches up under the title bar, so the panel is that much taller than it.
            var size = host.fittingSize
            if let sizing {
                panel.styleMask.insert(.resizable)
                panel.contentMinSize = NSSize(width: sizing.least.width, height: sizing.least.height + PanelTitleBar.standardHeight)
                let there = wasVisible ? panel.screen : Self.positions[positionKey].flatMap { left in NSScreen.screens.first { $0.frame.insetBy(dx: -1, dy: -1).contains(left.corner) } }
                let room = (there ?? documentWindow()?.screen ?? NSScreen.main)?.visibleFrame.size
                size = Sizing.size(sizing, stored: UserDefaults.standard.string(forKey: sizing.key),
                                   in: room.map { NSSize(width: $0.width, height: $0.height - PanelTitleBar.standardHeight) })
            }
            if size.width > 0, size.height > 0 {
                panel.setContentSize(NSSize(width: size.width, height: size.height + PanelTitleBar.standardHeight))
            }
            if wasVisible {
                panel.setFrameTopLeftPoint(topLeft) // Content changes must not shift the panel.
            } else if let saved = Self.positions[positionKey] {
                let size = panel.frame.size
                panel.setFrameOrigin(Self.onScreen(NSRect(x: saved.right ? saved.corner.x - size.width : saved.corner.x,
                                                          y: saved.corner.y - size.height, width: size.width, height: size.height)))
            } else if let canvas = documentWindow().flatMap(Self.canvasRect) {
                let size = panel.frame.size
                var frame = NSRect(x: canvas.maxX - (placement == .besideColumn ? size.width + 12 : size.width / 2), y: canvas.midY - size.height / 2, width: size.width, height: size.height)
                if placement == .centered, let window = documentWindow()?.frame { frame.origin.x = window.midX - size.width / 2 }
                if placement == .besideOthers {
                    frame = Self.beside(NSApp.windows.filter { $0 !== panel && $0.isVisible && $0 is NSPanel }.map(\.frame), frame)
                }
                panel.setFrameOrigin(Self.onScreen(frame))
            } else {
                panel.center()
            }
        }
        panel.makeKeyAndOrderFront(nil)
        remember(panel)
        if placement == .centered { watchWindows() }
    }

    /// Shows the panel once more as it was left: the page it was on, and what is under way in it. False when it hasn't been made yet.
    func reopen() -> Bool {
        guard let panel else { return false }
        panel.setFrameOrigin(Self.onScreen(panel.frame))
        panel.makeKeyAndOrderFront(nil)
        return true
    }

    /// Makes one that can be larger hold `size` at least, growing down from its top left corner and no farther than its screen.
    func grow(to size: NSSize) {
        guard let panel, panel.isVisible, sizing != nil else { return }
        let old = panel.frame, height = size.height + PanelTitleBar.standardHeight, visible = panel.screen?.visibleFrame.size ?? old.size
        let made = NSSize(width: min(max(old.width, size.width), max(old.width, visible.width)), height: min(max(old.height, height), max(old.height, visible.height)))
        guard made != old.size else { return }
        let frame = NSRect(x: old.minX, y: old.maxY - made.height, width: made.width, height: made.height)
        panel.setFrame(NSRect(origin: Self.onScreen(frame), size: made), display: true, animate: false)
        keepSize(panel)
    }
    private func keepSize(_ panel: NSWindow) {
        guard let sizing else { return }
        UserDefaults.standard.set(NSStringFromSize(NSSize(width: panel.frame.width, height: panel.frame.height - PanelTitleBar.standardHeight)), forKey: sizing.key)
    }
    func windowDidEndLiveResize(_ notification: Notification) {
        guard let panel else { return }
        remember(panel)
        keepSize(panel)
        onResize?()
    }

    /// Hides the panel without reporting a close.
    func close() {
        StudioColumn.shared.close(identifier)
        guard let panel else { return }
        // Hidden while another app is in front, it would be back with this one.
        guard panel.isVisible else { removeWindowObservers(); panel.orderOut(nil); return }
        remember(panel)
        removeFrameObserver()
        removeWindowObservers()
        dismissing = true
        panel.orderOut(nil)
        dismissing = false
        // Its contents go with it: the next filter is in the column, and Camera Raw's sheet would follow that one unseen.
        if placement == .dockedToMainWindowRight { panel.contentView = NSView() }
    }

    var isVisible: Bool { panel?.isVisible == true }
    var isKey: Bool { panel?.isKeyWindow == true }

    func bringToFront() { panel?.makeKeyAndOrderFront(nil) }

    private func makePanel() -> NSPanel {
        let panel = NSPanel(contentRect: .zero, styleMask: [.titled, .closable], backing: .buffered, defer: false)
        panel.identifier = identifier
        panel.isFloatingPanel = true
        panel.hidesOnDeactivate = true
        panel.isReleasedWhenClosed = false
        panel.delegate = self
        self.panel = panel
        return panel
    }

    /// A docked frame is copied from the document window. Remembering it would put the next
    /// Gaussian Blur, and every other filter that shares this panel, on that right edge.
    private func remember(_ panel: NSWindow) {
        guard placement != .dockedToMainWindowRight else { return }
        let frame = panel.frame
        let right = frame.midX > (panel.screen ?? NSScreen.main)?.visibleFrame.midX ?? frame.midX
        Self.positions[positionKey] = Position(corner: NSPoint(x: right ? frame.maxX : frame.minX, y: frame.maxY), right: right)
    }

    /// `frame`'s origin moved as little as needed for it to sit wholly on the screen it's mostly on, or its top left corner.
    private static func onScreen(_ frame: NSRect) -> NSPoint {
        let screen = NSScreen.screens.max { $0.visibleFrame.intersection(frame).area < $1.visibleFrame.intersection(frame).area }
        guard let visible = screen?.visibleFrame ?? NSScreen.main?.visibleFrame else { return frame.origin }
        return NSPoint(x: max(min(frame.minX, visible.maxX - frame.width), visible.minX),
                       y: min(max(frame.minY, visible.minY), visible.maxY - frame.height))
    }

    /// `frame` moved left past every one of `others` it would lie on.
    static func beside(_ others: [NSRect], _ frame: NSRect) -> NSRect {
        var frame = frame
        for other in others.sorted(by: { $0.minX > $1.minX }) where other.intersects(frame) { frame.origin.x = other.minX - frame.width - 12 }
        return frame
    }

    /// Screen-space frame of the editor's canvas area, falling back to the window's.
    static func canvasRect(in window: NSWindow) -> NSRect? {
        guard window.contentView != nil else { return nil }
        guard let canvas = canvas(in: window) else { return window.frame }
        return window.convertToScreen(canvas.convert(canvas.bounds, to: nil))
    }

    /// The editor's canvas in `window`.
    static func canvas(in window: NSWindow) -> CanvasView? {
        func find(_ view: NSView) -> CanvasView? {
            if let canvas = view as? CanvasView { return canvas }
            for child in view.subviews { if let canvas = find(child) { return canvas } }
            return nil
        }
        return window.contentView.flatMap(find)
    }

    func windowDidMove(_ notification: Notification) {
        guard let panel, panel.isVisible else { return }
        if placement != .dockedToMainWindowRight { remember(panel) }
    }

    /// Camera Raw's three grading wheels are the widest thing a docked panel holds; their own
    /// sliders are narrowed to fit this rather than the panel being widened to fit them.
    static let dockedWidth: CGFloat = 440

    private func applyDockedFrame(panel: NSPanel) {
        guard let window = dockedWindow ?? documentWindow() else {
            panel.center()
            return
        }
        let width = Self.dockedWidth
        let frame = window.frame
        let panelFrame = NSRect(x: frame.maxX - width, y: frame.minY, width: width, height: frame.height)
        panel.setFrame(panelFrame, display: true)
    }

    /// The document window, never the panel itself. A docked panel is key while it is open, and
    /// neither main nor key is set while the app is in the background — so fall back to the
    /// frontmost ordinary window rather than centering the panel somewhere unrelated.
    private func documentWindow() -> NSWindow? {
        if let candidate = NSApp.mainWindow ?? NSApp.keyWindow, candidate !== panel { return candidate }
        return NSApp.windows.first { $0 !== panel && $0.isVisible && !($0 is NSPanel) }
    }

    private func installFrameObserver(for panel: NSPanel) {
        removeFrameObserver()
        guard let window = documentWindow() else { return }
        dockedWindow = window
        let follow: @Sendable (Notification) -> Void = { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, let panel = self.panel, panel.isVisible, self.placement == .dockedToMainWindowRight else { return }
                self.applyDockedFrame(panel: panel)
            }
        }
        for name in [NSWindow.didResizeNotification, NSWindow.didMoveNotification] {
            frameObservers.append(NotificationCenter.default.addObserver(forName: name, object: window, queue: .main, using: follow))
        }
    }

    private func removeFrameObserver() {
        for observer in frameObservers { NotificationCenter.default.removeObserver(observer) }
        frameObservers.removeAll()
        dockedWindow = nil
    }

    private var windowObservers: [NSObjectProtocol] = []
    private func watchWindows() {
        removeWindowObservers()
        // One question may follow another, as Save's panel does "Save changes?": the panel isn't to come up between them. And
        // one may have come while another app was in front and the panel hidden.
        for (name, delay) in [(NSWindow.willBeginSheetNotification, 0), (NSWindow.didEndSheetNotification, 250), (NSWindow.didBecomeKeyNotification, 250),
                              (NSApplication.didBecomeActiveNotification, 50)] {
            windowObservers.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in
                    self?.giveWay(comesBack: false)
                    try? await Task.sleep(for: .milliseconds(delay))
                    self?.giveWay()
                }
            })
        }
        giveWay()
    }
    private func removeWindowObservers() {
        for observer in windowObservers { NotificationCenter.default.removeObserver(observer) }
        windowObservers.removeAll()
        panel?.isFloatingPanel = true
    }
    private func giveWay(comesBack: Bool = true) {
        guard let panel, !windowObservers.isEmpty else { return }
        let windows = NSApp.windows.filter { $0 !== panel }
        let other = windows.first { !($0 is NSPanel) && $0.attachedSheet != nil }
            // The other panels float too, and come to the front on their own.
            ?? windows.first { $0.isKeyWindow && $0.level == .normal && $0.sheetParent == nil && $0.identifier?.rawValue.hasPrefix("editor") != true }
        guard other != nil || comesBack && !panel.isFloatingPanel else { return }
        panel.isFloatingPanel = other == nil
        guard panel.isVisible else { return }
        if let other { panel.order(.below, relativeTo: other.windowNumber) } else { panel.orderFront(nil) }
    }

    func windowWillClose(_ notification: Notification) {
        removeWindowObservers()
        if let panel { remember(panel) }
        if !dismissing { onClose?() }
    }

    /// Returns keyboard focus to a panel, e.g. after a click on the canvas.
    static func refocus(_ identifier: NSUserInterfaceItemIdentifier) {
        if StudioColumn.shared.refocus(identifier) { return }
        NSApp.windows.first { $0.identifier == identifier && $0.isVisible }?.makeKey()
    }
}
