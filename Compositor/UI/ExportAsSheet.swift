import SwiftUI
import UniformTypeIdentifiers

/// File › Export As…: the flattened canvas, or frame timelines driving it, sized and previewed as written.
struct ExportAsSheet: View {
    let raster: ExportRaster
    /// The same flattened at 16 bits a channel, when the document has a 16-bit layer to keep.
    let deepRaster: ExportRaster?
    /// The same flattened in half floats, when the document has an HDR layer: what an EXR is written from, the only
    /// format offered that keeps light brighter than white. Without one, EXR isn't offered.
    let hdrRaster: ExportRaster?
    /// The document's layers, which Channel Pack and GIF read; without it, neither is offered.
    let snapshot: ProjectSnapshot?
    private var formats: [ExportFormat] {
        ExportFormat.allCases.filter { ($0 != .exr || hdrRaster != nil) && ($0 != .heic || ImageExporter.writesHEIC) && (($0 != .channelPack && $0 != .gif && $0 != .psd) || snapshot != nil) }
    }
    let session: EditorSession
    /// The presets, and what was exported last, which the dialog starts from.
    let choices: ExportChoices
    /// The name the files take, before a suffix and the extension.
    let stem: String
    let finish: (ExportRequest?) -> Void
    /// The settings shown: their own file, and what a new preset is made of.
    @State private var export: ExportSettings
    /// What is ticked for export: the settings themselves, and presets.
    @State private var includesSettings: Bool
    @State private var ticked: Set<UUID>
    /// The preset whose settings were put in last.
    @State private var selectedPreset: UUID?
    @State private var folder: ExportFolder?
    private var format: ExportFormat { export.format }
    private var width: Int { export.size.pixels(width: raster.image.width, height: raster.image.height).width }
    private var height: Int { export.size.pixels(width: raster.image.width, height: raster.image.height).height }
    /// Channel Pack's red, green, blue and alpha, in that order.
    @State private var channels: [ChannelPack.Source]
    /// Each document's last Channel Pack choices, while the app is open.
    @MainActor private static var channelChoices: [UUID: [ChannelPack.Source]] = [:]

    init(raster: ExportRaster, deepRaster: ExportRaster? = nil, hdrRaster: ExportRaster? = nil, snapshot: ProjectSnapshot? = nil,
         session: EditorSession, choices: ExportChoices, format: ExportFormat, stem: String, finish: @escaping (ExportRequest?) -> Void) {
        self.raster = raster
        self.snapshot = snapshot
        self.deepRaster = deepRaster
        self.hdrRaster = hdrRaster
        let layers = snapshot?.manifest.layers ?? []
        let remembered = snapshot.flatMap { Self.channelChoices[$0.manifest.documentID] }?
            .filter { if case .layer(let id) = $0 { layers.contains { $0.id == id } } else { true } }
        _channels = State(initialValue: remembered?.count == 4 ? remembered!
                          : ChannelPack.Channel.allCases.map { ChannelPack.defaultSource(for: $0, in: layers) })
        self.session = session
        self.choices = choices
        self.stem = stem
        self.finish = finish
        let unavailable = (format == .exr && hdrRaster == nil) || ((format == .channelPack || format == .psd) && snapshot == nil)
        let last = choices.last
        var settings = ExportSettings(format: unavailable ? .png : format, quality: choices.quality,
                                      size: last?.settings.size ?? ExportSize(), suffix: last?.settings.suffix ?? "")
        settings.watermark = last?.settings.watermark ?? ExportWatermark()
        settings.limit = last?.settings.limit ?? ExportFileLimit()
        _export = State(initialValue: settings)
        let presets = Set(last?.presets ?? []).intersection(choices.presets.map(\.id))
        _ticked = State(initialValue: presets)
        _includesSettings = State(initialValue: last?.includesSettings != false || presets.isEmpty)
        _folder = State(initialValue: last?.folder)
    }

    /// What's written depends on these; a change makes a new preview.
    struct Settings: Equatable {
        var export: ExportSettings
        var width: Int
        var height: Int
        var format: ExportFormat { export.format }
        /// In this CMYK profile's inks, for print (JPEG, TIFF and PDF); nil for RGB.
        var cmyk: CMYKProfile?
        /// Channel Pack's sources; empty for the other formats.
        var channels: [ChannelPack.Source] = []
    }
    struct Encoded {
        let id = UUID()
        let settings: Settings
        let data: Data
        let preview: CGImage
        var durations: [TimeInterval] = []
        /// The quality and the size a limit on the file's size came to, and whether the file is over it all the same.
        var limited: ExportedFile?
        var pixels: (width: Int, height: Int) { limited.map { ($0.width, $0.height) } ?? (settings.width, settings.height) }
    }
    private var settings: Settings {
        // The suffix is only the file's name.
        var export = export
        export.suffix = ""
        export.sixteenBit = export.writesSixteenBits && deepRaster != nil
        export.keepsAdjustments = export.keepsAdjustments || format != .psd
        return Settings(export: export, width: width, height: height,
                        cmyk: cmyk && takesCMYK ? profile : nil, channels: format == .channelPack ? channels : [])
    }
    private var hasPhotoshopAdjustments: Bool {
        snapshot?.manifest.layers.contains { $0.adjustment.flatMap(PSDAdjustments.block) != nil } == true
    }
    private var takesCMYK: Bool { format.takesCMYK }
    /// CMYK for print: off each time, as most exports are for screens.
    private var cmyk: Bool { export.cmyk }
    /// The CMYK profile, as View › CMYK › Profile sets it.
    private var profile: CMYKProfile? { session.proofProfile ?? CMYK.chosen }
    @State private var result: Encoded?
    @State private var error: String?
    @State private var gifProgress: (completed: Int, total: Int)?
    @State private var gifPreviewImage: CGImage?
    @State private var gifPreviewIndex = 0
    @State private var isGIFPreviewPlaying = true
    private var isReady: Bool { result?.settings == settings && error == nil }
    /// The preview's zoom, 1 being 100%; nil fits the whole image.
    @State private var zoom: Double?
    @Environment(\.displayScale) private var displayScale
    private var shownZoom: Double {
        zoom ?? JPEGPreview.fitZoom(width: shownPixels.width, height: shownPixels.height, in: JPEGPreview.frame, displayScale: displayScale)
    }

    /// The file's own pixels, which a limit on its size may have made fewer.
    private var shownPixels: (width: Int, height: Int) { isReady ? result?.pixels ?? (width, height) : (width, height) }

    /// What the button exports, and what the next dialog starts from.
    private var choice: LastExport {
        LastExport(settings: export, includesSettings: includesSettings, presets: choices.presets.map(\.id).filter(ticked.contains), folder: folder)
    }
    private var outputs: [ExportSettings] { choices.outputs(of: choice) }

    var body: some View {
        HStack(alignment: .top, spacing: 0) {
            ExportPresetList(choices: choices, export: $export, includesSettings: $includesSettings, ticked: $ticked,
                             selected: $selectedPreset, folder: $folder, writesSeveral: outputs.count > 1)
                .frame(width: 250).frame(maxHeight: .infinity, alignment: .top)
            Divider()
            sheet
        }
        .fixedSize(horizontal: false, vertical: true)
        .font(PanelText.row).textFieldStyle(.compositor).roundedControls().panelSurface()
        // Changing a setting is meant to be exported; putting a preset's in is only looking at it.
        .onChange(of: export) { _, new in
            if !choices.presets.contains(where: { $0.id == selectedPreset && $0.settings == new }) { includesSettings = true }
        }
    }
    @ViewBuilder private var sheet: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 8) {
                Text("Export As").font(PanelText.heading)
                Spacer()
                if format == .gif, let result, result.durations.count > 1 {
                    Button {
                        if !isGIFPreviewPlaying, gifPreviewIndex == result.durations.count - 1, !export.gif.loopsForever {
                            gifPreviewIndex = 0
                            gifPreviewImage = result.preview
                        }
                        isGIFPreviewPlaying.toggle()
                    } label: { Image(systemName: isGIFPreviewPlaying ? "pause.fill" : "play.fill").foregroundStyle(.white) }
                        .disabled(!isReady)
                        .help(isGIFPreviewPlaying ? "Pause the animation preview." : "Play the animation preview.")
                        .accessibilityLabel(isGIFPreviewPlaying ? "Pause animation preview" : "Play animation preview")
                }
                Button("Fit") { zoom = nil }.disabled(zoom == nil)
                    .help("Show the whole image (⌘0)")
                Button { zoomBy(1) } label: { Image(systemName: "plus.magnifyingglass") }
                    .disabled(JPEGPreview.step(from: shownZoom, in: 1) == nil)
                    .help("Zoom in (⌘+), now \(percent). At 100% each pixel of the export is one pixel of the screen")
                Button { zoomBy(-1) } label: { Image(systemName: "minus.magnifyingglass") }
                    .disabled(JPEGPreview.step(from: shownZoom, in: -1) == nil)
                    .help("Zoom out (⌘−), now \(percent)")
            }
            .padding(.bottom, -8)
            ZStack {
                CompositorAppearance.gray(dark: 0.12, light: Studio.tableWhite.light)
                if let result {
                    JPEGPreview(image: result.settings.format == .gif ? gifPreviewImage ?? result.preview : result.preview,
                                pixelWidth: result.pixels.width, pixelHeight: result.pixels.height, zoom: $zoom)
                }
                if !isReady && error == nil {
                    ProgressView().padding().background(.regularMaterial, in: RoundedRectangle(cornerRadius: PanelCorner.control, style: .continuous))
                }
            }.frame(width: JPEGPreview.frame.width, height: JPEGPreview.frame.height).clipped()
                .help("Enabled masks apply here, as on the canvas. Drag or scroll to move around; double-click switches between Fit and 100%.")
            Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 12, verticalSpacing: 6) {
                GridRow {
                    Text("Format").rowLabel().frame(minHeight: 25)
                    // The everyday formats side by side, JPEG first; the rest (PDF, and EXR with an HDR layer) in a menu beside them,
                    // which takes the chosen one's name.
                    HStack(spacing: 12) {
                        CompositorSegmentedPicker("Format", selection: $export.format,
                                                 options: [ExportFormat.jpeg, .png]) {
                            Text($0.title)
                        }.fixedSize()
                        moreFormats
                    }
                }
                // A Photoshop file keeps every layer as it is, at the document's size.
                if format != .psd {
                GridRow {
                    Text("Size").rowLabel().frame(minHeight: 25)
                    HStack(spacing: 6) {
                        sizeMenu
                        if export.size.rule != .full {
                            TextField("", value: sizeValue, format: SizeFormat(decimals: 0))
                                .frame(width: 72)
                                .arrowSteps(value: { export.size.value }, change: { sizeValue.wrappedValue = $0 })
                                .accessibilityLabel(export.size.rule.title)
                                .unitSuffix(export.size.rule == .percent ? "%" : "px")
                        }
                        Text("\(String(width)) × \(String(height)) px").foregroundStyle(.secondary).monospacedDigit().padding(.leading, 6)
                            .help("The size of the file, keeping the picture’s proportions")
                        if export.size.rule != .full {
                            Toggle("Allow enlarging", isOn: $export.size.enlarges).toggleStyle(.studio).padding(.leading, 6)
                                .help("Off, a picture smaller than this goes out at its own size")
                        }
                    }
                }
                }
                if format == .psd, hasPhotoshopAdjustments {
                    GridRow {
                        Text("Layers").rowLabel().frame(minHeight: 25)
                        Toggle("Keep adjustment layers", isOn: $export.keepsAdjustments).toggleStyle(.studio)
                            .help("Adjustments Photoshop also has are written as its own adjustment layers, still editable there. Off, only the flattened picture in the file shows them.")
                    }
                }
                if format == .psd, let notes = snapshot.flatMap({ PSDWriter.summary(PSDWriter.notes(for: $0, keepsAdjustments: export.keepsAdjustments)) }) {
                    GridRow {
                        Text("Changes").rowLabel().frame(minHeight: 25)
                        Text(notes).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: 420, alignment: .leading)
                    }
                }
                if format.hasQuality {
                    GridRow {
                        Text("Quality").rowLabel().frame(minHeight: 25)
                        HStack {
                            // Under a limit it's what was found, shown and not chosen.
                            AppSlider(value: export.isLimited ? .constant(foundQuality ?? export.quality) : $export.quality, in: 0...1, step: 0.01)
                                .frame(width: format == .webp ? 155 : format == .jpeg ? 170 : 300).disabled(export.isLimited)
                                .accessibilityLabel("Quality")
                            // WebP at 100% is lossless: every pixel kept, as in a PNG.
                            Text(export.isLimited ? foundQuality.map { "\(Int(($0 * 100).rounded()))%" } ?? "—"
                                 : format == .webp && export.quality >= 1 ? String(localized: "Lossless") : "\(Int((export.quality * 100).rounded()))%")
                                .monospacedDigit().frame(width: format == .webp ? 60 : 45, alignment: .trailing)
                            if format.takesLimit { limitControls.padding(.leading, 10) }
                        }
                        .help(format == .webp && !export.isLimited ? "At 100%, WebP is lossless: every pixel is kept, as in a PNG." : "")
                    }
                    if export.isLimited {
                        GridRow {
                            Color.clear.frame(width: 0, height: 0)
                            HStack(spacing: 10) {
                                Toggle("Make the picture smaller if needed", isOn: $export.limit.shrinks).toggleStyle(.studio).fixedSize()
                                    .help("Rather than take the quality below \(ExportFileLimit.lowestKept)%, the picture is made with fewer pixels until the file fits")
                                limitNote
                            }
                        }
                    }
                }
                if format.takesSixteenBits, deepRaster != nil {
                    GridRow {
                        Text("Depth").rowLabel().frame(minHeight: 25)
                        // CMYK is written at 8 bits a channel.
                        Toggle("16 bits per channel", isOn: Binding(get: { export.writesSixteenBits }, set: { export.sixteenBit = $0 }))
                            .disabled(takesCMYK && cmyk)
                            .toggleStyle(.studio)
                            .help("Keep the 16-bit layers' full precision, in a file about twice the size")
                    }
                }
                if takesCMYK {
                    GridRow {
                        Text("Color").rowLabel().frame(minHeight: 25)
                        HStack(spacing: 10) {
                            colorMenu
                            // CMYK goes through View › CMYK › Profile's profile, named under the settings; a printer's own
                            // can be loaded here too.
                            if cmyk {
                                Button("Load Profile…") { loadProfile() }
                                    .help("Use a CMYK ICC profile, such as the one your printer gave you")
                            }
                        }
                    }
                }
                if format == .channelPack {
                    ForEach(Array(ChannelPack.Channel.allCases.enumerated()), id: \.offset) { index, channel in
                        GridRow {
                            Text(channel.rawValue.localized).rowLabel().frame(minHeight: 25)
                            channelPicker(index, channel: channel)
                        }
                    }
                }
                if format == .pdf {
                    GridRow {
                        Text("Page").rowLabel().frame(minHeight: 25)
                        Text(pageSize).foregroundStyle(.secondary)
                    }
                }
                if format == .gif {
                    GridRow {
                        Text("Loop").rowLabel().frame(minHeight: 25)
                        CompositorSegmentedPicker("Loop", selection: $export.gif.loopsForever,
                                                 options: [true, false]) {
                            $0 ? Text("Forever") : Text("Once")
                        }.fixedSize()
                            .disabled(!gifHasAnimation)
                    }
                    GridRow {
                        Text("Transparency").rowLabel().frame(minHeight: 25)
                        Toggle("Keep transparent areas", isOn: $export.gif.keepsTransparency)
                            .toggleStyle(.studio)
                            .help("GIF keeps fully transparent or opaque pixels; soft edges use a 50% threshold.")
                    }
                    GridRow {
                        Text("Frames").rowLabel().frame(minHeight: 25)
                        Text(gifSummary).foregroundStyle(.secondary)
                    }
                }
                // A Photoshop file and packed channels hold the document's own layers, and nothing is drawn over those.
                if format.takesWatermark {
                    WatermarkRows(watermark: $export.watermark, session: session) { error = $0 }
                }
                GridRow {
                    Text("Suffix").rowLabel().frame(minHeight: 25)
                    HStack(spacing: 8) {
                        TextField("None", text: $export.suffix).frame(width: 110)
                            .help("Added to the file’s name, so several sizes of one picture can sit in one folder")
                        Text(ExportName.files([export], stem: stem)[0]).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                            .frame(maxWidth: 340, alignment: .leading)
                    }
                }
                if format.holdsPhotoMetadata, let photo = raster.photo, !photo.isEmpty {
                    GridRow {
                        Text("Camera Data").rowLabel().frame(minHeight: 25)
                        HStack(spacing: 12) {
                            Text(photo.summary).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                                .frame(maxWidth: photo.hasLocation ? 320 : 440, alignment: .leading)
                                .help("The camera, lens, exposure, date, author, copyright, caption and keywords go in the file")
                            if photo.hasLocation {
                                Toggle("Include location", isOn: $export.includesLocation).toggleStyle(.studio)
                                    .help("Also put in the file where the photo was taken (GPS)")
                            }
                        }
                    }
                }
                // JPEG has no transparency, and a PDF's page shows through it, so both fill it with a color.
                if format == .jpeg || format == .pdf || (format == .tiff && cmyk) || (format == .gif && !export.gif.keepsTransparency) {
                    GridRow {
                        Text("Background").rowLabel().frame(minHeight: 25)
                        DialogColorSwatch(title: "Export Background", color: format == .gif ? gifMatte : matte, session: session)
                            .help("Color that fills transparent areas")
                            // Level with its label: a swatch has no text to line up by.
                            .alignmentGuide(.firstTextBaseline) { $0[VerticalAlignment.center] + 5 }
                    }
                }
            }
            PanelFooter {
                Text(formatNote).noteStyle()
            } buttons: {
                if isReady, let result {
                    Text(ByteCountFormatter.string(fromByteCount: Int64(result.data.count), countStyle: .file)).monospacedDigit()
                } else if error == nil {
                    Text(format == .gif ? gifProgress.map { "Encoding frame \(min($0.completed + 1, $0.total)) of \($0.total)…" } ?? "Updating…" : "Updating…")
                        .foregroundStyle(.secondary).monospacedDigit()
                }
                Button { DialogColorSwatch.closePicker(session); finish(nil) } label: { Text("Cancel").footerTitle() }.configuredNativeShortcut(.escape)
                Button { exportTicked() } label: { Text(exportTitle).footerTitle() }
                    .configuredNativeShortcut(.return).buttonStyle(.studioPrimary)
                    .disabled(outputs.isEmpty || (!isReady && outputs.contains { $0.makesSameFile(as: export) }))
            }
            if let error { Text(error).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true).frame(maxWidth: JPEGPreview.frame.width, alignment: .leading) }
        }
        .padding(24)
        .onAppear {
            session.previewZoom = { command in
                switch command {
                case .zoomIn: zoomBy(1)
                case .zoomOut: zoomBy(-1)
                case .fit: zoom = nil
                case .actual: zoom = 1
                }
            }
        }
        .onDisappear { session.previewZoom = nil }
        .task(id: settings) {
            let requested = settings
            error = nil
            gifProgress = nil
            do {
                try await Task.sleep(for: .milliseconds(200))
                if requested.format == .gif, let snapshot {
                    let encoded = try await GIFExporter.shared.encode(snapshot, width: requested.width, height: requested.height,
                        options: requested.export.gif, watermark: requested.export.watermark) { completed, total in
                            await MainActor.run {
                                if settings == requested { gifProgress = (completed, total) }
                            }
                        }
                    try Task.checkCancellation()
                    gifPreviewIndex = 0
                    gifPreviewImage = encoded.preview
                    isGIFPreviewPlaying = true
                    result = Encoded(settings: requested, data: encoded.data, preview: encoded.preview, durations: encoded.durations)
                    return
                }
                if requested.format == .psd, let snapshot {
                    let written = try await ImageExporter.shared.psdData(snapshot, keepsAdjustments: requested.export.keepsAdjustments)
                    try Task.checkCancellation()
                    result = Encoded(settings: requested, data: written.data, preview: written.preview)
                    return
                }
                if requested.format == .channelPack, let snapshot {
                    let packed = try await ImageExporter.shared.channelPack(snapshot, sources: requested.channels,
                                                                            width: requested.width, height: requested.height)
                    try Task.checkCancellation()
                    result = Encoded(settings: requested, data: packed.data, preview: packed.preview)
                    return
                }
                let file = try await ImageExporter.shared.file(requested.export, from: rasters, cmyk: requested.cmyk)
                try Task.checkCancellation()
                result = Encoded(settings: requested, data: file.data, preview: file.preview, limited: requested.export.isLimited ? file : nil)
            } catch is CancellationError {
                // A newer setting superseded this preview.
            } catch {
                guard !Task.isCancelled else { return }
                self.error = error.localizedDescription
            }
        }
        .task(id: GIFPreviewRequest(resultID: result?.id, isPlaying: isGIFPreviewPlaying, isReady: isReady)) {
            guard isReady, isGIFPreviewPlaying, let result, result.settings.format == .gif,
                  result.durations.count > 1 else { return }
            do {
                try await GIFPreviewPlayback.play(durations: result.durations, startingAt: gifPreviewIndex,
                                                   loops: result.settings.export.gif.loopsForever) { index in
                    let image = try await GIFExporter.shared.preview(result.data, index: index)
                    try Task.checkCancellation()
                    gifPreviewIndex = index
                    gifPreviewImage = image
                }
                isGIFPreviewPlaying = false
            } catch is CancellationError {
                // A setting changed, playback paused, or the dialog closed.
            } catch {
                self.error = error.localizedDescription
            }
        }
    }

    private struct GIFPreviewRequest: Equatable {
        let resultID: UUID?
        let isPlaying: Bool
        let isReady: Bool
    }
    private var gifSchedule: GIFExportSchedule? { snapshot.flatMap { try? GIFExportSchedule($0, options: export.gif) } }
    private var gifHasAnimation: Bool {
        guard let snapshot else { return false }
        return snapshot.gifExportLayers.contains { (snapshot.animations[$0.id]?.frames.count ?? 0) > 1 }
    }
    private var gifSummary: String {
        guard !(snapshot?.gifExportLayers ?? []).isEmpty else { return String(localized: "1 frame · Still canvas") }
        guard let schedule = gifSchedule else { return "—" }
        let seconds = schedule.durations.reduce(0, +).formatted(.number.precision(.fractionLength(0...2)))
        return schedule.frames.count == 1 ? String(localized: "1 frame · \(seconds) s")
            : String(localized: "\(String(schedule.frames.count)) frames · \(seconds) s")
    }
    /// What the chosen format keeps, under the settings.
    private var formatNote: String {
        if format == .psd { return String(localized: "Layers, folders and masks kept · sRGB") }
        if format == .channelPack { return String(localized: "Each channel from a layer, read as grayscale · PNG") }
        if format == .gif { return String(localized: "Up to 256 colors · sRGB") }
        if format == .exr { return String(localized: "Brighter than white kept · Transparency kept") }
        if takesCMYK && cmyk { return profile.map { String(localized: "CMYK – \($0.name)") } ?? String(localized: "CMYK – No profile") }
        return format == .png || format == .tiff || format == .heic ? String(localized: "Transparency kept · sRGB") : "sRGB"
    }

    /// RGB or CMYK: one small menu, as few need CMYK. The profile CMYK goes through is View › CMYK › Profile's, named in
    /// the line under the settings.
    private var colorMenu: some View {
        Menu {
            Toggle("RGB", isOn: Binding(get: { !cmyk }, set: { if $0 { export.cmyk = false } }))
            Toggle("CMYK", isOn: Binding(get: { cmyk }, set: { if $0 { export.cmyk = true } }))
        } label: { StudioPopUpLabel(cmyk ? "CMYK" : "RGB") }
        .menuStyle(.button).buttonStyle(.studio).fixedSize().nativeMenuToggles()
        .help("CMYK writes a printer's inks through the profile in View › CMYK › Profile")
    }

    private func loadProfile() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [UTType(filenameExtension: "icc") ?? .data, UTType(filenameExtension: "icm") ?? .data]
        panel.message = String(localized: "Choose a CMYK ICC profile, such as the one your printer gave you")
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do { session.proofProfile = try CMYK.load(url) }
        catch { self.error = error.localizedDescription }
    }

    /// Animation formats, HEIC, TIFF, PDF, and EXR with an HDR layer: a menu beside PNG and JPEG, lit and with the chosen one's name while it's chosen,
    /// as the selected segment beside it would be.
    @ViewBuilder private var moreFormats: some View {
        let others = formats.filter { $0 != .png && $0 != .jpeg }
        let chosen = others.contains(format)
        let menu = Menu {
            Picker("More formats", selection: $export.format) {
                ForEach(others, id: \.self) { Text($0.title).tag($0) }
            }
            .pickerStyle(.inline).labelsHidden().nativeMenuToggles()
        } label: {
            StudioPopUpLabel(chosen ? format.title : String(localized: "More"))
        }
        .menuStyle(.button).fixedSize()
        .help(others.contains(.exr)
              ? "Other formats: WebP for the web, HEIC, TIFF, PDF and GIF, EXR to keep light brighter than white, Channel Pack for game textures, and PSD to keep the layers for Photoshop"
              : "Other formats: WebP for the web, HEIC, TIFF, PDF and GIF, Channel Pack for game textures, and PSD to keep the layers for Photoshop")
        menu.buttonStyle(StudioButtonStyle(on: chosen))
    }

    /// A channel's source: one of the document's layers or groups, top first, or solid black or white.
    private func channelPicker(_ index: Int, channel: ChannelPack.Channel) -> some View {
        let layers = snapshot?.manifest.layers ?? []
        let shown = switch channels[index] {
        case .black: String(localized: "Black")
        case .white: String(localized: "White")
        case .layer(let id): layers.first { $0.id == id }?.name ?? ""
        }
        return StudioPopUp("\(channel.rawValue.localized)", selection: $channels[index], shows: shown) {
            Text("Black").tag(ChannelPack.Source.black)
            Text("White").tag(ChannelPack.Source.white)
            Divider()
            ForEach(layers.reversed().filter { $0.adjustment == nil }, id: \.id) { layer in
                Text(layer.name).tag(ChannelPack.Source.layer(layer.id))
            }
        }
        .frame(maxWidth: 260, alignment: .leading)
        .help(Self.channelHelp(channel))
    }

    private static func channelHelp(_ channel: ChannelPack.Channel) -> String {
        switch channel {
        case .red: String(localized: "What fills the red channel: a layer or group read as grayscale, or solid black or white")
        case .green: String(localized: "What fills the green channel: a layer or group read as grayscale, or solid black or white")
        case .blue: String(localized: "What fills the blue channel: a layer or group read as grayscale, or solid black or white")
        case .alpha: String(localized: "What fills the alpha channel: a layer or group read as grayscale, or solid black or white")
        }
    }

    /// The quality that keeps the file under its limit, once it's known.
    private var foundQuality: Double? { isReady ? result?.limited?.quality : nil }

    /// "Limit file size 500 KB", beside the quality it takes the place of.
    private var limitControls: some View {
        HStack(spacing: 6) {
            Toggle("Limit file size", isOn: $export.limit.isOn).toggleStyle(.studio).fixedSize()
                .help("Finds the highest quality that keeps the file under this size")
            if export.limit.isOn {
                TextField("", value: limitValue, format: SizeFormat(decimals: 2))
                    .frame(width: 52).multilineTextAlignment(.trailing)
                    .arrowSteps(value: { export.limit.value }, change: { limitValue.wrappedValue = $0 })
                    .accessibilityLabel("Largest file size")
                Menu {
                    ForEach(ExportFileLimit.Unit.allCases, id: \.self) { unit in
                        Toggle(unit.rawValue, isOn: Binding(get: { export.limit.unit == unit }, set: { if $0 { export.limit.unit = unit } }))
                    }
                } label: { StudioPopUpLabel(export.limit.unit.rawValue) }
                .menuStyle(.button).buttonStyle(.studio).fixedSize().nativeMenuToggles()
            }
        }
    }
    private var limitValue: Binding<Double> {
        Binding(get: { export.limit.value }, set: { export.limit.value = ExportFileLimit.clamped($0) })
    }
    /// What the limit came to beyond the quality: that it can't be kept, or how much smaller the picture is.
    @ViewBuilder private var limitNote: some View {
        if isReady, let made = result?.limited {
            if made.isOverLimit {
                Text("Too large even at the lowest quality").foregroundStyle(CompositorAppearance.warning).lineLimit(1)
            } else if made.width != width || made.height != height {
                Text("Now \(String(made.width)) × \(String(made.height)) px").foregroundStyle(.secondary).monospacedDigit().lineLimit(1)
            }
        }
    }

    private var rasters: ExportRasters { ExportRasters(raster: raster, deepRaster: deepRaster, hdrRaster: hdrRaster) }

    /// The size's rule, with the everyday percentages a click away.
    private var sizeMenu: some View {
        Menu {
            ruleToggle(.full)
            Divider()
            ForEach([25, 50, 75, 200], id: \.self) { percent in
                Button("\(percent)%") { export.size = ExportSize(rule: .percent, value: Double(percent), enlarges: percent > 100) }
            }
            ruleToggle(.percent)
            Divider()
            ForEach([ExportSize.Rule.longEdge, .shortEdge, .width, .height], id: \.self) { ruleToggle($0) }
        } label: { StudioPopUpLabel(export.size.rule.title) }
        .menuStyle(.button).buttonStyle(.studio).fixedSize().nativeMenuToggles()
        .help("How the file’s size is set. The document stays as it is.")
    }
    private func ruleToggle(_ rule: ExportSize.Rule) -> some View {
        Toggle(rule.title, isOn: Binding(get: { export.size.rule == rule }, set: { if $0 { chooseRule(rule) } }))
    }
    /// The pixels stay as they are from one side to another; otherwise the rule starts from its own.
    private func chooseRule(_ rule: ExportSize.Rule) {
        let pixels: (ExportSize.Rule) -> Bool = { $0 != .full && $0 != .percent }
        if !(pixels(rule) && pixels(export.size.rule)) { export.size.value = rule.startingValue }
        export.size.rule = rule
    }
    private var sizeValue: Binding<Double> {
        Binding(get: { export.size.value }, set: { export.size.value = min(Double(DocumentLimits.maxSide), max(1, $0.isFinite ? $0.rounded() : 1)) })
    }

    private var exportTitle: String {
        guard outputs.count > 1 else { return String(localized: "Export…") }
        return folder?.url == nil ? String(localized: "Export \(outputs.count) Files…") : String(localized: "Export \(outputs.count) Files")
    }
    private func exportTicked() {
        DialogColorSwatch.closePicker(session)
        if format == .channelPack, let snapshot { Self.channelChoices[snapshot.manifest.documentID] = channels }
        let made = isReady ? result?.data : nil
        let request = ExportRequest(outputs: outputs.map { .init(settings: $0, data: $0.makesSameFile(as: export) ? made : nil, isOverLimit: result?.limited?.isOverLimit == true) }, folder: folder)
        choices.last = choice
        finish(request)
    }

    /// The PDF page: the export's pixels at the document's resolution.
    private var pageSize: String {
        let dpi = raster.resolution > 0 ? raster.resolution : 72
        let inches = { (pixels: Int) in (Double(pixels) / dpi).formatted(.number.precision(.fractionLength(0...2))) }
        return String(localized: "\(inches(width)) × \(inches(height)) in at \(String(Int(dpi.rounded()))) DPI")
    }
    private var percent: String { "\(Int((shownZoom * 100).rounded()))%" }
    private func zoomBy(_ direction: Int) {
        if let next = JPEGPreview.step(from: shownZoom, in: direction) { zoom = next }
    }
    private var matte: Binding<PaletteColor> {
        Binding(get: { PaletteColor(red: export.red, green: export.green, blue: export.blue) },
                set: { export.red = $0.red; export.green = $0.green; export.blue = $0.blue })
    }
    private var gifMatte: Binding<PaletteColor> {
        Binding(get: { PaletteColor(red: export.gif.red, green: export.gif.green, blue: export.gif.blue) },
                set: { export.gif.red = $0.red; export.gif.green = $0.green; export.gif.blue = $0.blue })
    }
}

/// The export, fitted or zoomed (1 is 100%: one image pixel per screen pixel, as the canvas counts it), where it
/// can be dragged or scrolled around. Double-click switches between Fit and 100%.
struct JPEGPreview: View {
    static let frame = CGSize(width: 560, height: 330)
    static let steps: [Double] = [0.25, 0.5, 1, 2, 4, 8]
    let image: CGImage
    /// The exported image's size, which the preview may have been decoded smaller than.
    let pixelWidth: Int
    let pixelHeight: Int
    @Binding var zoom: Double?
    @Environment(\.displayScale) private var displayScale
    @Environment(\.colorScheme) private var colorScheme
    @State private var position = ScrollPosition()
    @State private var offset = CGPoint.zero
    @State private var dragStart: CGPoint?

    /// The zoom at which the whole image fits `frame`.
    static func fitZoom(width: Int, height: Int, in frame: CGSize, displayScale: CGFloat) -> Double {
        let points = CGSize(width: CGFloat(width) / max(1, displayScale), height: CGFloat(height) / max(1, displayScale))
        return Double(min(frame.width / points.width, frame.height / points.height))
    }
    /// The next zoom step past `zoom` in `direction` (1 in, −1 out), or nil at the end.
    static func step(from zoom: Double, in direction: Int) -> Double? {
        direction > 0 ? steps.first { $0 > zoom * 1.001 } : steps.last { $0 < zoom * 0.999 }
    }

    var body: some View {
        GeometryReader { geometry in
            if let zoom {
                let size = shownSize(zoom)
                ScrollView([.horizontal, .vertical]) {
                    // Nearest-neighbor from 100% up, so each pixel of the JPEG and its artifacts shows as it is.
                    Image(decorative: image, scale: 1).resizable().interpolation(zoom >= 1 ? .none : .high)
                        .frame(width: size.width, height: size.height)
                        .background { checkerboard }
                        .frame(minWidth: geometry.size.width, minHeight: geometry.size.height)
                }
                .scrollIndicators(.visible)
                .scrollPosition($position)
                .onScrollGeometryChange(for: CGPoint.self, of: { $0.contentOffset }) { _, new in offset = new }
                .gesture(DragGesture(minimumDistance: 1)
                    .onChanged { drag in
                        let start = dragStart ?? offset
                        dragStart = start
                        position.scrollTo(point: CGPoint(x: start.x - drag.translation.width, y: start.y - drag.translation.height))
                    }
                    .onEnded { _ in dragStart = nil })
                .onTapGesture(count: 2) { self.zoom = nil }
                .onAppear { keepCentered(from: nil, to: zoom, in: geometry.size) }
                .onChange(of: zoom) { old, new in keepCentered(from: old, to: new, in: geometry.size) }
                .pointerStyle(dragStart == nil ? .grabIdle : .grabActive)
            } else {
                Image(decorative: image, scale: 1).resizable().interpolation(.high).scaledToFit()
                    .background { checkerboard }
                    .frame(width: geometry.size.width, height: geometry.size.height)
                    .contentShape(Rectangle())
                    .onTapGesture(count: 2) { self.zoom = 1 }
            }
        }
    }

    /// The canvas's checkerboard behind the image, 10-point squares of two grays, so a transparent PNG shows where its
    /// edges are and what's see-through. A small tile repeated, however far the preview is zoomed.
    private var checkerboard: Image {
        return colorScheme == .light ? Self.lightCheckerboard : Self.darkCheckerboard
    }
    private static let lightCheckerboard = grayCheckerboard(CompositorAppearance.lightCheckerboard)
    private static let darkCheckerboard = grayCheckerboard(CompositorAppearance.darkCheckerboard)

    private static func grayCheckerboard(_ tones: (base: CGFloat, alternate: CGFloat)) -> Image {
        checkerboardTile((NSColor(white: tones.base, alpha: 1), NSColor(white: tones.alternate, alpha: 1)))
    }

    private static func checkerboardTile(_ tones: (base: NSColor, alternate: NSColor)) -> Image {
        let tile = NSImage(size: NSSize(width: 20, height: 20), flipped: false) { _ in
            tones.base.setFill()
            NSRect(x: 0, y: 0, width: 20, height: 20).fill()
            tones.alternate.setFill()
            NSRect(x: 0, y: 10, width: 10, height: 10).fill()
            NSRect(x: 10, y: 0, width: 10, height: 10).fill()
            return true
        }
        return Image(nsImage: tile).resizable(resizingMode: .tile)
    }

    /// The image's size on screen at `zoom`, in points.
    private func shownSize(_ zoom: Double) -> CGSize {
        CGSize(width: CGFloat(pixelWidth) / max(1, displayScale) * zoom, height: CGFloat(pixelHeight) / max(1, displayScale) * zoom)
    }

    /// Zooming keeps the middle of the view on the same part of the image; coming from Fit, it starts at the center.
    private func keepCentered(from old: Double?, to new: Double?, in view: CGSize) {
        guard let new else { return }
        let size = shownSize(new)
        var middle = CGPoint(x: size.width / 2, y: size.height / 2)
        if let old {
            let before = shownSize(old)
            let fx = before.width > 0 ? (offset.x + min(view.width, before.width) / 2) / before.width : 0.5
            let fy = before.height > 0 ? (offset.y + min(view.height, before.height) / 2) / before.height : 0.5
            middle = CGPoint(x: fx * size.width, y: fy * size.height)
        }
        position.scrollTo(point: CGPoint(x: min(max(0, middle.x - view.width / 2), max(0, size.width - view.width)),
                                         y: min(max(0, middle.y - view.height / 2), max(0, size.height - view.height))))
    }
}
