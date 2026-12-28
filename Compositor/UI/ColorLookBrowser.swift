import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// The .cube files imported for Color Lookup, kept in Application Support so each can be picked again in any project; a
/// layer that uses one keeps its own copy of the table, so a project opens without them.
nonisolated enum ColorLookLibrary {
    struct Entry: Identifiable, Hashable, Sendable {
        let url: URL
        var name: String { url.deletingPathExtension().lastPathComponent }
        var id: URL { url }
    }

    static var folder: URL {
        URL.applicationSupportDirectory.appendingPathComponent("Compositor/Looks", isDirectory: true)
    }

    static func entries(in folder: URL = folder) -> [Entry] {
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        return files.filter { $0.pathExtension.lowercased() == "cube" }.map(Entry.init)
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    /// Reads `url` and, if it's a table this app can use, copies it into `folder` under its file's name, a number added
    /// if that's taken: the file's name, not its title, which the tables of one pack often share.
    static func add(_ url: URL, to folder: URL = folder) throws -> (entry: Entry, table: ColorLookTable) {
        let data = try Data(contentsOf: url)
        let read = try ColorLook.readCube(data)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let base = url.deletingPathExtension().lastPathComponent
            .components(separatedBy: CharacterSet(charactersIn: "/:\\")).joined(separator: "-")
        var name = base.isEmpty ? "Look" : String(base.prefix(80)), copy = 2
        while FileManager.default.fileExists(atPath: folder.appendingPathComponent(name + ".cube").path) {
            name = "\(base) \(copy)"; copy += 1
        }
        let destination = folder.appendingPathComponent(name + ".cube")
        try data.write(to: destination, options: .atomic)
        lock.withLock { tables[destination] = (modified(destination), read.table) }
        return (Entry(url: destination), read.table)
    }

    static func remove(_ entry: Entry) {
        try? FileManager.default.removeItem(at: entry.url)
        lock.withLock { tables[entry.url] = nil }
    }

    /// `entry`'s table, read once for as long as its file stays as it is: a large one takes a quarter of a second.
    static func table(_ entry: Entry) throws -> ColorLookTable {
        let date = modified(entry.url)
        if let known = lock.withLock({ tables[entry.url] }), known.modified == date { return known.table }
        let table = try ColorLook.readCube(Data(contentsOf: entry.url)).table
        lock.withLock { tables[entry.url] = (date, table) }
        return table
    }

    private static let lock = NSLock()
    nonisolated(unsafe) private static var tables: [URL: (modified: Date?, table: ColorLookTable)] = [:]
    private static func modified(_ url: URL) -> Date? { try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate }
}

/// Color Lookup's looks: one family at a time, each shown on the picture it would change, and the .cube files imported
/// for it.
struct ColorLookBrowser: View {
    @Binding var settings: ColorLookSettings
    /// The picture the looks are shown on: the layer, or what lies under an adjustment layer.
    let source: CGImage?
    /// Showing, so worth making thumbnails for: not while it waits on a hidden page.
    var isActive = true
    /// A look picked starts at its own skin protection; off, at none, for a look kept off the person by a mask already.
    var protectsSkin = true
    @State private var category: ColorLookCategory
    @State private var thumbnails: [String: CGImage]
    @State private var library: [ColorLookLibrary.Entry]
    @State private var importError: String?
    /// The imported table being read, so a slower read of an earlier pick doesn't land after it.
    @State private var reading: URL?

    init(settings: Binding<ColorLookSettings>, source: CGImage?, isActive: Bool = true, protectsSkin: Bool = true) {
        _settings = settings
        self.source = source
        self.isActive = isActive
        self.protectsSkin = protectsSkin
        let current = settings.wrappedValue
        _category = State(initialValue: current.isImported ? .imported : ColorLook.recipe(current.look)?.category ?? .skin)
        // What was made for this picture last, so a browser made again (the other part on the Looks page) shows them at
        // once.
        _thumbnails = State(initialValue: Self.made.flatMap { $0.source === source ? $0.thumbnails : nil } ?? [:])
        // Read when the browser shows, off the main thread, so building a hidden page costs nothing.
        _library = State(initialValue: [])
    }

    /// The thumbnails made last, and the picture they were made from.
    private static var made: (source: CGImage, thumbnails: [String: CGImage])?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            // The families side by side where they fit (in Chinese they do); otherwise a menu, rather than pushing the
            // panel wider.
            ViewThatFits(in: .horizontal) {
                CompositorSegmentedPicker("Look", selection: $category, options: categories) { Text($0.title) }.buttonSizing(.flexible)
                StudioPopUp("Look", selection: $category, shows: category.title) {
                    ForEach(categories, id: \.self) { Text($0.title).tag($0) }
                }
            }
            // The same height for every family, two rows and a little of the third, so a family of more scrolls rather
            // than resizing the panel.
            // Its scroller goes beside the pictures, in the margin.
            PanelScrollView(margin: 12) {
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 3), alignment: .leading, spacing: 10) {
                if category == .imported {
                    ForEach(library) { entry in
                        tile(key: Self.key(entry), title: entry.name, selected: settings.isImported && settings.importedName == entry.name) {
                            pick(entry)
                        }
                        .contextMenu {
                            Button("Remove from List") {
                                ColorLookLibrary.remove(entry)
                                library = ColorLookLibrary.entries()
                            }
                        }
                    }
                    importTile
                } else if category == .camera {
                    // By maker, each look naming the built-in style it follows.
                    ForEach(CameraBrand.allCases, id: \.self) { brand in
                        Section {
                            ForEach(ColorLook.recipes.filter { $0.category == .camera && $0.brand == brand }, id: \.id) { recipe in
                                tile(key: recipe.id, title: recipe.id.localized, note: recipe.reference,
                                     selected: !settings.isImported && settings.look == recipe.id) { pick(recipe) }
                                    .help(String(localized: "After \(brand.title) \(recipe.reference ?? ""), by eye; not the maker's own"))
                            }
                        } header: {
                            Text(brand.title).font(PanelText.note.weight(.semibold)).foregroundStyle(CompositorAppearance.secondaryText)
                                .frame(maxWidth: .infinity, alignment: .leading).padding(.top, brand == .fujifilm ? 0 : 4)
                        }
                    }
                } else {
                    ForEach(ColorLook.offered(keeping: settings.look).filter { $0.category == category }, id: \.id) { recipe in
                        tile(key: recipe.id, title: recipe.id.localized, selected: !settings.isImported && settings.look == recipe.id) {
                            pick(recipe)
                        }
                    }
                }
            }
            }
            .frame(height: 190)
            if let importError {
                Text(importError).font(PanelText.note).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
            }
        }
        .task(id: isActive ? source.map { ObjectIdentifier($0) } : nil) { if isActive { await makeThumbnails() } }
    }

    /// The families with a look to offer, and the imported files'.
    private var categories: [ColorLookCategory] {
        let offered = ColorLook.offered(keeping: settings.look)
        return ColorLookCategory.allCases.filter { family in family == .imported || offered.contains { $0.category == family } }
    }

    nonisolated private static func key(_ entry: ColorLookLibrary.Entry) -> String { "file:" + entry.url.path }

    private func tile(key: String, title: String, note: String? = nil, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 4) {
                ZStack {
                    Studio.well
                    if let image = thumbnails[key] {
                        Image(decorative: image, scale: 1).resizable().scaledToFill()
                    }
                }
                .frame(height: 64).frame(maxWidth: .infinity)
                .clipShape(RoundedRectangle(cornerRadius: PanelCorner.control, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: PanelCorner.control, style: .continuous)
                        .strokeBorder(selected ? Studio.mark : Color.primary.opacity(0.12), lineWidth: selected ? 2 : 0.5)
                }
                Text(title).font(PanelText.tiny).lineLimit(1).truncationMode(.tail)
                    .foregroundStyle(selected ? Color.primary : CompositorAppearance.secondaryText)
                if let note {
                    Text(note).font(PanelText.tiny).lineLimit(1).truncationMode(.tail).foregroundStyle(.tertiary)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(title)
    }

    private var importTile: some View {
        Button(action: importCube) {
            VStack(alignment: .leading, spacing: 4) {
                RoundedRectangle(cornerRadius: PanelCorner.control, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.25), style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
                    .overlay { Image(systemName: "plus").font(.title3).foregroundStyle(.secondary) }
                    .frame(height: 64)
                Text("Import .cube…").font(PanelText.tiny).foregroundStyle(CompositorAppearance.secondaryText).lineLimit(1)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("Add a 3D or 1D color lookup table in the .cube format, as Photoshop, Lightroom and DaVinci Resolve save them")
    }

    private func pick(_ recipe: ColorLook.Recipe) {
        reading = nil
        var value = settings
        value.look = recipe.id
        value.importedName = nil
        value.table = nil
        value.tableFile = nil
        value.skinProtection = protectsSkin ? recipe.protection : 0
        settings = value
    }

    /// An imported look, its table read off the main thread.
    private func pick(_ entry: ColorLookLibrary.Entry) {
        reading = entry.url
        Task {
            let read = await Task.detached(priority: .userInitiated) { Result { try ColorLookLibrary.table(entry) } }.value
            guard reading == entry.url else { return }
            reading = nil
            switch read {
            case .success(let table): use(table, name: entry.name)
            case .failure(let error): importError = error.localizedDescription
            }
        }
    }

    /// An imported table on the layer: as it was made, skin left to it until asked.
    private func use(_ table: ColorLookTable, name: String) {
        importError = nil
        var value = settings
        value.look = ColorLook.importedID
        value.importedName = name
        value.table = table
        value.tableFile = nil
        value.skinProtection = 0
        settings = value
    }

    private func importCube() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [UTType(filenameExtension: "cube") ?? .data]
        panel.allowsMultipleSelection = false
        panel.message = String(localized: "Choose a .cube color lookup table")
        guard panel.runModal() == .OK, let url = panel.url else { return }
        reading = url
        Task {
            // Read and copied off the main thread: a large table takes a moment.
            let added = await Task.detached(priority: .userInitiated) { Result { try ColorLookLibrary.add(url) } }.value
            guard reading == url else { return }
            reading = nil
            switch added {
            case .success(let added):
                library = ColorLookLibrary.entries()
                use(added.table, name: added.entry.name)
                await makeThumbnails()
            case .failure(let error): importError = error.localizedDescription
            }
        }
    }

    /// Every look, and every imported table, on a small copy of the picture, worked out off the main thread: only those
    /// not made for this picture already. A picture that changes as it's worked on (each stroke on the photo) waits until
    /// it has settled a moment, keeping the last ones until then.
    private func makeThumbnails() async {
        let entries = await Task.detached(priority: .userInitiated) { ColorLookLibrary.entries() }.value
        library = entries
        guard let source else { return }
        var known = Self.made?.source === source ? Self.made?.thumbnails ?? [:] : [:]
        let wanted = ColorLook.recipes.map(\.id) + entries.map(Self.key)
        known = known.filter { wanted.contains($0.key) }
        guard wanted.contains(where: { known[$0] == nil }) else {
            thumbnails = known
            return
        }
        if !thumbnails.isEmpty, Self.made?.source !== source {
            try? await Task.sleep(for: .milliseconds(400))
            guard !Task.isCancelled else { return }
        }
        let have = Set(known.keys)
        let work = Task.detached(priority: .userInitiated) { Self.thumbnails(of: source, entries: entries, skipping: have) }
        let made = await withTaskCancellationHandler { await work.value } onCancel: { work.cancel() }
        guard !Task.isCancelled else { return }
        let all = known.merging(made) { $1 }
        Self.made = (source, all)
        thumbnails = all
    }

    /// `source` about 200 pixels across under every built-in look, keyed by its id, and under each of `entries`, but for
    /// the keys in `skipping`; as far as it got when its task is cancelled. The canvas's own tables stay cached.
    nonisolated static func thumbnails(of source: CGImage, entries: [ColorLookLibrary.Entry],
                                       skipping: Set<String> = []) -> [String: CGImage] {
        guard let small = try? PortraitPixels.scaled(source, by: min(1, 200 / CGFloat(max(source.width, source.height)))) else { return [:] }
        var result: [String: CGImage] = [:]
        for recipe in ColorLook.recipes where !skipping.contains(recipe.id) {
            guard !Task.isCancelled else { return result }
            var look = ColorLookSettings()
            look.look = recipe.id
            look.skinProtection = recipe.protection
            result[recipe.id] = try? ColorLook.apply(look, to: small, caches: false)
        }
        for entry in entries where !skipping.contains(key(entry)) {
            guard !Task.isCancelled else { return result }
            guard let table = try? ColorLookLibrary.table(entry) else { continue }
            var look = ColorLookSettings()
            look.look = ColorLook.importedID
            look.table = table
            look.skinProtection = 0
            result[key(entry)] = try? ColorLook.apply(look, to: small, caches: false)
        }
        return result
    }
}
