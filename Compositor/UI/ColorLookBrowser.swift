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

    /// Reads `url` and, if it's a table this app can use, copies it into `folder` under its title (or file name), a
    /// number added if that's taken.
    static func add(_ url: URL, to folder: URL = folder) throws -> (entry: Entry, table: ColorLookTable) {
        let data = try Data(contentsOf: url)
        let read = try ColorLook.readCube(data)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let base = (read.title ?? url.deletingPathExtension().lastPathComponent)
            .components(separatedBy: CharacterSet(charactersIn: "/:\\")).joined(separator: "-")
        var name = base.isEmpty ? "Look" : String(base.prefix(80)), copy = 2
        while FileManager.default.fileExists(atPath: folder.appendingPathComponent(name + ".cube").path) {
            name = "\(base) \(copy)"; copy += 1
        }
        let destination = folder.appendingPathComponent(name + ".cube")
        try data.write(to: destination, options: .atomic)
        return (Entry(url: destination), read.table)
    }

    static func remove(_ entry: Entry) { try? FileManager.default.removeItem(at: entry.url) }

    static func table(_ entry: Entry) throws -> ColorLookTable { try ColorLook.readCube(Data(contentsOf: entry.url)).table }
}

/// Color Lookup's looks: one family at a time, each shown on the picture it would change, and the .cube files imported
/// for it.
struct ColorLookBrowser: View {
    @Binding var settings: ColorLookSettings
    /// The picture the looks are shown on: the layer, or what lies under an adjustment layer.
    let source: CGImage?
    @State private var category: ColorLookCategory
    @State private var thumbnails: [String: CGImage] = [:]
    @State private var library: [ColorLookLibrary.Entry] = []
    @State private var importError: String?

    init(settings: Binding<ColorLookSettings>, source: CGImage?) {
        _settings = settings
        self.source = source
        let current = settings.wrappedValue
        _category = State(initialValue: current.isImported ? .imported : ColorLook.recipe(current.look)?.category ?? .skin)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            // The families side by side where they fit (in Chinese they do); otherwise a menu, rather than pushing the
            // panel wider.
            ViewThatFits(in: .horizontal) {
                CompositorSegmentedPicker("Look", selection: $category, options: ColorLookCategory.allCases) { Text($0.title) }
                Picker("Look", selection: $category) {
                    ForEach(ColorLookCategory.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                .labelsHidden().fixedSize()
            }
            // The same height for every family, two rows and a little of the third, so a family of more scrolls rather
            // than resizing the panel.
            ScrollView {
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
                            Text(brand.title).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                                .frame(maxWidth: .infinity, alignment: .leading).padding(.top, brand == .fujifilm ? 0 : 4)
                        }
                    }
                } else {
                    ForEach(ColorLook.recipes.filter { $0.category == category }, id: \.id) { recipe in
                        tile(key: recipe.id, title: recipe.id.localized, selected: !settings.isImported && settings.look == recipe.id) {
                            pick(recipe)
                        }
                    }
                }
            }
            .padding(.trailing, 2)
            }
            .frame(height: 206)
            if let importError {
                Text(importError).font(.caption).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
            }
        }
        .task(id: source.map { ObjectIdentifier($0) }) { await makeThumbnails() }
    }

    nonisolated private static func key(_ entry: ColorLookLibrary.Entry) -> String { "file:" + entry.url.path }

    private func tile(key: String, title: String, note: String? = nil, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 4) {
                ZStack {
                    Rectangle().fill(.quaternary)
                    if let image = thumbnails[key] {
                        Image(decorative: image, scale: 1).resizable().scaledToFill()
                    }
                }
                .frame(height: 64).frame(maxWidth: .infinity)
                .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .strokeBorder(selected ? Color.accentColor : Color.primary.opacity(0.12), lineWidth: selected ? 2 : 0.5)
                }
                Text(title).font(.caption).lineLimit(1).truncationMode(.tail)
                    .foregroundStyle(selected ? Color.primary : Color.secondary)
                if let note {
                    Text(note).font(.caption2).lineLimit(1).truncationMode(.tail).foregroundStyle(.tertiary)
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
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.25), style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
                    .overlay { Image(systemName: "plus").font(.title3).foregroundStyle(.secondary) }
                    .frame(height: 64)
                Text("Import .cube…").font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("Add a 3D or 1D color lookup table in the .cube format, as Photoshop, Lightroom and DaVinci Resolve save them")
    }

    private func pick(_ recipe: ColorLook.Recipe) {
        var value = settings
        value.look = recipe.id
        value.importedName = nil
        value.table = nil
        value.tableFile = nil
        value.skinProtection = recipe.protection
        settings = value
    }

    private func pick(_ entry: ColorLookLibrary.Entry) {
        do { use(try ColorLookLibrary.table(entry), name: entry.name) }
        catch { importError = error.localizedDescription }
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
        do {
            let added = try ColorLookLibrary.add(url)
            library = ColorLookLibrary.entries()
            use(added.table, name: added.entry.name)
            Task { await makeThumbnails() }
        } catch {
            importError = error.localizedDescription
        }
    }

    /// Every look, and every imported table, on a small copy of the picture, worked out off the main thread.
    private func makeThumbnails() async {
        let entries = ColorLookLibrary.entries()
        library = entries
        guard let source else { return }
        let made = await Task.detached(priority: .userInitiated) { Self.thumbnails(of: source, entries: entries) }.value
        guard !Task.isCancelled else { return }
        thumbnails = made
    }

    /// `source` about 200 pixels across under every built-in look, keyed by its id, and under each of `entries`.
    nonisolated static func thumbnails(of source: CGImage, entries: [ColorLookLibrary.Entry]) -> [String: CGImage] {
        guard let small = try? PortraitPixels.scaled(source, by: min(1, 200 / CGFloat(max(source.width, source.height)))) else { return [:] }
        var result: [String: CGImage] = [:]
        for recipe in ColorLook.recipes {
            var look = ColorLookSettings()
            look.look = recipe.id
            look.skinProtection = recipe.protection
            result[recipe.id] = try? ColorLook.apply(look, to: small)
        }
        for entry in entries {
            guard let table = try? ColorLookLibrary.table(entry) else { continue }
            var look = ColorLookSettings()
            look.look = ColorLook.importedID
            look.table = table
            look.skinProtection = 0
            result[key(entry)] = try? ColorLook.apply(look, to: small)
        }
        return result
    }
}
