import Foundation
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers

extension UTType {
    static let compositorProject = UTType(exportedAs: "com.compositor.project", conformingTo: .package)
    nonisolated static let photoshopImage = UTType(importedAs: "com.adobe.photoshop-image")
    nonisolated static let photoshopLargeImage = UTType(importedAs: "com.adobe.photoshop-large-image")
    static let importableImages: [UTType] = [.jpeg, .png, .gif, .heic, .heif, .tiff, .webP, .openEXR, .radianceHDR, .photoshopImage,
                                             .photoshopLargeImage, .rawImage, .svg, .pdf]
    /// OpenEXR, the format renders (Blender's among them) keep light brighter than white in.
    static let openEXR = UTType("com.ilm.openexr-image") ?? .image
    /// Radiance HDR (.hdr), the usual format for HDRI panoramas.
    static let radianceHDR = UTType("public.radiance") ?? .image
}

nonisolated struct ProjectManifest: Codable, Sendable {
    /// The format version new saves write when they need it: 25 brought Color Lookup layers and Bloom / Glow's threshold,
    /// 26 Liquify layers, 28 Camera Raw layers and curves whose ends are moved in (27 is the GIF branch's own), 29
    /// vertical text, 30 Bloom / Glow's Light Sources style, 31 Camera Raw masks of a part of people and point colors'
    /// Uniformity, 32 those masks of beards, glasses and clothes and ones kept to one person, 33 Camera Raw's Skin Tone,
    /// 34 the same for several people in one layer, and 35 Lighting Effects layers. A project is saved at the earliest version
    /// that has what it holds (24 when none of those), which builds from before the later ones open.
    static let current = 35
    static let beforeVersion25 = 24
    static let beforeVersion26 = 25
    static let beforeVersion28 = 26
    static let beforeVersion29 = 28
    static let beforeVersion30 = 29
    static let beforeVersion31 = 30
    static let beforeVersion32 = 31
    static let beforeVersion33 = 32
    static let beforeVersion34 = 33
    static let beforeVersion35 = 34
    /// Every version `load` accepts: each one a release has written (1 through `current`), 27 from the GIF branch's own
    /// builds among them. Leaving out 15 and 16 once locked out projects saved by 1.5.4 and 1.5.5.
    /// The package-header and manifest checks both read this, so they can't drift apart when `current` is bumped.
    static let supported = Set(1...current)

    var format = "com.compositor.project"
    var version = ProjectManifest.current
    var colorSpace = "sRGB"
    var resolution: Double? = nil // Older version-1 projects default to 72 pixels/inch.
    let documentID: UUID
    let width: Int
    let height: Int
    let activeLayerID: UUID?
    var layers: [ProjectLayerRecord]
    /// Alignment guides. Missing on versions 1–7.
    var guides: [CanvasGuide]? = nil
    /// The camera data of the first photo imported. Not gated on the version: older builds ignore it.
    var photo: PhotoMetadata? = nil
}

nonisolated struct ProjectLayerRecord: Codable, Sendable {
    let id: UUID
    let name: String
    var isVisible: Bool
    var transform: LayerTransform
    let imageFile: String?
    var parentID: UUID? = nil
    var isGroup: Bool? = nil
    var opacity: Double? = nil
    var blendMode: LayerBlendMode? = nil
    var maskFile: String? = nil
    var maskEnabled: Bool? = nil
    var maskSourceID: UUID? = nil
    var adjustment: LayerAdjustment? = nil
    /// A mask moved apart from its layer: where it sits on the document.
    var maskPlacement: LayerTransform? = nil
    /// Nil (older projects) is linked.
    var maskLinked: Bool? = nil
    /// A shape layer's shape, drawn again when the layer is scaled. Older versions ignore it and keep the pixels.
    var shape: LayerShapeStyle? = nil
    /// The stroke and drop shadow drawn around the layer.
    var effects: LayerEffects? = nil
    var text: LayerTextStyle? = nil
    /// The embedded animation and masks scoped to individual frames. Missing before version 27.
    var gif: ProjectGIFRecord? = nil
    var movie: MovieLink? = nil
}

nonisolated struct ProjectGIFRecord: Codable, Sendable {
    let sourceFile: String
    let selectedFrameIndex: Int
    var geometry: GIFFrameGeometry? = nil
    var framePixels: [ProjectGIFPixelsRecord] = []
    var deletedFrameIndices: [Int] = []
    var frameOrder: [GIFFrameReference]? = nil
    var timing: ProjectGIFTimingRecord? = nil

    init(sourceFile: String, selectedFrameIndex: Int, geometry: GIFFrameGeometry? = nil,
         framePixels: [ProjectGIFPixelsRecord] = [],
         deletedFrameIndices: [Int] = [], frameOrder: [GIFFrameReference]? = nil, timing: ProjectGIFTimingRecord? = nil) {
        self.sourceFile = sourceFile
        self.selectedFrameIndex = selectedFrameIndex
        self.geometry = geometry
        self.framePixels = framePixels
        self.deletedFrameIndices = deletedFrameIndices
        self.frameOrder = frameOrder
        self.timing = timing
    }

    private enum CodingKeys: String, CodingKey { case sourceFile, selectedFrameIndex, geometry, framePixels, deletedFrameIndices, frameOrder, timing }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        sourceFile = try values.decode(String.self, forKey: .sourceFile)
        selectedFrameIndex = try values.decode(Int.self, forKey: .selectedFrameIndex)
        geometry = try values.decodeIfPresent(GIFFrameGeometry.self, forKey: .geometry)
        framePixels = try values.decodeIfPresent([ProjectGIFPixelsRecord].self, forKey: .framePixels) ?? []
        deletedFrameIndices = try values.decodeIfPresent([Int].self, forKey: .deletedFrameIndices) ?? []
        frameOrder = try values.decodeIfPresent([GIFFrameReference].self, forKey: .frameOrder)
        timing = try values.decodeIfPresent(ProjectGIFTimingRecord.self, forKey: .timing)
    }
}

nonisolated struct ProjectGIFTimingRecord: Codable, Sendable {
    var mode: GIFDelayMode
    var uniformDelay: TimeInterval
    var frameDelays: [ProjectGIFDelayRecord]

    init(_ timing: GIFFrameTiming) {
        mode = timing.mode
        uniformDelay = timing.uniformDelay
        frameDelays = timing.frameDelays.keys.sorted().map { ProjectGIFDelayRecord(index: $0, duration: timing.frameDelays[$0]!) }
    }

    var frameTiming: GIFFrameTiming {
        var timing = GIFFrameTiming(mode: mode, uniformDelay: uniformDelay)
        for record in frameDelays { timing.frameDelays[record.index] = record.duration }
        return timing
    }

    var isValid: Bool {
        frameDelays.count <= GIFTimelineLimits.maxFrames && frameTiming.isValid
            && Set(frameDelays.map(\.index)).count == frameDelays.count
            && frameDelays.allSatisfy { (0..<GIFTimelineLimits.frameIdentityLimit).contains($0.index) }
    }
}

extension ProjectManifest {
    /// `name` as a project takes a layer's: never blank, and no longer than 16,384 bytes. A file's name for a layer, or a
    /// file named with nothing but spaces, goes through this before it becomes one, or the work couldn't be saved.
    nonisolated static func layerName(_ name: String) -> String {
        func isBlank(_ name: String) -> Bool { name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        var kept = name
        if name.utf8.count > 16_384 {
            var scalars = String.UnicodeScalarView(), bytes = 0
            for scalar in name.unicodeScalars {
                bytes += UTF8.width(scalar)
                guard bytes <= 16_384 else { break }
                scalars.append(scalar)
            }
            kept = String(scalars)
        }
        return isBlank(kept) ? String(localized: "Layer") : kept
    }
}

nonisolated struct ProjectGIFDelayRecord: Codable, Sendable {
    let index: Int
    let duration: TimeInterval
}

nonisolated struct ProjectGIFPixelsRecord: Codable, Sendable {
    let index: Int
    let imageFile: String
}

nonisolated struct ProjectSnapshot: @unchecked Sendable {
    // Snapshot dictionaries are value copies; their CGImages and GIF sources are immutable across actors.
    let manifest: ProjectManifest
    let images: [UUID: ImportedImage]
    var masks: [UUID: ImportedImage] = [:]
    var animations: [UUID: GIFAnimation] = [:]
    /// What Crop, Canvas Size or Image Size did to the canvas, in the snapshot it returns (see `CanvasPlace`). Not saved.
    var move: CanvasMove?
}

nonisolated enum ProjectError: LocalizedError {
    case invalid, version(Int), missingImage, tooLarge, encode
    /// A layer, by its name, has a value that can't be used: which, as the way to it in the layer's record.
    case invalidValue(layer: String, field: String)
    /// Its Liquify layers' grids have this many cells between them.
    case liquifyTooLarge(Int)
    var errorDescription: String? {
        switch self {
        case .invalid: String(localized: "This is not a valid Compositor project, or its metadata is damaged.")
        case .invalidValue(let layer, let field): String(localized: "This is not a valid Compositor project: its layer “\(String(layer.prefix(80)))” has a value that can’t be used, “\(field)”.")
        case .version(let version): String(localized: "This project uses format version \(version). This app supports versions 1–\(ProjectManifest.current).")
        case .missingImage: String(localized: "An image inside the project is missing or damaged. The current document has not been replaced.")
        case .tooLarge: String(localized: "This project exceeds the supported canvas, layer, file-size, or \(DocumentLimits.documentBudgetMegapixels)-megapixel document limit.")
        case .encode: String(localized: "An image could not be saved. The previous project has not been replaced.")
        case .liquifyTooLarge(let cells): String(localized: "This project’s Liquify layers take up \(cells * 8 / 1_000_000) MB, and a project’s can take up \(DocumentLimits.liquifyCellBudget * 8 / 1_000_000) MB.")
        }
    }
}

actor ProjectStore {
    static let shared = ProjectStore()
    private struct Header: Decodable {
        let format: String
        let version: Int
    }

    /// A project checked against the limits and taken apart into its package's files, its pixels not yet encoded.
    nonisolated struct Package: Sendable {
        let metadata: Data
        let layerFiles: [LayerFile]
        /// Files of the images folder that are ready as they are: a GIF's source, a Color Lookup layer's table.
        let others: [String: Data]
    }

    func package(_ snapshot: ProjectSnapshot) throws -> Package {
        var manifest = snapshot.manifest
        // An imported Color Lookup table goes in a file of its own. Without anything version 25 brought, the project
        // keeps the version before it, so older builds still open it.
        var needsVersion25 = manifest.layers.contains { $0.adjustment?.filterLayerSettings?.bloomThreshold != nil }
        for index in manifest.layers.indices {
            guard var adjustment = manifest.layers[index].adjustment,
                  adjustment.kind == .colorLookup || adjustment.colorLookSettings != nil else { continue }
            needsVersion25 = true
            if var look = adjustment.colorLookSettings {
                look.tableFile = look.isImported && look.table != nil ? "\(manifest.layers[index].id.uuidString).cube" : nil
                adjustment.colorLookSettings = look
                manifest.layers[index].adjustment = adjustment
            }
        }
        // A liquify layer's brush moves go in a file of their own.
        var needsVersion26 = false
        for index in manifest.layers.indices {
            guard var adjustment = manifest.layers[index].adjustment, adjustment.kind == .liquify else { continue }
            needsVersion26 = true
            if var settings = adjustment.liquifySettings {
                settings.fieldFile = settings.brush == nil ? nil : "\(manifest.layers[index].id.uuidString).liquify"
                adjustment.liquifySettings = settings
                manifest.layers[index].adjustment = adjustment
            }
        }
        // What a lighting layer read in the picture under it goes in a file of its own.
        var needsVersion35 = false
        for index in manifest.layers.indices {
            guard var adjustment = manifest.layers[index].adjustment, adjustment.kind == .lighting else { continue }
            needsVersion35 = true
            if var settings = adjustment.lightingSettings {
                settings.analysisFile = settings.analysis == nil ? nil : "\(manifest.layers[index].id.uuidString).lighting"
                adjustment.lightingSettings = settings
                manifest.layers[index].adjustment = adjustment
            }
        }
        let needsVersion28 = manifest.layers.contains { $0.adjustment?.needsVersion28 == true }
        let needsVersion29 = manifest.layers.contains { $0.text?.isVertical == true }
        let needsVersion30 = manifest.layers.contains { $0.adjustment?.filterLayerSettings?.bloomStyle != nil }
        let needsVersion31 = manifest.layers.contains { $0.adjustment?.needsVersion31 == true }
        let needsVersion32 = manifest.layers.contains { $0.adjustment?.needsVersion32 == true }
        let needsVersion33 = manifest.layers.contains { $0.adjustment?.needsVersion33 == true }
        let needsVersion34 = manifest.layers.contains { $0.adjustment?.needsVersion34 == true }
        if manifest.version == ProjectManifest.current, !needsVersion35 {
            manifest.version = needsVersion34 ? ProjectManifest.beforeVersion35
                : needsVersion33 ? ProjectManifest.beforeVersion34
                : needsVersion32 ? ProjectManifest.beforeVersion33
                : needsVersion31 ? ProjectManifest.beforeVersion32
                : needsVersion30 ? ProjectManifest.beforeVersion31
                : needsVersion29 ? ProjectManifest.beforeVersion30
                : needsVersion28 ? ProjectManifest.beforeVersion29
                : needsVersion26 ? ProjectManifest.beforeVersion28
                : needsVersion25 ? ProjectManifest.beforeVersion26 : ProjectManifest.beforeVersion25
        }
        try validate(manifest)
        let animatedIDs = Set(manifest.layers.filter { $0.gif != nil }.map(\.id))
        guard Set(snapshot.animations.keys) == animatedIDs else { throw ProjectError.invalid }
        var others: [String: Data] = [:]
        var pixels = 0, maskPixels = 0
        var gifBytes = 0, thumbnailPixels = 0
        var layerFiles: [LayerFile] = []
        for layer in manifest.layers {
            if let look = layer.adjustment?.colorLookSettings, let file = look.tableFile, let table = look.table {
                others[file] = ColorLook.cubeFile(table, title: look.importedName)
            }
            if let settings = layer.adjustment?.liquifySettings, let file = settings.fieldFile, let brush = settings.brush {
                others[file] = try brush.fileData()
            }
            if let settings = layer.adjustment?.lightingSettings, let file = settings.analysisFile, let analysis = settings.analysis {
                others[file] = try analysis.fileData()
            }
          for isMask in [false, true] {
            guard let filename = isMask ? layer.maskFile : layer.imageFile else { continue }
            guard let asset = (isMask ? snapshot.masks : snapshot.images)[layer.id] else { throw ProjectError.missingImage }
            if isMask {
                guard LayerMask.isValid(asset.image) else { throw ProjectError.invalid }
                try checkSize(width: asset.image.width, height: asset.image.height, used: &maskPixels)
            } else { try checkSize(width: asset.image.width, height: asset.image.height, used: &pixels) }
            if layer.gif != nil, !isMask, asset.deep != nil { throw ProjectError.invalid }
            layerFiles.append(LayerFile(name: filename, asset: asset, isMask: isMask))
          }
            guard let gif = layer.gif else { continue }
            guard let animation = snapshot.animations[layer.id], let image = snapshot.images[layer.id]?.image else {
                throw ProjectError.missingImage
            }
            try validateAnimation(animation, record: gif, image: image)
            try checkGIFBudget(animation.source, bytes: &gifBytes, thumbnails: &thumbnailPixels)
            others[gif.sourceFile] = animation.source.data
            for record in gif.framePixels {
                guard let asset = animation.framePixels[record.index] else { throw ProjectError.missingImage }
                try checkSize(width: asset.image.width, height: asset.image.height, used: &pixels)
                layerFiles.append(LayerFile(name: record.imageFile, asset: asset, isMask: false))
            }
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let metadata = try encoder.encode(manifest)
        guard metadata.count <= 4 * 1024 * 1024 else { throw ProjectError.tooLarge }
        return Package(metadata: metadata, layerFiles: layerFiles, others: others)
    }

    func save(_ snapshot: ProjectSnapshot, to url: URL, quickLook: QuickLookImages? = nil) throws {
        let project = try package(snapshot)
        var images = project.others.mapValues { FileWrapper(regularFileWithContents: $0) }
        for (name, data) in try encode(project.layerFiles) { images[name] = FileWrapper(regularFileWithContents: data) }
        var contents = [
            "manifest.json": FileWrapper(regularFileWithContents: project.metadata),
            "images": FileWrapper(directoryWithFileWrappers: images)
        ]
        // Quick Look's Space-bar preview reads this by name; loading ignores it.
        if let quickLook {
            contents["QuickLook"] = FileWrapper(directoryWithFileWrappers: [
                "Preview.jpg": FileWrapper(regularFileWithContents: quickLook.preview),
            ])
        }
        let package = FileWrapper(directoryWithFileWrappers: contents)
        var coordinationError: NSError?
        var writeError: Error?
        NSFileCoordinator().coordinate(writingItemAt: url, options: .forReplacing, error: &coordinationError) { destination in
            do {
                // Foundation stages a sibling package and atomically replaces the
                // destination only once the complete package has been written.
                let marks = FileMarks(of: destination)
                try package.write(to: destination, options: .atomic, originalContentsURL: nil)
                marks?.put(on: destination)
            } catch { writeError = error }
        }
        if let error = coordinationError ?? writeError as NSError? { throw error }
    }

    /// A layer's image or mask, or an edited GIF frame, to be saved.
    nonisolated struct LayerFile: Sendable {
        let name: String
        let asset: ImportedImage
        let isMask: Bool
        var pixels: Int { asset.image.width * asset.image.height }

        func encoded() throws -> Data {
            // A 16-bit or HDR layer saves its full pixels; `image` is only their dithered copy.
            var image = isMask ? asset.image : try DeepLayer.flattened(asset) ?? asset.image
            // A painted layer's pieces are drawn together for this file only: reading its `image` would leave the whole grid
            // in memory for as long as it's the document's.
            if image === asset.image, let raster = asset.raster, !raster.hasMaterializedPixels {
                let drawn = try BrushRaster.context(width: raster.width, height: raster.height, mask: raster.isMask)
                raster.draw(in: CGRect(x: 0, y: 0, width: raster.width, height: raster.height), context: drawn)
                guard let whole = drawn.makeImage() else { throw ProjectError.encode }
                image = whole
            }
            // An HDR layer saves as OpenEXR, which keeps light brighter than white (`ImportedImage.file(for:)`).
            let type = !isMask && name.hasSuffix(".exr") ? UTType.openEXR : .png
            // A small one is quick either way.
            if type == .png, pixels >= 1 << 20, let file = LayerPNG.encode(image) {
                guard file.count <= 512 * 1024 * 1024 else { throw ProjectError.tooLarge }
                return file
            }
            let data = NSMutableData()
            guard let destination = CGImageDestinationCreateWithData(data, type.identifier as CFString, 1, nil) else {
                throw ProjectError.encode
            }
            CGImageDestinationAddImage(destination, image, nil)
            guard CGImageDestinationFinalize(destination) else { throw ProjectError.encode }
            guard data.length <= 512 * 1024 * 1024 else { throw ProjectError.tooLarge }
            return data as Data
        }
    }

    /// The pixels a file was made from. They're held weakly, so this keeps no layer's pixels alive; and as an image never
    /// changes, the same one means the same file.
    nonisolated struct PixelIdentity {
        private(set) weak var image: CGImage?
        private weak var deep: CGImage?
        private weak var raster: RasterSnapshot?
        private let isDeep: Bool, isRaster: Bool

        init(_ asset: ImportedImage) {
            image = asset.image
            deep = asset.deep
            raster = asset.raster
            isDeep = asset.deep != nil
            isRaster = asset.raster != nil
        }
        func matches(_ asset: ImportedImage) -> Bool {
            image === asset.image && deep === asset.deep && raster === asset.raster
                && isDeep == (asset.deep != nil) && isRaster == (asset.raster != nil)
        }
    }
    /// A layer's file as last saved.
    private struct SavedFile {
        let pixels: PixelIdentity
        let data: Data
    }
    /// Most saves follow a change to a layer or two: the others' files go out again as they were, not compressed anew.
    private var savedFiles: [String: SavedFile] = [:]
    /// The most those files may take up: 256 MB on a Mac with 16 GB.
    private static let savedFilesLimit = Int(ProcessInfo.processInfo.physicalMemory / 64)

    /// The files' contents by name, the layers changed since they were last saved compressed several at once.
    private func encode(_ files: [LayerFile]) throws -> [String: Data] {
        var result: [String: Data] = [:]
        var changed: [LayerFile] = []
        for file in files {
            if let saved = savedFiles[file.name], saved.pixels.matches(file.asset) { result[file.name] = saved.data }
            else { changed.append(file) }
        }
        let made = try ParallelWork.map(changed, pixels: changed.map(\.pixels).max() ?? 0) { try $0.encoded() }
        for (file, data) in zip(changed, made) { result[file.name] = data }
        // This project's files first; then others', while there's room and their pixels are still in use.
        var kept: [String: SavedFile] = [:]
        var bytes = 0
        func keep(_ name: String, _ file: SavedFile) {
            guard kept[name] == nil, bytes + file.data.count <= Self.savedFilesLimit else { return }
            kept[name] = file
            bytes += file.data.count
        }
        for file in files { if let data = result[file.name] { keep(file.name, SavedFile(pixels: PixelIdentity(file.asset), data: data)) } }
        for (name, file) in savedFiles where file.pixels.image != nil { keep(name, file) }
        savedFiles = kept
        return result
    }

    func load(from url: URL) throws -> ProjectSnapshot {
        var coordinationError: NSError?
        var result: Result<ProjectSnapshot, Error>?
        NSFileCoordinator().coordinate(readingItemAt: url, options: .withoutChanges, error: &coordinationError) { source in
            result = Result { try readPackage(source) }
        }
        if let coordinationError { throw coordinationError }
        guard let result else { throw ProjectError.invalid }
        return try result.get()
    }

    private func readPackage(_ url: URL) throws -> ProjectSnapshot {
        guard try url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true else { throw ProjectError.invalid }
        let metadataURL = url.appendingPathComponent("manifest.json")
        try checkFile(metadataURL, inside: url, maximumBytes: 4 * 1024 * 1024)
        var manifest: ProjectManifest
        let metadata = try Data(contentsOf: metadataURL)
        let header: Header
        do { header = try JSONDecoder().decode(Header.self, from: metadata) }
        catch { throw ProjectError.invalid }
        guard header.format == "com.compositor.project" else { throw ProjectError.invalid }
        guard ProjectManifest.supported.contains(header.version) else { throw ProjectError.version(header.version) }
        do { manifest = try JSONDecoder().decode(ProjectManifest.self, from: metadata) }
        catch { throw Self.refusal(error, of: metadata) }
        try validate(manifest)
        var images: [UUID: ImportedImage] = [:]
        var masks: [UUID: ImportedImage] = [:]
        var animations: [UUID: GIFAnimation] = [:]
        var pixels = 0, maskPixels = 0
        var gifBytes = 0, thumbnailPixels = 0
        var layerFiles: [StoredFile] = []
        for layer in manifest.layers {
          for isMask in [false, true] {
            guard let filename = isMask ? layer.maskFile : layer.imageFile else { continue }
            let file = url.appendingPathComponent("images").appendingPathComponent(filename)
            try checkFile(file, inside: url, maximumBytes: 512 * 1024 * 1024)
            // Only what the file says of itself, to add up the sizes before any pixels are decoded.
            let exr = !isMask && filename.hasSuffix(".exr")
            guard !exr || manifest.version >= 13, let source = CGImageSourceCreateWithURL(file as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
                  let (width, height, _) = Self.header(of: source, isMask: isMask, isEXR: exr, version: manifest.version) else {
                throw ProjectError.missingImage
            }
            if isMask { try checkSize(width: width, height: height, used: &maskPixels) }
            else { try checkSize(width: width, height: height, used: &pixels) }
            layerFiles.append(StoredFile(layer: layer.id, name: layer.name, url: file, width: width, height: height, isMask: isMask, isEXR: exr))
          }
        }
        let version = manifest.version
        let assets = try ParallelWork.map(layerFiles, pixels: layerFiles.map { $0.width * $0.height }.max() ?? 0) {
            try Self.read($0, version: version)
        }
        for (file, asset) in zip(layerFiles, assets) {
            if file.isMask { masks[file.layer] = asset } else { images[file.layer] = asset }
        }
        for layer in manifest.layers {
            guard let gif = layer.gif else { continue }
            if images[layer.id]?.deep != nil { throw ProjectError.invalid }
            let file = url.appendingPathComponent("images").appendingPathComponent(gif.sourceFile)
            let byteCount = try checkFile(file, inside: url, maximumBytes: GIFSource.byteLimit)
            guard byteCount <= GIFSource.totalByteLimit - gifBytes else { throw ProjectError.tooLarge }
            let source: GIFSource
            do { source = try GIFDecoder.source(Data(contentsOf: file), name: layer.name) }
            catch ImageImportError.tooLarge { throw ProjectError.tooLarge }
            catch ImageImportError.tooManyFrames { throw ProjectError.tooLarge }
            catch { throw ProjectError.missingImage }
            var animation = GIFAnimation(source: source, selectedFrameIndex: gif.selectedFrameIndex, geometry: gif.geometry)
            animation.deletedFrameIndices = Set(gif.deletedFrameIndices)
            animation.frameOrder = gif.frameOrder
            animation.timing = gif.timing?.frameTiming ?? GIFFrameTiming()
            guard let image = images[layer.id]?.image else { throw ProjectError.missingImage }
            for record in gif.framePixels {
                let pixelsFile = url.appendingPathComponent("images").appendingPathComponent(record.imageFile)
                try checkFile(pixelsFile, inside: url, maximumBytes: 512 * 1024 * 1024)
                animation.framePixels[record.index] = try readPNG(pixelsFile, name: layer.name, isMask: false, used: &pixels)
            }
            try validateAnimation(animation, record: gif, image: image)
            try checkGIFBudget(source, bytes: &gifBytes, thumbnails: &thumbnailPixels)
            animations[layer.id] = animation
        }
        // Imported Color Lookup tables, each the .cube file its layer names.
        for index in manifest.layers.indices {
            guard let file = manifest.layers[index].adjustment?.colorLookSettings?.tableFile else { continue }
            let tableURL = url.appendingPathComponent("images").appendingPathComponent(file)
            try checkFile(tableURL, inside: url, maximumBytes: 64 * 1024 * 1024)
            do { manifest.layers[index].adjustment?.colorLookSettings?.table = try ColorLook.readCube(Data(contentsOf: tableURL)).table }
            catch { throw ProjectError.missingImage }
        }
        // Liquify layers' brush moves, and what each layer draws, made from them.
        for index in manifest.layers.indices {
            guard var settings = manifest.layers[index].adjustment?.liquifySettings else { continue }
            var brush: LiquifyField?
            if let file = settings.fieldFile {
                let fieldURL = url.appendingPathComponent("images").appendingPathComponent(file)
                try checkFile(fieldURL, inside: url, maximumBytes: 64 * 1024 * 1024)
                do { brush = try LiquifyField.read(Data(contentsOf: fieldURL)) }
                catch { throw ProjectError.missingImage }
                guard brush?.columns == settings.columns, brush?.rows == settings.rows else { throw ProjectError.invalid }
            }
            settings.setBrush(brush)
            manifest.layers[index].adjustment?.liquifySettings = settings
        }
        // What lighting layers read in their pictures.
        for index in manifest.layers.indices {
            guard let file = manifest.layers[index].adjustment?.lightingSettings?.analysisFile else { continue }
            let analysisURL = url.appendingPathComponent("images").appendingPathComponent(file)
            try checkFile(analysisURL, inside: url, maximumBytes: LightingAnalysis.byteLimit)
            do { manifest.layers[index].adjustment?.lightingSettings?.analysis = try LightingAnalysis.read(Data(contentsOf: analysisURL)) }
            catch { throw ProjectError.missingImage }
        }
        return ProjectSnapshot(manifest: manifest, images: images, masks: masks, animations: animations)
    }

    /// A layer's image or mask in a package being opened.
    private struct StoredFile {
        let layer: UUID
        let name: String
        let url: URL
        let width: Int, height: Int
        let isMask: Bool, isEXR: Bool
    }

    /// The size and bits a channel of a layer's file, nil when it isn't one this format version holds.
    private static func header(of source: CGImageSource, isMask: Bool, isEXR: Bool, version: Int) -> (width: Int, height: Int, depth: Int)? {
        guard CGImageSourceGetType(source) as String? == (isEXR ? UTType.openEXR : .png).identifier,
              CGImageSourceGetCount(source) == 1,
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int,
              // 16-bit layer images from version 12; masks stay 8-bit.
              case let depth = properties[kCGImagePropertyDepth] as? Int ?? 8,
              isEXR || depth <= 8 || (depth == 16 && !isMask && version >= 12) else { return nil }
        return (width, height, depth)
    }

    private static func read(_ file: StoredFile, version: Int) throws -> ImportedImage {
        // Decoded from the file's bytes in memory, not from the file: an image made from a file source stays tied
        // to it, and the next save replaces that file (ImageIO: "mmapped file changed"), so an image kept for undo
        // could later read someone else's pixels.
        let bytes = try Data(contentsOf: file.url)
        // Its size is still the one that was counted, should something have replaced the file since.
        guard let source = CGImageSourceCreateWithData(bytes as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
              let (width, height, depth) = header(of: source, isMask: file.isMask, isEXR: file.isEXR, version: version),
              width == file.width, height == file.height,
              let image = CGImageSourceCreateImageAtIndex(source, 0,
                [kCGImageSourceShouldCacheImmediately: true] as CFDictionary),
              let thumbnail = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceThumbnailMaxPixelSize: 96,
                kCGImageSourceShouldCacheImmediately: true
              ] as CFDictionary) else { throw ProjectError.missingImage }
        if file.isMask, !LayerMask.isValid(image) { throw ProjectError.invalid }
        if file.isEXR { return try DeepLayer.wideAsset(image, name: file.name) }
        if depth == 16 { return try DeepLayer.asset(image, name: file.name) }
        if file.isMask { return ImportedImage(image: image, thumbnail: thumbnail, name: file.name) }
        // A PNG decodes with straight alpha, or none; the brush and the canvas work in premultiplied pixels, and
        // converting each tile a stroke touched made painting on an opened project's layers chug. Converted
        // once here, into the layout an imported image or a new layer has.
        guard let standard = try BrushRaster.copy(image).makeImage() else { throw ProjectError.missingImage }
        return ImportedImage(image: standard, thumbnail: thumbnail, name: file.name)
    }

    /// Why a manifest couldn't be read: the layer and its value, when it's one of those.
    private static func refusal(_ error: Error, of metadata: Data) -> ProjectError {
        guard let error = error as? DecodingError, case let path = EditorAutomation.decodingPath(of: error), path.count > 2,
              path[0].stringValue == "layers", let index = path[1].intValue,
              let layers = (try? JSONSerialization.jsonObject(with: metadata) as? [String: Any])?["layers"] as? [Any], layers.indices.contains(index),
              let name = (layers[index] as? [String: Any])?["name"] as? String else { return .invalid }
        return .invalidValue(layer: name, field: path.dropFirst(2).map(\.stringValue).joined(separator: "."))
    }

    private func validate(_ manifest: ProjectManifest) throws {
        guard manifest.format == "com.compositor.project" else { throw ProjectError.invalid }
        guard ProjectManifest.supported.contains(manifest.version) else { throw ProjectError.version(manifest.version) }
        guard manifest.colorSpace == "sRGB" else { throw ProjectError.invalid }
        if let resolution = manifest.resolution {
            guard resolution.isFinite, (1...9600).contains(resolution) else { throw ProjectError.invalid }
        }
        guard (1...DocumentLimits.maxSide).contains(manifest.width), (1...DocumentLimits.maxSide).contains(manifest.height),
              manifest.layers.count <= 10_000 else { throw ProjectError.tooLarge }
        for layer in manifest.layers {
            if let movie = layer.movie {
                guard manifest.version >= 23, layer.imageFile != nil, layer.isGroup != true, layer.gif == nil,
                      movie.duration.isFinite, movie.duration > 0, (0...movie.duration).contains(movie.seconds) else { throw ProjectError.invalid }
            }
            if layer.shape?.smoothing == true {
                guard manifest.version >= 14 else { throw ProjectError.invalid }
            }
            if layer.effects?.fill != nil {
                guard manifest.version >= 24 else { throw ProjectError.invalid }
            }
            if let gif = layer.gif {
                let identityLimit = manifest.version >= 17 ? GIFTimelineLimits.frameIdentityLimit : GIFTimelineLimits.maxFrames
                guard manifest.version >= 17, layer.imageFile != nil, layer.isGroup != true,
                      layer.adjustment == nil, layer.text == nil, layer.shape == nil,
                      gif.sourceFile == "\(layer.id.uuidString).gif",
                      (0..<identityLimit).contains(gif.selectedFrameIndex),
                      gif.geometry.map(\.isValid) ?? true else { throw ProjectError.invalid }
                var indices = Set<Int>()
                guard gif.deletedFrameIndices.isEmpty || manifest.version >= 17,
                      gif.deletedFrameIndices.count <= GIFTimelineLimits.maxFrames else { throw ProjectError.invalid }
                for index in gif.deletedFrameIndices {
                    guard (0..<GIFTimelineLimits.maxFrames).contains(index), indices.insert(index).inserted else {
                        throw ProjectError.invalid
                    }
                }
                indices.removeAll()
                if let order = gif.frameOrder {
                    guard manifest.version >= 17, !order.isEmpty, order.count <= GIFTimelineLimits.maxFrames else {
                        throw ProjectError.invalid
                    }
                    for frame in order {
                        guard (0..<identityLimit).contains(frame.index), indices.insert(frame.index).inserted,
                              (0..<GIFTimelineLimits.maxFrames).contains(frame.sourceIndex) else { throw ProjectError.invalid }
                    }
                    indices.removeAll()
                }
                if let timing = gif.timing {
                    guard manifest.version >= 17, timing.isValid else { throw ProjectError.invalid }
                }
                guard gif.framePixels.count <= GIFTimelineLimits.maxFrames else { throw ProjectError.invalid }
                indices.removeAll()
                for pixels in gif.framePixels {
                    guard (0..<identityLimit).contains(pixels.index), indices.insert(pixels.index).inserted,
                          pixels.imageFile == "\(layer.id.uuidString).frame-\(pixels.index).png" else { throw ProjectError.invalid }
                }
            }
            // A line's dashes and caps arrived in version 15, and only lines have them.
            if let shape = layer.shape, shape.lineStyle != nil || shape.lineCap != nil {
                guard manifest.version >= 15, shape.kind == .line else { throw ProjectError.invalid }
            }
            // A rectangle or ellipse's inside stroke arrived in version 22, and only those shapes have one.
            if let shape = layer.shape,
               shape.strokeWidth != nil || shape.strokeRed != nil || shape.strokeGreen != nil || shape.strokeBlue != nil {
                guard manifest.version >= 22, shape.kind == .rectangle || shape.kind == .ellipse,
                      let width = shape.strokeWidth, width.isFinite, width > 0, width <= 5000,
                      let red = shape.strokeRed, let green = shape.strokeGreen, let blue = shape.strokeBlue,
                      red.isFinite, green.isFinite, blue.isFinite,
                      (0...1).contains(red), (0...1).contains(green), (0...1).contains(blue) else { throw ProjectError.invalid }
            }
            if let text = layer.text {
                // Per-letter colors arrived in version 10, per-letter faces in version 11, vertical text in version 29.
                guard text.isValid,
                      !text.isVertical || manifest.version >= 29,
                      text.colorRuns == nil || manifest.version >= 10,
                      text.fontRuns == nil || manifest.version >= 11,
                      layer.imageFile != nil, layer.isGroup != true, layer.adjustment == nil else { throw ProjectError.invalid }
            }
            if let adjustment = layer.adjustment {
                guard manifest.version >= 7, layer.isGroup != true, layer.imageFile == nil else { throw ProjectError.invalid }
                if let path = EditorAutomation.invalidPath(in: adjustment) { throw ProjectError.invalidValue(layer: layer.name, field: "adjustment." + path) }
                if adjustment.kind == .gaussianBlur || adjustment.kind == .motionBlur || adjustment.kind == .addNoise {
                    guard manifest.version >= 9 else { throw ProjectError.invalid }
                }
                // Progressive Blur, Bloom / Glow and RGB Split layers arrived in version 16.
                if [.progressiveBlur, .bloomGlow, .rgbSplit].contains(adjustment.kind) || adjustment.filterLayerSettings != nil {
                    guard manifest.version >= 16 else { throw ProjectError.invalid }
                }
                // Vignette, Lens Effects and Tonal Contrast layers arrived in version 18.
                let filterLayer = adjustment.filterLayerSettings
                if [.vignette, .lensEffects, .tonalContrast].contains(adjustment.kind)
                    || filterLayer?.vignette != nil || filterLayer?.tonal != nil || filterLayer?.lens != nil {
                    guard manifest.version >= 18 else { throw ProjectError.invalid }
                }
                // Sharpen layers arrived in version 19.
                if adjustment.kind == .sharpen || filterLayer?.sharpen != nil {
                    guard manifest.version >= 19 else { throw ProjectError.invalid }
                }
                // Reduce Noise layers arrived in version 21.
                if adjustment.kind == .reduceNoise || filterLayer?.reduceNoise != nil {
                    guard manifest.version >= 21 else { throw ProjectError.invalid }
                }
                // Color Lookup layers arrived in version 25; an imported table is a .cube file of the layer's own.
                if adjustment.kind == .colorLookup || adjustment.colorLookSettings != nil {
                    let look = adjustment.colorLook
                    guard manifest.version >= 25, adjustment.kind == .colorLookup,
                          look.tableFile == nil || (look.isImported && look.tableFile == "\(layer.id.uuidString).cube") else {
                        throw ProjectError.invalid
                    }
                }
                // Camera Raw layers, and curves with their ends moved in, arrived in version 28.
                guard manifest.version >= 28 || !adjustment.needsVersion28 else { throw ProjectError.invalid }
                // Liquify layers arrived in version 26; the brush's moves are a file of the layer's own.
                if adjustment.kind == .liquify || adjustment.liquifySettings != nil {
                    let file = adjustment.liquifySettings?.fieldFile
                    guard manifest.version >= 26, adjustment.kind == .liquify,
                          file == nil || file == "\(layer.id.uuidString).liquify" else { throw ProjectError.invalid }
                }
                // Lighting Effects layers came with version 35; what one read in its picture is a file of the layer's own.
                if adjustment.kind == .lighting || adjustment.lightingSettings != nil {
                    let file = adjustment.lightingSettings?.analysisFile
                    guard manifest.version >= 35, adjustment.kind == .lighting,
                          file == nil || file == "\(layer.id.uuidString).lighting" else { throw ProjectError.invalid }
                }
                // Bloom / Glow's threshold came with version 25.
                if filterLayer?.bloomThreshold != nil {
                    guard manifest.version >= 25 else { throw ProjectError.invalid }
                }
                // Its Light Sources style came with version 30.
                if filterLayer?.bloomStyle != nil {
                    guard manifest.version >= 30 else { throw ProjectError.invalid }
                }
                // Camera Raw masks of a part of people, and point colors' Uniformity, came with version 31.
                guard manifest.version >= 31 || !adjustment.needsVersion31 else { throw ProjectError.invalid }
                // Those of beards, glasses and clothes, and ones kept to one person, with version 32.
                guard manifest.version >= 32 || !adjustment.needsVersion32 else { throw ProjectError.invalid }
                // Skin Tone came with version 33.
                guard manifest.version >= 33 || !adjustment.needsVersion33 else { throw ProjectError.invalid }
                // Several people's, with version 34.
                guard manifest.version >= 34 || !adjustment.needsVersion34 else { throw ProjectError.invalid }
            }
            // Layer masks arrived in version 4, folder masks in version 6.
            guard layer.maskFile == nil || (manifest.version >= (layer.isGroup == true ? 6 : 4)
                && layer.maskFile == "\(layer.id.uuidString).mask.png"),
                layer.maskEnabled == nil || layer.maskFile != nil,
                layer.maskPlacement.map({ $0.isValid && layer.maskFile != nil }) ?? true else { throw ProjectError.invalid }
            let opacity = layer.opacity ?? 1
            let blend = layer.blendMode ?? .normal
            // Folders took an opacity of their own in version 8, which multiplies into what is inside
            // them; their blend mode is still pass-through, so it stays Normal.
            guard opacity.isFinite, (0...1).contains(opacity),
                  (manifest.version >= 3 || (opacity == 1 && blend == .normal)),
                  (layer.isGroup != true || (blend == .normal && (manifest.version >= 8 || opacity == 1))) else { throw ProjectError.invalid }
        }
        // All of the Liquify layers' grids together, before any is made.
        let cells = manifest.layers.reduce(0) { $0 + ($1.adjustment?.liquifySettings?.cells ?? 0) }
        guard cells <= DocumentLimits.liquifyCellBudget else { throw ProjectError.liquifyTooLarge(cells) }
        try LayerHierarchy.validate(manifest.layers)
        try LiveMaskGraph.validate(manifest.layers)
        if manifest.version < 5, manifest.layers.contains(where: { $0.maskSourceID != nil }) { throw ProjectError.invalid }
        if manifest.version == 1, manifest.layers.contains(where: { $0.parentID != nil || $0.isGroup == true }) { throw ProjectError.invalid }
        var ids = Set<UUID>()
        for layer in manifest.layers {
            guard ids.insert(layer.id).inserted, layer.transform.isValid,
                  layer.name == ProjectManifest.layerName(layer.name),
                  layer.imageFile == nil || layer.imageFile == "\(layer.id.uuidString).png"
                    || (manifest.version >= 13 && layer.imageFile == "\(layer.id.uuidString).exr") else { throw ProjectError.invalid }
        }
        if let id = manifest.activeLayerID, !ids.contains(id) { throw ProjectError.invalid }
        try validateGuides(manifest)
    }

    private func validateGuides(_ manifest: ProjectManifest) throws {
        let guides = manifest.guides ?? []
        if manifest.version < 8 {
            guard guides.isEmpty else { throw ProjectError.invalid }
            return
        }
        guard guides.count <= 1_000 else { throw ProjectError.tooLarge }
        var ids = Set<UUID>()
        for guide in guides {
            guard ids.insert(guide.id).inserted, guide.position.isFinite, abs(guide.position) <= 1_000_000 else {
                throw ProjectError.invalid
            }
        }
    }

    private func checkSize(width: Int, height: Int, used: inout Int) throws {
        guard (1...DocumentLimits.maxSide).contains(width), (1...DocumentLimits.maxSide).contains(height), width * height <= DocumentLimits.documentPixelBudget - used else {
            throw ProjectError.tooLarge
        }
        used += width * height
    }

    private func validateAnimation(_ animation: GIFAnimation, record: ProjectGIFRecord, image: CGImage) throws {
        let source = animation.source
        guard animation.selectedFrameIndex == record.selectedFrameIndex, animation.geometry == record.geometry,
              animation.deletedFrameIndices == Set(record.deletedFrameIndices),
              animation.frameOrder == record.frameOrder, animation.hasValidFrameOrder,
              animation.timing == (record.timing?.frameTiming ?? GIFFrameTiming()),
              animation.timing.isValid(for: Set(animation.frameReferences.map(\.index))),
              !source.frames.isEmpty, source.frames.count <= GIFTimelineLimits.maxFrames,
              record.deletedFrameIndices.allSatisfy({ source.frames.indices.contains($0) }),
              animation.containsFrame(record.selectedFrameIndex),
              Set(animation.framePixels.keys) == Set(record.framePixels.map(\.index)),
              animation.framePixels.allSatisfy({ index, asset in
                  animation.containsFrame(index) && asset.deep == nil && asset.image.bitsPerComponent <= 8
                      && asset.image.width == (record.geometry?.width ?? source.width)
                      && asset.image.height == (record.geometry?.height ?? source.height)
              }),
              (1...DocumentLimits.maxSide).contains(source.width), (1...DocumentLimits.maxSide).contains(source.height),
              image.width == (record.geometry?.width ?? source.width),
              image.height == (record.geometry?.height ?? source.height) else { throw ProjectError.invalid }
        guard source.data.count <= GIFSource.byteLimit else { throw ProjectError.tooLarge }
        guard let encoded = CGImageSourceCreateWithData(source.data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
              CGImageSourceGetType(encoded) as String? == UTType.gif.identifier,
              CGImageSourceGetCount(encoded) == source.frames.count else { throw ProjectError.missingImage }
        for (index, frame) in source.frames.enumerated() {
            guard frame.index == index, frame.duration.isFinite, frame.duration >= GIFTimelineLimits.minimumFrameDuration,
                  let properties = CGImageSourceCopyPropertiesAtIndex(encoded, index, nil) as? [CFString: Any],
                  let width = properties[kCGImagePropertyPixelWidth] as? Int,
                  let height = properties[kCGImagePropertyPixelHeight] as? Int,
                  width == source.width, height == source.height else { throw ProjectError.invalid }
            var pixels = 0
            try checkSize(width: width, height: height, used: &pixels)
            guard width * height <= DocumentLimits.maxSurfacePixels else { throw ProjectError.tooLarge }
        }
    }

    private func checkGIFBudget(_ source: GIFSource, bytes: inout Int, thumbnails: inout Int) throws {
        guard source.data.count <= GIFSource.totalByteLimit - bytes else { throw ProjectError.tooLarge }
        bytes += source.data.count
        for frame in source.frames {
            let width = frame.thumbnail.width, height = frame.thumbnail.height
            guard (1...GIFTimelineLimits.thumbnailSide).contains(width), (1...GIFTimelineLimits.thumbnailSide).contains(height),
                  width * height <= GIFSource.totalThumbnailPixelBudget - thumbnails else { throw ProjectError.tooLarge }
            thumbnails += width * height
        }
    }

    private func readPNG(_ file: URL, name: String, isMask: Bool, used: inout Int) throws -> ImportedImage {
        try autoreleasepool {
            // The bytes own the pixels independently of the file, which an atomic save may replace while undo keeps them.
            let bytes = try Data(contentsOf: file)
            guard let source = CGImageSourceCreateWithData(bytes as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
                  CGImageSourceGetType(source) as String? == UTType.png.identifier,
                  CGImageSourceGetCount(source) == 1,
                  let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
                  let width = properties[kCGImagePropertyPixelWidth] as? Int,
                  let height = properties[kCGImagePropertyPixelHeight] as? Int,
                  (properties[kCGImagePropertyDepth] as? Int ?? 8) <= 8 else { throw ProjectError.missingImage }
            try checkSize(width: width, height: height, used: &used)
            guard let image = CGImageSourceCreateImageAtIndex(source, 0,
                [kCGImageSourceShouldCacheImmediately: true] as CFDictionary),
                  let thumbnail = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                    kCGImageSourceCreateThumbnailFromImageAlways: true,
                    kCGImageSourceThumbnailMaxPixelSize: 96,
                    kCGImageSourceShouldCacheImmediately: true
                  ] as CFDictionary) else { throw ProjectError.missingImage }
            if isMask, !LayerMask.isValid(image) { throw ProjectError.invalid }
            if isMask { return ImportedImage(image: image, thumbnail: thumbnail, name: name) }
            // Premultiplied, as a layer's image is (`load`).
            guard let standard = try BrushRaster.copy(image).makeImage() else { throw ProjectError.missingImage }
            return ImportedImage(image: standard, thumbnail: thumbnail, name: name)
        }
    }

    @discardableResult
    private func checkFile(_ file: URL, inside package: URL, maximumBytes: Int) throws -> Int {
        let root = package.resolvingSymlinksInPath().standardizedFileURL.path + "/"
        guard file.resolvingSymlinksInPath().standardizedFileURL.path.hasPrefix(root) else { throw ProjectError.invalid }
        let values = try file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
        guard values.isRegularFile == true, values.isSymbolicLink != true,
              let size = values.fileSize, size <= maximumBytes else { throw ProjectError.tooLarge }
        return size
    }
}
