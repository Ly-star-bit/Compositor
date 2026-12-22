import SwiftUI

/// The Film Simulation window: the print on the left, everything that makes it on the right.
struct FilmLabView: View {
    let model: FilmLabModel
    let openRAW: () -> Void
    @State private var expanded: Set<String>
    @State private var advanced: Set<String> = []
    @State private var search = ""

    /// The column's width.
    static let columnWidth: CGFloat = 340

    init(model: FilmLabModel, expanded: Set<String> = ["film", "paper", "exposure"], openRAW: @escaping () -> Void) {
        self.model = model
        self.openRAW = openRAW
        _expanded = State(initialValue: expanded)
    }

    var body: some View {
        HStack(spacing: 0) {
            FilmPreview(model: model, openRAW: openRAW)
            Divider()
            column.frame(width: Self.columnWidth)
        }
        // Selecting a layer doesn't move the window off its own, but a source that's gone is let go.
        .onChange(of: model.activeLayerID) { model.refresh() }
    }

    private var column: some View {
        VStack(spacing: 0) {
            sourceBar.padding(12)
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 4) {
                    if let loadError = model.loadError {
                        Text(loadError).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
                    }
                    films
                    printMaterial
                    ForEach(FilmSection.all) { section in
                        FilmSectionView(section: section, model: model, expanded: $expanded, advanced: $advanced)
                    }
                }
                .padding(12)
            }
            Divider()
            footer.padding(12)
        }
    }

    private var sourceBar: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Text("Source").foregroundStyle(.secondary)
                Text(verbatim: model.sourceName ?? String(localized: "Nothing to work on"))
                    .lineLimit(1).truncationMode(.middle)
                    .help(model.sourceName ?? "")
                Spacer(minLength: 0)
            }
            HStack(spacing: 8) {
                Button("Open RAW…", action: openRAW)
                    .help("Develop a camera RAW file straight onto film.")
                if model.offersActiveLayer {
                    Button("Use Current Layer") { model.useActiveLayer() }
                        .help("Work on the layer selected in the project.")
                }
                Spacer(minLength: 0)
            }
        }
    }

    // MARK: - Film

    private var films: some View {
        FilmDisclosure(id: "film", title: "Film", summary: model.context.film?.name, expanded: $expanded) {
            TextField("Search films", text: $search)
                .textFieldStyle(.roundedBorder)
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 1) {
                        ForEach(groups, id: \.group) { entry in
                            Text(verbatim: Self.title(of: entry.group))
                                .font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                                .padding(.top, 6).padding(.horizontal, 6)
                            ForEach(entry.stocks) { stock in
                                row(stock).id(stock.id)
                            }
                        }
                        if groups.isEmpty {
                            Text("No film matches.").foregroundStyle(.secondary).padding(6)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.trailing, 8)
                }
                .frame(height: 220)
                .background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                // Opened on the chosen film, and after that moved only when it would be out of sight.
                .task(id: model.stocks.count) {
                    await Task.yield()
                    proxy.scrollTo(model.settings.film, anchor: .center)
                }
                .onChange(of: model.settings.film) { proxy.scrollTo(model.settings.film) }
            }
        }
    }

    private var groups: [(group: FilmStock.Group, stocks: [FilmStock])] {
        let query = search.trimmingCharacters(in: .whitespaces)
        return FilmStock.Group.allCases.compactMap { group in
            let stocks = model.stocks.filter {
                !$0.isPrintMaterial && $0.group == group && (query.isEmpty || $0.name.localizedCaseInsensitiveContains(query))
            }
            return stocks.isEmpty ? nil : (group, stocks)
        }
    }

    private func row(_ stock: FilmStock) -> some View {
        let selected = stock.id == model.settings.film
        return Button { model.select(stock) } label: {
            Text(verbatim: stock.name)
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 8).padding(.vertical, 3)
                .foregroundStyle(selected ? Color.white : Color.primary)
                .background(selected ? Color.accentColor : .clear, in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    static func title(of group: FilmStock.Group) -> String {
        switch group {
        case .colorNegative: String(localized: "Color negative")
        case .slide: String(localized: "Slide (reversal)")
        case .cineNegative: String(localized: "Cinema negative")
        case .blackAndWhite: String(localized: "Black and white")
        case .paper: String(localized: "Photographic paper")
        case .printFilm: String(localized: "Cinema print film")
        }
    }

    // MARK: - Print material

    private var printMaterial: some View {
        let context = model.context
        var papers = model.printMaterials(for: context.film)
        if let current = context.paper, !papers.contains(current) { papers.append(current) }
        return FilmDisclosure(id: "paper", title: "Print Material",
                              summary: context.scansFilm ? String(localized: "Scanned") : context.paper?.name,
                              expanded: $expanded) {
            Toggle("Scan the film directly", isOn: Binding(get: { context.scansFilm },
                                                            set: { model.set("scan_film", to: .bool($0)) }))
                .help("Shows the film itself: a slide as it is, a negative as a negative.")
            HStack {
                Text("Print on")
                Spacer(minLength: 8)
                Picker("Print on", selection: Binding(get: { context.paperID },
                                                      set: { model.set("print_stock", to: .text($0)) })) {
                    ForEach([FilmStock.Group.paper, .printFilm], id: \.self) { group in
                        let listed = papers.filter { $0.group == group }
                        if !listed.isEmpty {
                            Section(Self.title(of: group)) {
                                ForEach(listed) { Text(verbatim: $0.name).tag($0.id) }
                            }
                        }
                    }
                }
                .labelsHidden().fixedSize()
                .disabled(context.scansFilm)
            }
            if context.printsOnPaper, context.isSilverPaper {
                HStack {
                    Text("Paper grade")
                    Spacer(minLength: 8)
                    Picker("Paper grade", selection: Binding(get: { context.text("paper_grade") },
                                                             set: { model.set("paper_grade", to: .text($0)) })) {
                        ForEach(FilmCatalog.paperGrades, id: \.name) { Text(verbatim: $0.name).tag($0.name) }
                    }
                    .labelsHidden().fixedSize()
                }
                .help("A multigrade paper's contrast: 00 is the softest, 5 the hardest.")
            }
        }
    }

    // MARK: - Footer

    private var footer: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Button("Reset") { model.reset() }
                    .help("Every setting back to the engine's own.")
                Spacer(minLength: 0)
                if model.isAdding { ProgressView().controlSize(.small) }
                Button("Add as New Layer") { model.addToDocument() }
                    .buttonStyle(.borderedProminent)
                    .disabled(!model.canAdd)
                    .help("Renders every pixel and adds the result as a layer.")
            }
            Text("Film engine derived from spektrafilm by Andrea Volpato (GPL-3.0-or-later). spektrafilm’s film data: CC BY-SA 4.0.")
                .font(.caption2).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// The print, or the picture it came from while the compare button is held.
private struct FilmPreview: View {
    let model: FilmLabModel
    let openRAW: () -> Void
    @State private var comparing = false

    var body: some View {
        ZStack {
            CompositorAppearance.editorBackground
            if let image = comparing ? model.original : model.preview {
                Image(decorative: image, scale: 1)
                    .resizable().interpolation(.high)
                    .aspectRatio(contentMode: .fit)
                    // Clear of the compare button below.
                    .padding(EdgeInsets(top: 20, leading: 20, bottom: 48, trailing: 20))
                    .accessibilityLabel(comparing ? Text("Original") : Text("Film preview"))
            } else if model.source == nil {
                nothing
            } else if model.isBusy {
                VStack(spacing: 10) {
                    ProgressView()
                    Text("Developing…").foregroundStyle(.secondary)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .overlay(alignment: .topLeading) {
            if comparing { badge(Text("Original")) }
        }
        .overlay(alignment: .topTrailing) {
            if model.isBusy, model.preview != nil { ProgressView().controlSize(.small).padding(12) }
        }
        .overlay(alignment: .bottom) { messages }
        .overlay(alignment: .bottomLeading) {
            if model.source != nil { compare }
        }
    }

    private var nothing: some View {
        VStack(spacing: 10) {
            Image(systemName: "film").font(.system(size: 40)).foregroundStyle(.secondary)
            Text("Nothing to work on").font(.title3.weight(.semibold))
            Text("Select an image layer in the project, or open a camera RAW file.")
                .foregroundStyle(.secondary).multilineTextAlignment(.center)
            HStack {
                Button("Open RAW…", action: openRAW)
                if model.offersActiveLayer { Button("Use Current Layer") { model.useActiveLayer() } }
            }
        }
        .padding(30)
    }

    private func badge(_ text: Text) -> some View {
        text.font(.callout.weight(.medium))
            .padding(.horizontal, 10).padding(.vertical, 4)
            .foregroundStyle(.white)
            .background(.black.opacity(0.6), in: Capsule())
            .padding(12)
    }

    private var compare: some View {
        badge(Text("Hold for original"))
            .opacity(model.original == nil ? 0.4 : 1)
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { _ in if model.original != nil { comparing = true } }
                .onEnded { _ in comparing = false })
            .help(model.original == nil ? "A RAW file has no developed original to compare with."
                                        : "Shows the picture as it was while you hold.")
            .accessibilityAddTraits(.isButton)
    }

    @ViewBuilder private var messages: some View {
        if let error = model.error {
            Label { Text(verbatim: error).textSelection(.enabled) } icon: { Image(systemName: "exclamationmark.triangle.fill") }
                .font(.callout)
                .padding(10)
                .foregroundStyle(.white)
                .background(Color.red.opacity(0.85), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .padding(.horizontal, 20).padding(.bottom, 48)
        } else if let notice = model.notice {
            badge(Text(verbatim: notice)).padding(.bottom, 36)
        }
    }
}

/// A part of the column that folds away, as Camera Raw's do, with its reset once something in it has moved.
private struct FilmDisclosure<Content: View>: View {
    let id: String
    let title: String
    var summary: String?
    var reset: (() -> Void)?
    @Binding var expanded: Set<String>
    @ViewBuilder let content: Content

    var body: some View {
        let open = expanded.contains(id)
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Button {
                    if open { expanded.remove(id) } else { expanded.insert(id) }
                } label: {
                    HStack(spacing: 7) {
                        Image(systemName: "chevron.right")
                            .font(.system(size: 9, weight: .bold))
                            .rotationEffect(.degrees(open ? 90 : 0))
                            .foregroundStyle(.secondary)
                            .frame(width: 10)
                        Text(verbatim: title.localized).font(.system(size: 13, weight: .semibold))
                        Spacer(minLength: 8)
                        if !open, let summary {
                            Text(verbatim: summary).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(.isHeader)
                if let reset {
                    Button(action: reset) { Image(systemName: "arrow.counterclockwise").font(.caption) }
                        .buttonStyle(.plain).foregroundStyle(.secondary)
                        .help("Reset this section")
                        .accessibilityLabel(Text("Reset this section"))
                }
            }
            .padding(.vertical, 6)
            if open {
                VStack(alignment: .leading, spacing: 8) { content }
                    .padding(.bottom, 8)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            Divider()
        }
    }
}

private struct FilmSectionView: View {
    let section: FilmSection
    let model: FilmLabModel
    @Binding var expanded: Set<String>
    @Binding var advanced: Set<String>

    var body: some View {
        let context = model.context
        // What this engine has and the current settings can use.
        let known = section.controls.filter { model.parameters[$0.name] != nil }
        let shown = known.filter { $0.shownWhen(context) }
        if !known.isEmpty, section.isShown(context) {
            let moved = known.map(\.name).filter { model.settings.values[$0] != nil }
            FilmDisclosure(id: section.id, title: section.title,
                           reset: moved.isEmpty ? nil : { model.reset(moved) }, expanded: $expanded) {
                if let note = section.note(context) {
                    Text(verbatim: note.localized).font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                ForEach(shown.filter { !$0.advanced }) { FilmControlRow(control: $0, model: model) }
                let more = shown.filter(\.advanced)
                if !more.isEmpty {
                    let open = advanced.contains(section.id)
                    Button {
                        if open { advanced.remove(section.id) } else { advanced.insert(section.id) }
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "chevron.right").font(.system(size: 8, weight: .bold))
                                .rotationEffect(.degrees(open ? 90 : 0))
                            Text("Advanced").font(.caption.weight(.medium))
                        }
                        .foregroundStyle(.secondary)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    if open { ForEach(more) { FilmControlRow(control: $0, model: model) } }
                }
            }
        }
    }
}

private struct FilmControlRow: View {
    let control: FilmControl
    let model: FilmLabModel

    var body: some View {
        let context = model.context
        let title = control.title.localized
        Group {
            switch control.kind {
            case .slider(let slider):
                FilmSliderRow(control: control, slider: slider, model: model)
            case .toggle:
                Toggle(isOn: Binding(get: { context.on(control.name) }, set: { model.set(control.name, to: .bool($0)) })) {
                    Text(verbatim: title)
                }
            case .choice(let choices):
                picker(title, choices.map { ($0.value, $0.title.localized) }, selection: context.text(control.name))
            case .edgeFormat:
                picker(title, model.edgeFormats.map { ($0.name, Self.formatTitle($0.name)) }, selection: context.edgeFormat)
            case .text:
                VStack(alignment: .leading, spacing: 3) {
                    Text(verbatim: title).foregroundStyle(.secondary)
                    TextField(title, text: Binding(get: { context.text(control.name) },
                                                   set: { model.set(control.name, to: .text($0)) }),
                              prompt: control.name == "overscan_edge_text"
                                ? context.film.map { Text(verbatim: Self.edgePrint($0.name)) } : nil)
                        .labelsHidden().textFieldStyle(.roundedBorder)
                }
            case .seed:
                HStack {
                    Text(verbatim: title).foregroundStyle(.secondary)
                    Spacer(minLength: 8)
                    Button("Shuffle") { model.set(control.name, to: .number(Double(Int.random(in: 2...999_999)))) }
                        .help("Draws another one at random.")
                }
            }
        }
        .help(control.help?.localized ?? "")
    }

    private func picker(_ title: String, _ options: [(value: String, title: String)], selection: String) -> some View {
        HStack {
            Text(verbatim: title)
            Spacer(minLength: 8)
            Picker(title, selection: Binding(get: { selection }, set: { model.set(control.name, to: .text($0)) })) {
                ForEach(options, id: \.value) { Text(verbatim: $0.title).tag($0.value) }
            }
            .labelsHidden().fixedSize()
        }
    }

    /// What an empty edge text prints: the film's name, as `FilmRendering` writes it.
    static func edgePrint(_ name: String) -> String {
        name.prefix { $0 != "(" }.trimmingCharacters(in: .whitespaces).uppercased()
    }

    /// The engine's film gauges by name; one it adds later shows as it calls it.
    static func formatTitle(_ name: String) -> String {
        switch name {
        case "135": String(localized: "135 full frame")
        case "135_half": String(localized: "135 half frame")
        case "120_645": "120 6×4.5"
        case "120_6x6": "120 6×6"
        case "120_6x7": "120 6×7"
        case "120_6x8": "120 6×8"
        case "120_6x9": "120 6×9"
        case "120_6x12": "120 6×12"
        case "120_6x17": "120 6×17"
        case "135_xpan": "XPan"
        case "135_sprocket": String(localized: "135, full width with sprockets")
        case "8_super": "Super 8"
        case "16_super": "Super 16"
        case "35_4perf": String(localized: "35 mm cine, 4-perf")
        case "65_5perf": String(localized: "65 mm cine, 5-perf")
        case "65_15perf": String(localized: "65 mm cine, 15-perf")
        default: name
        }
    }
}

/// A number: its name and value over the app's slider track. A double-click on the name or the knob puts it back.
private struct FilmSliderRow: View {
    let control: FilmControl
    let slider: FilmSlider
    let model: FilmLabModel

    var body: some View {
        if let parameter = model.parameters[control.name] {
            let range = parameter.range ?? 0...1
            let scale = scale
            // What's typed is held to the engine's range, the track to the part of it worth sliding over.
            let typed = (range.lowerBound * scale)...(range.upperBound * scale)
            let track = model.context.printsFromTable ? slider.tableReach ?? slider.reach : slider.reach
            let reach = (track ?? typed).clamped(to: typed)
            let value = model.context.number(control.name) * scale
            let title = LocalizedStringResource(String.LocalizationValue(control.title))
            VStack(spacing: 2) {
                HStack(spacing: 8) {
                    Text(verbatim: control.title.localized).foregroundStyle(.secondary)
                        .onTapGesture(count: 2) { model.reset([control.name]) }
                    Spacer(minLength: 8)
                    if !slider.presets.isEmpty {
                        Menu {
                            ForEach(slider.presets, id: \.value) { preset in
                                Button(preset.title.localized) { set(preset.value) }
                            }
                        } label: {
                            Image(systemName: "list.bullet")
                        }
                        .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                        .accessibilityLabel(Text("Common sizes"))
                    }
                    RawValueField(title: title, value: value, range: typed,
                                  decimals: parameter.isInteger ? 0 : slider.decimals,
                                  moved: model.settings.values[control.name] != nil, set: set)
                }
                SliderTrackView(fraction: slider.fraction(of: value, in: reach), colors: nil,
                                onBegin: { model.beginDrag() },
                                onChange: { set(slider.value(at: $0, in: reach)) },
                                onEnd: { model.endDrag() },
                                onReset: { model.reset([control.name]) })
                    .accessibilityLabel(Text(title))
                    .accessibilityValue(Text(value, format: .number.precision(.fractionLength(slider.decimals))))
                    .accessibilityAdjustableAction { direction in
                        let step = 0.05 * (direction == .increment ? 1 : -1)
                        set(slider.value(at: slider.fraction(of: value, in: reach) + step, in: reach))
                    }
            }
        }
    }

    /// Shown value = engine value × this.
    private var scale: Double {
        guard let name = slider.scaledBy else { return 1 }
        let value = model.context.number(name)
        return value > 0 ? value : 1
    }

    private func set(_ shown: Double) {
        model.set(control.name, to: .number(shown / scale))
    }
}
