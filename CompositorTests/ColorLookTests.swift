import AppKit
import CoreImage
import Testing
@testable import Compositor

@MainActor struct ColorLookTests {
    /// Opaque pixels running through every hue, lightness and grayness.
    func pattern(_ width: Int = 64, _ height: Int = 48) throws -> CGImage {
        let context = try BrushRaster.context(width: width, height: height, mask: false)
        let data = try #require(context.data).assumingMemoryBound(to: UInt8.self)
        for y in 0..<height {
            for x in 0..<width {
                let o = y * context.bytesPerRow + x * 4
                data[o] = UInt8((x * 255) / (width - 1))
                data[o + 1] = UInt8((y * 255) / (height - 1))
                data[o + 2] = UInt8(((x + y) * 97) % 256)
                data[o + 3] = 255
            }
        }
        return try #require(context.makeImage())
    }

    func bytes(_ image: CGImage) throws -> [UInt8] {
        let context = try BrushRaster.copy(image)
        return Array(UnsafeBufferPointer(start: try #require(context.data).assumingMemoryBound(to: UInt8.self),
                                         count: context.bytesPerRow * context.height))
    }

    func look(_ id: String, amount: Double = 100, protection: Double? = nil) -> ColorLookSettings {
        var settings = ColorLookSettings()
        settings.look = id
        settings.amount = amount
        settings.skinProtection = protection ?? ColorLook.recipe(id)?.protection ?? 60
        return settings
    }

    /// At no strength, nothing changes, exactly.
    @Test func noAmountChangesNothing() throws {
        let image = try pattern()
        for recipe in ColorLook.recipes {
            let result = try ColorLook.apply(look(recipe.id, amount: 0), to: image)
            #expect(try bytes(result) == bytes(image), "\(recipe.id)")
        }
        var adjustment = LayerAdjustment(kind: .colorLookup)
        adjustment.colorLook.amount = 0
        #expect(adjustment.sixteenBitLookup == nil)
    }

    /// Every look keeps grays in order from black to white, stays within 0–1, and has no jumps between neighboring
    /// points of its table — the steepest only where a vivid color meets the edge of sRGB.
    @Test(arguments: ColorLook.recipes.map(\.id))
    func everyLookIsSmooth(id: String) throws {
        let table = try #require(ColorLook.cube(look(id)))
        let n = ColorLook.dimension
        let values = table.withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }
        #expect(values.count == n * n * n * 4)
        #expect(values.allSatisfy { $0.isFinite && $0 >= 0 && $0 <= 1 })
        var last: Float = -1
        for i in 0..<n {
            let o = ((i * n + i) * n + i) * 4
            let luminance = 0.2126 * values[o] + 0.7152 * values[o + 1] + 0.0722 * values[o + 2]
            #expect(luminance >= last - 1e-6, "\(id): gray \(i) of \(n)")
            last = luminance
        }
        var steepest: Float = 0
        for b in 0..<n { for g in 0..<n { for r in 0..<(n - 1) {
            let o = ((b * n + g) * n + r) * 4
            for c in 0..<3 { steepest = max(steepest, abs(values[o + 4 + c] - values[o + c])) }
        } } }
        #expect(steepest < 0.3, "\(id): \(steepest)")
    }

    /// Shipped looks stay as they shipped: a project keeps only a look's name, so changing its numbers would change
    /// every picture saved with it.
    @Test func shippedLooksStayAsTheyAre() throws {
        let inputs: [SIMD3<Double>] = [SIMD3(0.5, 0.5, 0.5), SIMD3(0.88, 0.67, 0.55), SIMD3(0.47, 0.67, 0.9), SIMD3(0.35, 0.55, 0.27)]
        let expected: [String: [(Double, Double, Double)]] = [
            "Creamy Skin": [(0.5291, 0.5171, 0.5017), (0.8877, 0.7016, 0.6020), (0.4923, 0.6621, 0.8527), (0.4519, 0.5477, 0.3300)],
            "Porcelain": [(0.5218, 0.5202, 0.5291), (0.9285, 0.7503, 0.6799), (0.4917, 0.6721, 0.9015), (0.4046, 0.5618, 0.3467)],
            "Clear Glow": [(0.5483, 0.5483, 0.5483), (0.9698, 0.7598, 0.6542), (0.4645, 0.7055, 0.9805), (0.3882, 0.6044, 0.3019)],
            "Peach Blush": [(0.5517, 0.5249, 0.5246), (0.9504, 0.7164, 0.6373), (0.5198, 0.6764, 0.9058), (0.4081, 0.5788, 0.2943)],
            "Warm Film": [(0.5022, 0.4924, 0.4724), (0.8803, 0.6895, 0.5644), (0.5130, 0.6714, 0.7963), (0.3684, 0.5283, 0.3717)],
            "Retro Hong Kong": [(0.5354, 0.5126, 0.4842), (0.9632, 0.7082, 0.5591), (0.5278, 0.7245, 0.8708), (0.4514, 0.5434, 0.2295)],
            "Faded Film": [(0.5015, 0.5010, 0.4932), (0.8097, 0.6400, 0.5382), (0.5012, 0.6394, 0.7941), (0.3918, 0.5396, 0.3284)],
            "Airy": [(0.5632, 0.5669, 0.5698), (0.9284, 0.7386, 0.6485), (0.5246, 0.7070, 0.8566), (0.3959, 0.6151, 0.4783)],
            "Teal & Orange": [(0.4998, 0.5008, 0.4913), (0.9390, 0.7049, 0.5645), (0.3817, 0.7276, 0.8626), (0.2737, 0.5482, 0.4381)],
            "Cool Cinema": [(0.4920, 0.5190, 0.5333), (0.8743, 0.7143, 0.6215), (0.5099, 0.6999, 0.8989), (0.3728, 0.5482, 0.4314)],
            "Muted Gray": [(0.5034, 0.5027, 0.5000), (0.8105, 0.6568, 0.5691), (0.5481, 0.6454, 0.7589), (0.4254, 0.5276, 0.3844)],
            "Golden Hour": [(0.5422, 0.5030, 0.4718), (0.9297, 0.6761, 0.5204), (0.5649, 0.6818, 0.8295), (0.3915, 0.5559, 0.2174)],
            "Soft Slide": [(0.4771, 0.4771, 0.4771), (0.8609, 0.6560, 0.5389), (0.3946, 0.6323, 0.9017), (0.3054, 0.5347, 0.2072)],
            "Vivid Slide": [(0.4861, 0.4861, 0.4861), (0.9118, 0.7057, 0.5883), (0.4499, 0.6748, 1.0000), (0.3047, 0.5454, 0.0042)],
            "Documentary": [(0.4619, 0.4636, 0.4583), (0.8557, 0.6882, 0.5892), (0.5252, 0.6703, 0.7720), (0.4015, 0.4786, 0.3205)],
            "Street Negative": [(0.4834, 0.4870, 0.4868), (0.9072, 0.7113, 0.6204), (0.5216, 0.7024, 0.8644), (0.3163, 0.5259, 0.3804)],
            "Amber Negative": [(0.5505, 0.5202, 0.4874), (0.9253, 0.6823, 0.5259), (0.5654, 0.6893, 0.8366), (0.4080, 0.5710, 0.2462)],
            "Flat Cinema": [(0.4783, 0.4894, 0.4899), (0.7843, 0.6097, 0.5094), (0.4710, 0.6145, 0.7729), (0.3743, 0.5193, 0.4105)],
            "Cool Film": [(0.4931, 0.5027, 0.4963), (0.8933, 0.6972, 0.5798), (0.5321, 0.6873, 0.8593), (0.3734, 0.5334, 0.3826)],
            "Instant": [(0.5189, 0.5136, 0.5062), (0.8561, 0.6567, 0.5381), (0.5012, 0.6604, 0.8406), (0.3946, 0.5580, 0.3171)],
            "Soft High-Key": [(0.5546, 0.5550, 0.5568), (0.8981, 0.7127, 0.6080), (0.5045, 0.6843, 0.8947), (0.4229, 0.6047, 0.3545)],
            "Vintage Classic": [(0.5366, 0.5214, 0.4990), (0.9052, 0.7001, 0.5747), (0.5614, 0.6954, 0.8505), (0.4313, 0.5522, 0.3766)],
            "Deep Mono": [(0.4894, 0.4894, 0.4894), (0.8328, 0.8328, 0.8328), (0.6813, 0.6813, 0.6813), (0.4274, 0.4274, 0.4274)],
            "Fine Art B&W": [(0.5127, 0.5127, 0.5127), (0.7759, 0.7759, 0.7759), (0.6566, 0.6566, 0.6566), (0.4567, 0.4567, 0.4567)],
            "High Contrast B&W": [(0.4988, 0.4988, 0.4988), (0.8315, 0.8315, 0.8315), (0.7284, 0.7284, 0.7284), (0.4311, 0.4311, 0.4311)],
            "Silver Tone": [(0.4900, 0.5122, 0.5362), (0.7722, 0.7863, 0.8015), (0.6582, 0.6769, 0.6970), (0.4285, 0.4510, 0.4753)],
            "Warm Tone B&W": [(0.5445, 0.5077, 0.4674), (0.7928, 0.7685, 0.7420), (0.6938, 0.6624, 0.6282), (0.4881, 0.4508, 0.4099)],
        ]
        #expect(Set(expected.keys) == Set(ColorLook.recipes.map(\.id)), "a look added or removed: pin it here")
        for recipe in ColorLook.recipes {
            let pinned = try #require(expected[recipe.id])
            for (input, want) in zip(inputs, pinned) {
                let got = ColorLook.render(input, recipe, protection: recipe.protection / 100)
                #expect(abs(got.x - want.0) < 5e-4 && abs(got.y - want.1) < 5e-4 && abs(got.z - want.2) < 5e-4,
                        "\(recipe.id) at \(input): \(got)")
            }
        }
    }

    /// Skin protection keeps skin its own color under a look's cast, still taking its light; colors that aren't skin
    /// take the whole look either way.
    @Test func skinProtectionKeepsSkinItsOwnColor() {
        let recipe = ColorLook.recipe("Cool Cinema")!
        let skin = SIMD3(0.88, 0.67, 0.55), sky = SIMD3(0.3, 0.5, 0.85)
        func lab(_ c: SIMD3<Double>) -> SIMD3<Double> {
            ColorLook.oklab(SIMD3(ColorLook.linear(c.x), ColorLook.linear(c.y), ColorLook.linear(c.z)))
        }
        func hueShift(_ a: SIMD3<Double>, _ b: SIMD3<Double>) -> Double {
            let la = lab(a), lb = lab(b)
            var d = abs(atan2(la.z, la.y) - atan2(lb.z, lb.y)) * 180 / .pi
            if d > 180 { d = 360 - d }
            return d
        }
        #expect(ColorLook.skinWeight(lab(skin)) > 0.9)
        #expect(ColorLook.skinWeight(lab(sky)) == 0)
        let open = ColorLook.render(skin, recipe, protection: 0), kept = ColorLook.render(skin, recipe, protection: 1)
        #expect(hueShift(kept, skin) < hueShift(open, skin) / 2, "open \(hueShift(open, skin))°, kept \(hueShift(kept, skin))°")
        // The look's light still reaches protected skin.
        #expect(abs(lab(kept).x - ColorLook.tone(lab(skin).x, recipe)) < 0.02)
        #expect(ColorLook.render(sky, recipe, protection: 0) == ColorLook.render(sky, recipe, protection: 1))
    }

    /// Black-and-white looks give grays, or a gray toned evenly; skin protection doesn't color them.
    @Test func blackAndWhiteLooksAreGray() {
        for id in ["Fine Art B&W", "High Contrast B&W", "Deep Mono"] {
            let recipe = ColorLook.recipe(id)!
            for color in [SIMD3(0.88, 0.67, 0.55), SIMD3(0.1, 0.8, 0.3), SIMD3(0.9, 0.1, 0.6)] {
                let out = ColorLook.render(color, recipe, protection: 1)
                #expect(abs(out.x - out.y) < 1e-3 && abs(out.y - out.z) < 1e-3, "\(id) \(color) → \(out)")
            }
        }
    }

    // MARK: .cube files

    /// Red changes fastest down the file: a table that moves red into blue, green into red and blue into green, at two
    /// points a side, reads that way round.
    @Test func cubeAxesRunRedFastest() throws {
        var text = "# rotate\nTITLE \"Rotate\"\nLUT_3D_SIZE 2\n"
        for b in 0..<2 { for g in 0..<2 { for r in 0..<2 { text += "\(g) \(b) \(r)\n" } } }
        let read = try ColorLook.readCube(Data(text.utf8))
        #expect(read.title == "Rotate")
        let red = ColorLook.sample(read.table, SIMD3(1, 0, 0)), green = ColorLook.sample(read.table, SIMD3(0, 1, 0))
        #expect(red == SIMD3(0, 0, 1) && green == SIMD3(1, 0, 0))
        let between = ColorLook.sample(read.table, SIMD3(0.5, 0.25, 0))
        #expect(abs(between.x - 0.25) < 1e-6 && abs(between.z - 0.5) < 1e-6)
    }

    /// The input range, Windows line ends, a byte-order mark, keywords it doesn't use, and 1D tables.
    @Test func cubeFilesReadAsTheyAreWritten() throws {
        // Identity over 0–2: an input of 1 sits halfway along.
        var text = "\u{FEFF}LUT_3D_SIZE 2\r\nDOMAIN_MIN 0 0 0\r\nDOMAIN_MAX 2 2 2\r\nLUT_IN_VIDEO_RANGE\r\n"
        for b in 0..<2 { for g in 0..<2 { for r in 0..<2 { text += "\(r) \(g) \(b)\r\n" } } }
        let ranged = try ColorLook.readCube(Data(text.utf8))
        let half = ColorLook.sample(ranged.table, SIMD3(1, 1, 1))
        #expect(abs(half.x - 0.5) < 1e-6 && abs(half.y - 0.5) < 1e-6 && abs(half.z - 0.5) < 1e-6)
        let curves = try ColorLook.readCube(Data("LUT_1D_SIZE 2\n0 0 0\n1 0.5 0.25\n".utf8))
        let white = ColorLook.sample(curves.table, SIMD3(1, 1, 1))
        #expect(abs(white.x - 1) < 1e-6 && abs(white.y - 0.5) < 1e-6 && abs(white.z - 0.25) < 1e-6)
        #expect(curves.title == nil)
    }

    @Test func badCubeFilesSayWhy() {
        func error(_ text: String) -> ColorLookFileError? {
            do { _ = try ColorLook.readCube(Data(text.utf8)); return nil } catch { return error as? ColorLookFileError }
        }
        #expect(error("0 0 0\n1 1 1\n") == .size)
        #expect(error("LUT_3D_SIZE 1\n0 0 0\n") == .size)
        #expect(error("LUT_3D_SIZE 2\n0 0 0\n") == .count)
        #expect(error("LUT_3D_SIZE 2\n" + String(repeating: "0 0 nan\n", count: 8)) == .values)
        #expect(error("LUT_3D_SIZE 2\n" + String(repeating: "0 0\n", count: 8)) == .values)
        #expect(error("<html>not a table</html>\n") == .notCube)
        #expect(error("LUT_1D_SIZE 2\nLUT_3D_SIZE 2\n" + String(repeating: "0 0 0\n", count: 8)) == .both)
    }

    /// What a project writes reads back as the same table.
    @Test func cubeFilesRoundTrip() throws {
        var settings = look("Warm Film")
        settings.amount = 70
        let lattice = try #require(ColorLook.cube(settings)).withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }
        var rgb: [Float] = []
        for i in stride(from: 0, to: lattice.count, by: 4) { rgb += lattice[i..<(i + 3)] }
        let table = try #require(ColorLookTable(values: rgb))
        let read = try ColorLook.readCube(ColorLook.cubeFile(table, title: "Warm \"70\""))
        #expect(read.title == "Warm '70'")
        #expect(zip(read.table.values, table.values).allSatisfy { abs($0 - $1) < 2e-6 })
    }

    /// The canvas tells one table from another by a short name for its values: the same for the same values, wherever they
    /// came from, and never saved.
    @Test func tablesAreToldApartByTheirValues() async throws {
        let n = ColorLook.dimension
        let straight = (0..<n * n * n).flatMap { i in [i % n, i / n % n, i / n / n].map { Float($0) / Float(n - 1) } }
        var other = straight
        other[(n * n * 20 + n * 20 + 20) * 3] = 0
        let table = try #require(ColorLookTable(values: straight)), again = try #require(ColorLookTable(values: straight.map { $0 }))
        let changed = try #require(ColorLookTable(values: other)), signed = try #require(ColorLookTable(values: straight.map { $0 == 0 ? -0.0 : $0 }))
        #expect(table == again && table.identity == again.identity && table == signed && table != changed)
        func adjustment(_ table: ColorLookTable) -> LayerAdjustment {
            var settings = ColorLookSettings()
            settings.look = ColorLook.importedID
            settings.importedName = "Mine"
            settings.table = table
            settings.skinProtection = 0
            var adjustment = LayerAdjustment(kind: .colorLookup)
            adjustment.colorLook = settings
            return adjustment
        }
        #expect("\(adjustment(table))" == "\(adjustment(again))" && "\(adjustment(table))" != "\(adjustment(changed))")
        #expect("\(adjustment(table))".count < 10_000, "described without its numbers")
        #expect(!String(decoding: try JSONEncoder().encode(adjustment(table)), as: UTF8.self).contains(table.identity))

        // Another table under the same name shows on the canvas at once.
        guard let renderer = GPUCanvasRenderer.shared else { return }
        let session = EditorSession()
        session.createDocument(width: 64, height: 48)
        session.insert(ImportedImage(image: try pattern(), thumbnail: try pattern(), name: "Photo"))
        session.addAdjustment(.colorLookup, opensEditor: false)
        let id = try #require(session.activeLayerID)
        let canvas = CanvasView(session: session)
        canvas.frame = CGRect(x: 0, y: 0, width: 64, height: 48)
        let window = NSWindow(contentRect: canvas.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = canvas
        session.viewport.resize(to: canvas.bounds.size, backingScale: 1, documentSize: session.document?.size)
        session.zoom(to: 1)
        func frame(_ table: ColorLookTable) throws -> [UInt8] {
            session.updateAdjustment(id, value: adjustment(table))
            canvas.synchronizeDisplay()
            let shot = try #require(canvas.gpuFrame(size: canvas.bounds.size))
            return try bytes(try #require(renderer.context.createCGImage(shot, from: canvas.bounds, format: .RGBA8, colorSpace: renderer.space)))
        }
        let first = try frame(table)
        #expect(try frame(try #require(ColorLookTable(values: straight.map { 1 - $0 }))) != first)
        #expect(try frame(again) == first)
    }

    /// An imported .cube goes into the library under its file's name (not its title, which a pack's tables often share),
    /// a number added when that's taken, and shows among the thumbnails beside every built-in look; one that isn't a
    /// table stays out.
    @Test func libraryKeepsImportedTables() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("Looks-\(UUID())", isDirectory: true)
        let sources = FileManager.default.temporaryDirectory.appendingPathComponent("Sources-\(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: sources, withIntermediateDirectories: true)
        let source = sources.appendingPathComponent("Soft:Warm.cube")
        defer { try? FileManager.default.removeItem(at: folder); try? FileManager.default.removeItem(at: sources) }
        try Data("TITLE \"Pack\"\nLUT_1D_SIZE 2\n0 0 0\n1 0.9 0.8\n".utf8).write(to: source)
        let first = try ColorLookLibrary.add(source, to: folder), second = try ColorLookLibrary.add(source, to: folder)
        #expect(first.entry.name == "Soft-Warm" && second.entry.name == "Soft-Warm 2")
        #expect(ColorLookLibrary.entries(in: folder).map(\.name) == ["Soft-Warm", "Soft-Warm 2"])
        #expect(try ColorLookLibrary.table(first.entry) == first.table)
        let bad = FileManager.default.temporaryDirectory.appendingPathComponent("bad-\(UUID()).cube")
        defer { try? FileManager.default.removeItem(at: bad) }
        try Data("hello".utf8).write(to: bad)
        #expect(throws: ColorLookFileError.self) { try ColorLookLibrary.add(bad, to: folder) }
        #expect(ColorLookLibrary.entries(in: folder).count == 2)
        let thumbnails = ColorLookBrowser.thumbnails(of: try pattern(400, 300), entries: ColorLookLibrary.entries(in: folder))
        #expect(thumbnails.count == ColorLook.recipes.count + 2)
        #expect(thumbnails.values.allSatisfy { max($0.width, $0.height) == 200 })
        ColorLookLibrary.remove(second.entry)
        #expect(ColorLookLibrary.entries(in: folder).map(\.name) == ["Soft-Warm"])
    }

    @Test func theFilmLooksAreNoLongerOfferedButStillKnown() {
        let offered = ColorLook.offered(keeping: ColorLook.defaultID)
        #expect(!offered.contains { $0.category == .film })
        #expect(offered.count == ColorLook.recipes.count - 4)
        // A project that uses one keeps it, and the browser shows it while it is the look chosen.
        #expect(ColorLook.recipe("Warm Film") != nil)
        #expect(ColorLook.offered(keeping: "Warm Film").filter { $0.category == .film }.map(\.id) == ["Warm Film"])
        #expect(!ColorLook.recipe(ColorLook.defaultID)!.isRetired)
    }

    // MARK: In the editor

    /// The GPU canvas shows what export makes: the same table, through Core Image and through `cube_apply`.
    @Test func canvasMatchesExport() throws {
        let image = try pattern(96, 64)
        var adjustment = LayerAdjustment(kind: .colorLookup)
        adjustment.colorLook = look("Teal & Orange", amount: 85)
        let cpu = try bytes(adjustment.apply(image))
        let context = CIContext(options: [.workingColorSpace: DeepLayer.hdrSpace, .cacheIntermediates: false])
        let gpuImage = try #require(GPUAdjustment.apply(adjustment, to: CIImage(cgImage: image), scale: 1, mapping: .identity))
        let rendered = try #require(context.createCGImage(gpuImage, from: CGRect(x: 0, y: 0, width: 96, height: 64), format: .RGBA8,
                                                          colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!))
        let gpu = try bytes(rendered)
        var worst = 0
        for i in 0..<cpu.count where i % 4 != 3 { worst = max(worst, abs(Int(cpu[i]) - Int(gpu[i]))) }
        #expect(worst <= 2, "\(worst) levels apart")
    }

    /// A 16-bit layer goes through the same table at 16 bits, and comes out as the 8-bit one does, to within a level.
    @Test func sixteenBitLayersKeepTheirDepth() throws {
        let image = try pattern(48, 32)
        var adjustment = LayerAdjustment(kind: .colorLookup)
        adjustment.colorLook = look("Creamy Skin")
        let deep = try DeepLayer.image(image)
        #expect(deep.bitsPerComponent == 16)
        let result = try adjustment.applySixteenBit(deep)
        #expect(result.bitsPerComponent == 16)
        let eight = try bytes(adjustment.apply(image)), sixteen = try bytes(result)
        var worst = 0
        for i in 0..<eight.count where i % 4 != 3 { worst = max(worst, abs(Int(eight[i]) - Int(sixteen[i]))) }
        #expect(worst <= 1, "\(worst) levels apart")
    }

    /// Two things came with version 25, Color Lookup and Bloom / Glow's threshold: a project saves as 25 with either or
    /// both, and as 24 with neither, a Bloom / Glow layer left at no threshold among them.
    @Test(arguments: [(nil, false, 24), (0, false, 24), (68, false, 25), (nil, true, 25), (68, true, 25)] as [(Double?, Bool, Int)])
    func eitherOfVersion25sAdditionsTakesIt(_ threshold: Double?, _ hasLook: Bool, _ version: Int) async throws {
        let session = EditorSession()
        session.createDocument(width: 40, height: 30)
        session.insert(ImportedImage(image: try pattern(40, 30), thumbnail: try pattern(40, 30), name: "Photo"))
        func add(_ adjustment: LayerAdjustment) throws {
            session.addAdjustment(adjustment.kind, opensEditor: false)
            let index = try #require(session.document?.layers.firstIndex { $0.id == session.activeLayerID })
            session.document?.layers[index].adjustment = adjustment
        }
        if let threshold {
            var settings = FilterSettings()
            settings.bloomThreshold = threshold
            var bloom = LayerAdjustment(kind: .bloomGlow)
            bloom.filterLayer = FilterLayerSettings(settings)
            try add(bloom)
        }
        if hasLook {
            var adjustment = LayerAdjustment(kind: .colorLookup)
            adjustment.colorLook = look("Creamy Skin")
            try add(adjustment)
        }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("Versions-\(UUID()).comp")
        defer { try? FileManager.default.removeItem(at: url) }
        try await ProjectStore.shared.save(try #require(session.projectSnapshot()), to: url)
        let manifest = try await ProjectStore.shared.load(from: url).manifest
        #expect(manifest.version == version)
        #expect(manifest.layers.compactMap { $0.adjustment?.filterLayerSettings?.bloomThreshold } == (threshold == 68 ? [68] : []))
        #expect(manifest.layers.contains { $0.adjustment?.kind == .colorLookup } == hasLook)
    }

    /// A Color Lookup layer saves at version 25, an imported table as a .cube file of its own that reads back the same;
    /// a project without one stays at 24, and a version-24 project can't hold one.
    @Test func projectsKeepImportedTables() async throws {
        let session = EditorSession()
        session.createDocument(width: 40, height: 30)
        session.insert(ImportedImage(image: try pattern(40, 30), thumbnail: try pattern(40, 30), name: "Photo"))
        let plain = FileManager.default.temporaryDirectory.appendingPathComponent("Plain-\(UUID()).comp")
        defer { try? FileManager.default.removeItem(at: plain) }
        try await ProjectStore.shared.save(try #require(session.projectSnapshot()), to: plain)
        #expect(try await ProjectStore.shared.load(from: plain).manifest.version == ProjectManifest.beforeVersion25)

        session.addAdjustment(.colorLookup, opensEditor: false)
        let id = try #require(session.activeLayerID)
        let read = try ColorLook.readCube(Data("LUT_1D_SIZE 2\n0 0.1 0\n0.9 1 0.8\n".utf8))
        var settings = ColorLookSettings()
        settings.look = ColorLook.importedID
        settings.importedName = "Mine"
        settings.table = read.table
        settings.skinProtection = 0
        var adjustment = LayerAdjustment(kind: .colorLookup)
        adjustment.colorLook = settings
        session.updateAdjustment(id, value: adjustment)
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("Look-\(UUID()).comp")
        defer { try? FileManager.default.removeItem(at: url) }
        let snapshot = try #require(session.projectSnapshot())
        let before = try await ImageExporter.shared.render(snapshot).image
        try await ProjectStore.shared.save(snapshot, to: url)
        #expect(FileManager.default.fileExists(atPath: url.appendingPathComponent("images/\(id.uuidString).cube").path))
        let loaded = try await ProjectStore.shared.load(from: url)
        #expect(loaded.manifest.version == 25)
        let record = try #require(loaded.manifest.layers.first { $0.id == id }?.adjustment?.colorLookSettings)
        #expect(record.importedName == "Mine" && record.tableFile == "\(id.uuidString).cube")
        let table = try #require(record.table)
        #expect(zip(table.values, read.table.values).allSatisfy { abs($0 - $1) < 2e-6 })
        let after = try bytes(await ImageExporter.shared.render(loaded).image), expected = try bytes(before)
        #expect(zip(after, expected).allSatisfy { abs(Int($0) - Int($1)) <= 1 })

        // At version 24 it isn't allowed.
        let manifest = url.appendingPathComponent("manifest.json")
        let text = try String(contentsOf: manifest, encoding: .utf8).replacingOccurrences(of: "\"version\" : 25", with: "\"version\" : 24")
        try text.write(to: manifest, atomically: true, encoding: .utf8)
        await #expect(throws: (any Error).self) { try await ProjectStore.shared.load(from: url) }
    }

    /// The Looks page: the person's look behind the person's mask and the background's behind its opposite, in a folder
    /// above the photo, placed where the photo is however it sits on the canvas; again, the same layers change look, a
    /// look taken away takes its layer, and one undo goes back.
    @Test func portraitLooksSplitPersonAndBackground() async throws {
        let session = EditorSession()
        session.createDocument(width: 120, height: 90)
        let photo = try pattern(60, 40)
        session.insert(ImportedImage(image: photo, thumbnail: photo, name: "Photo"))
        let photoID = try #require(session.activeLayerID)
        // Placed off center, twice its size.
        let index = try #require(session.document?.layers.firstIndex { $0.id == photoID })
        session.document?.layers[index].transform.origin = CGPoint(x: 10, y: 6)
        session.document?.layers[index].transform.size = CGSize(width: 120 - 20, height: 90 - 22)
        let original = try #require(session.document)
        // The left half of the photo is the person.
        let half = try BrushRaster.context(width: 60, height: 40, mask: true)
        half.setFillColor(gray: 0, alpha: 1); half.fill(CGRect(x: 0, y: 0, width: 60, height: 40))
        half.setFillColor(gray: 1, alpha: 1); half.fill(CGRect(x: 0, y: 0, width: 30, height: 40))
        let mask = try #require(half.makeImage())
        let found: @Sendable (CGImage) throws -> CGImage? = { _ in mask }
        let warm = look("Warm Film"), gray = look("High Contrast B&W")
        await session.applyPortraitLooks(person: warm, background: gray, findPerson: found)
        #expect(session.brushError == nil)
        let layers = try #require(session.document?.layers)
        let folder = try #require(layers.first { $0.isGroup && $0.name.hasPrefix(PortraitRetouchNames.looksMark) })
        let person = try #require(layers.first { $0.name.hasPrefix(PortraitRetouchNames.personLookMark) })
        let background = try #require(layers.first { $0.name.hasPrefix(PortraitRetouchNames.backgroundLookMark) })
        #expect(person.parentID == folder.id && background.parentID == folder.id)
        #expect(layers.firstIndex { $0.id == folder.id }! > layers.firstIndex { $0.id == photoID }!)
        #expect(layers.firstIndex { $0.id == person.id }! > layers.firstIndex { $0.id == background.id }!)
        #expect(person.adjustment?.colorLook == warm && background.adjustment?.colorLook == gray)
        #expect(person.transform == session.document?.layers[index].transform && person.mask?.placement == nil && person.mask?.isLinked == true)

        // On the canvas: gray where the photo's right half is, color where its left half is.
        let picture = try bytes(await ImageExporter.shared.render(try #require(session.projectSnapshot())).image)
        func pixel(_ x: Int, _ y: Int) -> (Int, Int, Int) {
            let o = (y * 120 + x) * 4
            return (Int(picture[o]), Int(picture[o + 1]), Int(picture[o + 2]))
        }
        let right = pixel(95, 45), left = pixel(30, 45)
        #expect(abs(right.0 - right.1) <= 2 && abs(right.1 - right.2) <= 2, "background gray: \(right)")
        #expect(max(abs(left.0 - left.1), abs(left.1 - left.2), abs(left.0 - left.2)) > 20, "person in color: \(left)")

        // Again: the person's layer changes look, keeping its mask; the background's goes.
        let teal = look("Teal & Orange")
        await session.applyPortraitLooks(person: teal, background: nil, findPerson: { _ in Issue.record("no mask needed"); return nil })
        let again = try #require(session.document?.layers)
        let changed = try #require(again.first { $0.id == person.id })
        #expect(changed.adjustment?.colorLook == teal && changed.mask == person.mask && changed.name != person.name)
        #expect(!again.contains { $0.id == background.id })
        session.undo()
        #expect(session.document?.layers.first { $0.id == person.id }?.adjustment?.colorLook == warm)
        session.undo()
        #expect(session.document?.layers.map(\.id) == original.layers.map(\.id))
    }

    /// Over a retouch already set up, the looks go above its layers, made from the ungraded photo, which would cover a
    /// look beneath them, and below the inspection views; and the picture changes.
    @Test func portraitLooksGoAboveTheRetouch() async throws {
        let session = EditorSession()
        session.createDocument(width: 60, height: 40)
        let photo = try pattern(60, 40)
        session.insert(ImportedImage(image: photo, thumbnail: photo, name: "Photo"))
        let photoID = try #require(session.activeLayerID)
        await session.buildPortraitRetouch(.studio)
        #expect(session.brushError == nil)
        #expect(session.retouchPhotoLayer?.id == photoID, "the photo, not a layer the retouch made")
        let before = try bytes(await ImageExporter.shared.render(try #require(session.projectSnapshot())).image)
        // No one: the background's look shows over the whole photo.
        let nobody = try #require(LayerMask.solid(revealing: false)?.asset.image)
        await session.applyPortraitLooks(person: nil, background: look("High Contrast B&W"), findPerson: { _ in nobody })
        #expect(session.brushError == nil)
        let layers = try #require(session.document?.layers)
        let names = PortraitRetouchNames.self
        let folder = try #require(layers.firstIndex { $0.isGroup && $0.name.hasPrefix(names.looksMark) })
        let frequency = try #require(layers.firstIndex { $0.isGroup && $0.name.hasPrefix(names.frequencyMark) })
        let light = try #require(layers.firstIndex { $0.isGroup && $0.name.hasPrefix(names.lightMark) })
        let inspection = try #require(layers.firstIndex { $0.isGroup && $0.name.hasPrefix(names.inspectionMark) })
        #expect(folder > frequency && folder > light && folder < inspection)
        let after = try bytes(await ImageExporter.shared.render(try #require(session.projectSnapshot())).image)
        #expect(after != before)
        // Gray, under the background's look, everywhere the mask shows it.
        for o in stride(from: 0, to: after.count, by: 4 * 37) {
            #expect(abs(Int(after[o]) - Int(after[o + 1])) <= 2 && abs(Int(after[o + 1]) - Int(after[o + 2])) <= 2)
        }
    }

    /// Strength only blends toward the full look, exactly as working the look out at that strength would.
    @Test func strengthBlendsTowardTheFullLook() throws {
        var full = look("Teal & Orange")
        full.amount = 100
        var partly = full
        partly.amount = 37
        let n = ColorLook.dimension
        let whole = try #require(ColorLook.cube(full)), some = try #require(ColorLook.cube(partly))
        let recipe = try #require(ColorLook.recipe(full.look))
        whole.withUnsafeBytes { wholeRaw in some.withUnsafeBytes { someRaw in
            let a = wholeRaw.assumingMemoryBound(to: Float.self), b = someRaw.assumingMemoryBound(to: Float.self)
            for (r, g, bl) in [(0, 0, 0), (5, 17, 30), (32, 32, 32), (20, 11, 4)] {
                let i = ((bl * n + g) * n + r) * 4
                let color = SIMD3(Double(r), Double(g), Double(bl)) / Double(n - 1)
                let looked = ColorLook.render(color, recipe, protection: full.skinProtection / 100)
                let expected = color + (looked - color) * 0.37
                #expect(b[i] == Float(expected.x) && b[i + 1] == Float(expected.y) && b[i + 2] == Float(expected.z))
                #expect(a[i] == Float(color.x + (looked.x - color.x)))
            }
        } }
    }

    /// Through automation, an imported look keeps its table while it's that look; Color Lookup settings on another kind
    /// of adjustment are refused, rather than making the project fail to save.
    @Test func automationKeepsTheTableAndTheKind() throws {
        let n = ColorLook.dimension
        let table = try #require(ColorLookTable(values: [Float](repeating: 0.5, count: n * n * n * 3)))
        var old = LayerAdjustment(kind: .colorLookup)
        old.colorLook.look = ColorLook.importedID
        old.colorLook.importedName = "Pack"
        old.colorLook.table = table
        let weaker = try EditorAutomation.mergedAdjustment(old, with: ["colorLookSettings": ["amount": 50.0]])
        #expect(weaker.colorLook.amount == 50 && weaker.colorLook.table == table && !weaker.colorLook.isIdentity)
        let builtIn = try EditorAutomation.mergedAdjustment(old, with: ["colorLookSettings": ["look": "Warm Film"]])
        #expect(builtIn.colorLook.table == nil)
        #expect(throws: (any Error).self) {
            try EditorAutomation.mergedAdjustment(LayerAdjustment(kind: .curves),
                                                  with: ["colorLookSettings": ["look": "Warm Film", "amount": 50.0, "skinProtection": 60.0]])
        }
    }

    /// Over an Auto Portrait and makeup already on the photo, the looks go above them: their layers are made from the
    /// ungraded photo, and would cover the look on the skin.
    @Test func portraitLooksGoAboveAutoPortraitAndMakeup() async throws {
        let session = EditorSession()
        session.createDocument(width: 60, height: 40)
        let photo = try pattern(60, 40)
        session.insert(ImportedImage(image: photo, thumbnail: photo, name: "Photo"))
        let photoID = try #require(session.activeLayerID)
        let names = PortraitRetouchNames.self
        for mark in [names.autoMark, names.makeupMark] {
            var layers = try #require(session.document?.layers)
            let at = try #require(layers.firstIndex { $0.id == photoID })
            var folder = ImageLayer(name: mark + " Folder", blankSize: CGSize(width: 60, height: 40))
            folder.isGroup = true
            folder.parentID = layers[at].parentID
            var inside = ImageLayer(name: "Part", blankSize: CGSize(width: 60, height: 40))
            inside.parentID = folder.id
            layers.insert(contentsOf: [folder, inside], at: at + 1)
            session.document?.layers = layers
        }
        session.activeLayerID = photoID
        let everyone = try #require(LayerMask.solid(revealing: true)?.asset.image)
        await session.applyPortraitLooks(person: look("Warm Film"), background: nil, findPerson: { _ in everyone })
        #expect(session.brushError == nil)
        let layers = try #require(session.document?.layers)
        let looks = try #require(layers.firstIndex { $0.isGroup && $0.name.hasPrefix(names.looksMark) })
        for mark in [names.autoMark, names.makeupMark] {
            let folder = try #require(layers.first { $0.isGroup && $0.name.hasPrefix(mark) })
            #expect(looks > layers.lastIndex { $0.id == folder.id || $0.parentID == folder.id }!)
        }
    }

    /// Once applied, a part takes a new look, or a slider's change, at once, as one undo step; a part without a layer
    /// waits for Apply.
    @Test func appliedLooksChangeAtOnce() async throws {
        let session = EditorSession()
        session.createDocument(width: 60, height: 40)
        let photo = try pattern(60, 40)
        session.insert(ImportedImage(image: photo, thumbnail: photo, name: "Photo"))
        let everyone = try #require(LayerMask.solid(revealing: true)?.asset.image)
        await session.applyPortraitLooks(person: look("Warm Film"), background: nil, findPerson: { _ in everyone })
        let names = PortraitRetouchNames.self
        let person = try #require(session.document?.layers.first { $0.name.hasPrefix(names.personLookMark) })
        var teal = look("Teal & Orange")
        teal.amount = 60
        session.setPortraitLook(teal, person: true)
        let changed = try #require(session.document?.layers.first { $0.id == person.id })
        #expect(changed.adjustment?.colorLook == teal && changed.mask == person.mask && changed.name != person.name)
        let count = session.document?.layers.count
        session.setPortraitLook(look("Muted Gray"), person: false)
        #expect(session.document?.layers.count == count, "no background layer to change, and none made")
        session.undo()
        #expect(session.document?.layers.first { $0.id == person.id }?.adjustment?.colorLook == look("Warm Film"))
    }

    /// An imported look whose table isn't there changes nothing, and saves.
    @Test func importedLookWithoutItsTableSaves() async throws {
        let session = EditorSession()
        session.createDocument(width: 20, height: 20)
        session.insert(ImportedImage(image: try pattern(20, 20), thumbnail: try pattern(20, 20), name: "Photo"))
        let before = try bytes(await ImageExporter.shared.render(try #require(session.projectSnapshot())).image)
        session.addAdjustment(.colorLookup, opensEditor: false)
        let id = try #require(session.activeLayerID)
        var adjustment = LayerAdjustment(kind: .colorLookup)
        adjustment.colorLook.look = ColorLook.importedID
        session.updateAdjustment(id, value: adjustment)
        #expect(session.activeLayer?.adjustment?.colorLook.isImported == true)
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("NoTable-\(UUID()).comp")
        defer { try? FileManager.default.removeItem(at: url) }
        try await ProjectStore.shared.save(try #require(session.projectSnapshot()), to: url)
        let loaded = try await ProjectStore.shared.load(from: url)
        #expect(loaded.manifest.layers.first { $0.id == id }?.adjustment?.colorLookSettings?.tableFile == nil)
        #expect(try bytes(await ImageExporter.shared.render(loaded).image) == before)
    }

    /// No one in the photo: it says so and adds nothing.
    @Test func portraitLooksNeedSomeone() async throws {
        let session = EditorSession()
        session.createDocument(width: 40, height: 30)
        session.insert(ImportedImage(image: try pattern(40, 30), thumbnail: try pattern(40, 30), name: "Photo"))
        let before = session.document?.layers.count
        await session.applyPortraitLooks(person: look("Creamy Skin"), background: nil, findPerson: { _ in nil })
        #expect(session.brushError != nil)
        #expect(session.document?.layers.count == before)
    }
}
