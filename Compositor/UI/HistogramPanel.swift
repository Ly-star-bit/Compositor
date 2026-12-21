import AppKit
import SwiftUI

/// The View menu's histogram panel: the whole picture's tones, there for as long as it is open, apart from the
/// filter dialogs' own histograms.
@MainActor enum HistogramPanels {
    private static let controller = FloatingPanelController(name: "Histogram")
    /// Whether the panel is open, kept between launches: it is a view to leave on, as the Navigator is.
    static let visibleKey = "histogram.visible"
    /// The app is quitting, and every window is being closed on the way out.
    static var isTerminating = false

    static var isVisible: Bool { UserDefaults.standard.bool(forKey: visibleKey) }

    /// A close button: the panel has no Cancel or Done to close it by, as the edit dialogs do.
    static func show(_ workspace: ProjectWorkspace) {
        // Not while the app is quitting: its windows are closed on the way out, which is not the person closing this.
        controller.onClose = { if !isTerminating { UserDefaults.standard.set(false, forKey: visibleKey) } }
        controller.show(title: String(localized: "Histogram"), content: HistogramPanelView(workspace: workspace), showsCloseButton: true)
        UserDefaults.standard.set(true, forKey: visibleKey)
    }

    static func hide() {
        UserDefaults.standard.set(false, forKey: visibleKey)
        controller.close()
    }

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
    @State private var scope: CameraRawScope?
    @State private var measuring: Task<Void, Never>?
    /// Which scope the panel shows, kept between launches with the panel itself.
    @AppStorage("histogram.scope") private var modeRaw = CameraRawScopeMode.histogram.rawValue
    @Environment(\.colorScheme) private var colorScheme
    private var palette: ToneGraph.Palette { ToneGraph.Palette(light: colorScheme == .light) }
    private var session: EditorSession { workspace.current.session }
    /// The pixels drawn in place of a layer's own, by identity: a movie's current frame and a shape's color being
    /// chosen. Neither is in the document, so neither leaves a revision behind.
    private var previewedImages: [ObjectIdentifier] {
        [session.moviePreview?.frame.image, session.shapeColorPreview?.image].compactMap { $0.map(ObjectIdentifier.init) }
    }
    private var mode: CameraRawScopeMode { CameraRawScopeMode(rawValue: modeRaw) ?? .histogram }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            graph.frame(height: 110).toneGraphWell(palette)
            clipping
            if let info = session.exposureInfo { exposure(info) }
        }
        .padding(16)
        .frame(width: 340)
        .onAppear { measure(after: .zero) }
        // A stroke or a dragged slider changes the picture many times a second.
        .onChange(of: session.brushRevision) { _, _ in measure(after: .milliseconds(400)) }
        // So does an edit that leaves no stroke behind: an opacity, a blend mode, a layer shown or hidden, Undo.
        .onChange(of: session.history.currentRevision) { _, _ in measure(after: .milliseconds(400)) }
        // And one being tried before it is committed: the opacity slider, and the blend menu's preview.
        .onChange(of: session.activeLayer?.opacity) { _, _ in measure(after: .milliseconds(400)) }
        .onChange(of: session.blendPreview?.mode) { _, _ in measure(after: .milliseconds(400)) }
        // And what the canvas draws that leaves nothing in the history: an effect panel's sliders, the frame a movie
        // is showing, a shape's color being chosen, and the layers held back while a photo is compared.
        .onChange(of: session.editingEffects) { _, _ in measure(after: .milliseconds(400)) }
        .onChange(of: session.document?.compareHidden) { _, _ in measure(after: .milliseconds(400)) }
        .onChange(of: previewedImages) { _, _ in measure(after: .milliseconds(400)) }
        .onChange(of: workspace.selectedID) { _, _ in scope = nil; measure(after: .zero) }
        .onDisappear { measuring?.cancel() }
    }

    private var graph: some View {
        Canvas { context, size in
            switch mode {
            case .histogram:
                // Five zones, as Camera Raw's: blacks, shadows, exposure, highlights, whites.
                ToneGraph.grid(context, in: CGRect(origin: .zero, size: size), columns: 5, rows: 1, color: palette.grid)
                guard let scope, scope.peak > 0 else { return }
                let plot = CGRect(x: 0, y: 2, width: size.width, height: size.height - 2)
                // The tones of a small copy fall in clumps, which a larger sample does not even out: the line is evened
                // twice here, so the panel reads the picture's shape rather than each bin's own count.
                ToneGraph.rgbLines(context, red: ToneGraph.smoothed(ToneGraph.smoothed(scope.red)),
                                   green: ToneGraph.smoothed(ToneGraph.smoothed(scope.green)),
                                   blue: ToneGraph.smoothed(ToneGraph.smoothed(scope.blue)), peak: scope.peak, in: plot, palette: palette)
            case .vectorscope:
                ToneGraph.vectorscope(context, in: size, scope: scope, palette: palette)
            }
        }
        .accessibilityLabel(mode == .histogram ? "RGB histogram" : "Vectorscope")
        .help(mode == .histogram
              ? "Tones of the whole picture, from black on the left to white on the right."
              : "Hue around the wheel, saturation outward from the center.")
        .contextMenu {
            Toggle("Histogram", isOn: scopeBinding(.histogram))
            Toggle("Vectorscope", isOn: scopeBinding(.vectorscope))
        }
    }

    /// The menu's two items, each ticked while it is the scope shown.
    private func scopeBinding(_ wanted: CameraRawScopeMode) -> Binding<Bool> {
        Binding(get: { mode == wanted }, set: { if $0 { modeRaw = wanted.rawValue } })
    }

    /// How much of the picture is cut off at each end, as Capture One prints it under its histogram, and the menu
    /// that switches the scope.
    private var clipping: some View {
        HStack(spacing: 6) {
            clipped(shadows: true, share: scope?.shadowClipping ?? 0)
            Spacer(minLength: 0)
            clipped(shadows: false, share: scope?.highlightClipping ?? 0)
            Menu {
                Toggle("Histogram", isOn: scopeBinding(.histogram))
                Toggle("Vectorscope", isOn: scopeBinding(.vectorscope))
            } label: {
                Image(systemName: "ellipsis")
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .accessibilityLabel("Scope options")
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
        .help(shadows ? "How much of the picture reaches black in a channel: the highest of the three channels' shares, each pixel counted by its opacity."
              : "How much of the picture reaches white in a channel: the highest of the three channels' shares, each pixel counted by its opacity.")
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

    /// Measures the picture once the canvas has been still for a moment: a stroke or a dragged slider changes the
    /// histogram many times a second, and each measure draws the whole composite.
    private func measure(after delay: Duration) {
        measuring?.cancel()
        measuring = Task { @MainActor in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled else { return }
            // The whole picture as the canvas shows it: a Camera Raw dialog's preview is drawn with it, like any
            // other preview, rather than that one layer's graded pixels standing in for the picture.
            scope = session.documentScope()
        }
    }
}
