import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// The Film Simulation window.
@MainActor
enum FilmLab {
    private static var controller: FilmLabWindowController?
    /// What the window was left at, for the next time it opens while the app runs.
    private static var remembered = FilmSettings()

    /// Opens the window on `session`'s active layer, or brings it forward.
    static func show(_ session: EditorSession) {
        if let controller {
            controller.model.show(document(for: session))
            controller.window.makeKeyAndOrderFront(nil)
            return
        }
        let model = FilmLabModel(renderer: FilmRenderer(), document: document(for: session), settings: remembered)
        model.refresh()
        let controller = FilmLabWindowController(model: model) { settings in
            remembered = settings
            self.controller = nil
        }
        self.controller = controller
        controller.window.makeKeyAndOrderFront(nil)
    }

    /// `session` as the window sees it. Held weakly: a closed project is nothing to work on, not one kept open.
    static func document(for session: EditorSession) -> FilmLabDocument {
        FilmLabDocument(
            layerSource: { [weak session] in session?.filmLayerSource() },
            activeLayerID: { [weak session] in session?.activeLayerID },
            pixels: { [weak session] id in session?.document?.layers.first { $0.id == id }?.asset?.image },
            add: { [weak session] image, name, source in
                guard let session else { throw FilmError(message: String(localized: "The project has been closed.")) }
                try session.addFilmLayer(image, named: name, from: source)
            })
    }
}

/// The window and what closes with it.
@MainActor
private final class FilmLabWindowController: NSObject, NSWindowDelegate {
    let model: FilmLabModel
    let window: FilmLabWindow
    private let closed: (FilmSettings) -> Void

    init(model: FilmLabModel, closed: @escaping (FilmSettings) -> Void) {
        self.model = model
        self.closed = closed
        window = FilmLabWindow(contentRect: NSRect(x: 0, y: 0, width: 1140, height: 760),
                               styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        super.init()
        window.identifier = NSUserInterfaceItemIdentifier("filmLab")
        window.title = String(localized: "Film Simulation")
        window.isReleasedWhenClosed = false
        window.isRestorable = false
        window.tabbingMode = .disallowed
        window.delegate = self
        let view = FilmLabView(model: model) { [weak self] in self?.chooseRAW() }
        // A hosting view that leaves the window's size alone (see `FloatingPanelController`).
        let host = NSHostingView(rootView: view.roundedControls().panelSurface().toggleStyle(.checkbox))
        host.sizingOptions = []
        window.contentView = host
        window.contentMinSize = NSSize(width: 860, height: 520)
        window.center()
        window.setFrameAutosaveName("filmLab")
    }

    private func chooseRAW() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.rawImage]
        panel.beginSheetModal(for: window) { [weak self] response in
            guard response == .OK, let url = panel.url else { return }
            self?.model.openRAW(url)
        }
    }

    /// Back from the project: what was done there to the source layer shows here.
    func windowDidBecomeKey(_ notification: Notification) { model.refresh() }

    func windowWillClose(_ notification: Notification) {
        model.close()
        closed(model.settings)
    }
}

/// ⌘W closes this window: the app's Close Project would otherwise take it for the project's.
private final class FilmLabWindow: NSWindow {
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if event.modifierFlags.intersection([.command, .control, .option, .shift]) == .command,
           event.charactersIgnoringModifiers?.lowercased() == "w" {
            performClose(nil)
            return true
        }
        return super.performKeyEquivalent(with: event)
    }
}
