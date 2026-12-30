import CoreGraphics
import Foundation
import Testing
@testable import Compositor

/// The film engine bridge: what the catalog lists, what a render gives back, and that nothing of an earlier render's
/// settings carries into the next.
@Suite(.serialized)
struct FilmRendererTests {
    /// A gray ramp above color bars. `alpha` is each column's opacity, left to right.
    private func picture(_ width: Int = 96, _ height: Int = 64, alpha: (Int) -> CGFloat = { _ in 1 }) throws -> CGImage {
        let context = try #require(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        let bars: [(CGFloat, CGFloat, CGFloat)] = [(0.8, 0.2, 0.2), (0.2, 0.6, 0.25), (0.2, 0.3, 0.75), (0.8, 0.6, 0.5)]
        for x in 0 ..< width {
            let a = alpha(x), ramp = 0.05 + 0.9 * CGFloat(x) / CGFloat(width - 1)
            context.setFillColor(CGColor(srgbRed: ramp, green: ramp, blue: ramp, alpha: a))
            context.fill(CGRect(x: x, y: height / 2, width: 1, height: height - height / 2))
            let bar = bars[x * bars.count / width]
            context.setFillColor(CGColor(srgbRed: bar.0, green: bar.1, blue: bar.2, alpha: a))
            context.fill(CGRect(x: x, y: 0, width: 1, height: height / 2))
        }
        return try #require(context.makeImage())
    }

    /// A print's pixels, RGBA from the top left, 0...65535.
    private struct Print: Equatable {
        let width, height: Int
        let values: [UInt16]

        init(_ image: CGImage) throws {
            #expect(image.bitsPerComponent == 16 && image.colorSpace?.name == CGColorSpace.sRGB)
            width = image.width; height = image.height
            let data = try #require(image.dataProvider?.data as Data?)
            let stride = image.bytesPerRow / 2
            let all = data.withUnsafeBytes { Array($0.bindMemory(to: UInt16.self)) }
            var values: [UInt16] = []
            values.reserveCapacity(image.width * image.height * 4)
            for y in 0 ..< image.height { values += all[y * stride ..< y * stride + image.width * 4] }
            self.values = values
        }

        subscript(x x: Int, y y: Int) -> [Double] { (0 ..< 4).map { Double(values[(y * width + x) * 4 + $0]) / 65535 } }

        func mean(_ channel: Int) -> Double {
            Double(stride(from: channel, to: values.count, by: 4).reduce(0) { $0 + Int(values[$1]) }) / Double(width * height) / 65535
        }
        var brightness: Double { (mean(0) + mean(1) + mean(2)) / 3 }
        /// The widest any pixel's channels are apart.
        var color: Double {
            stride(from: 0, to: values.count, by: 4).reduce(0) { widest, i in
                let rgb = values[i ..< i + 3]
                return max(widest, Double(rgb.max()! - rgb.min()!) / 65535)
            }
        }
        /// The average difference from another print of the same size, in 8-bit levels.
        func difference(_ other: Print) -> Double {
            guard width == other.width, height == other.height else { return .infinity }
            return zip(values, other.values).reduce(0) { $0 + abs(Double($1.0) - Double($1.1)) } / Double(values.count) / 257
        }
    }

    private func settings(_ values: [String: FilmValue] = [:], film: String? = nil, paper: String? = nil) -> FilmSettings {
        var settings = FilmSettings(values: values)
        if let film { settings.film = film }
        if let paper { settings.paper = paper }
        return settings
    }

    private func render(_ renderer: FilmRenderer, _ settings: FilmSettings, tier: FilmTier = .live) async throws -> Print {
        try Print(try await renderer.render(settings, tier: tier))
    }

    /// A render by a renderer that has made no other.
    private func fresh(_ source: CGImage, _ settings: FilmSettings) async throws -> Print {
        let renderer = FilmRenderer()
        _ = try await renderer.open(.picture(source))
        let print = try await render(renderer, settings)
        await renderer.close()
        return print
    }

    // MARK: - The catalog

    @Test func everyProfileIsListedWithAPrintMaterialThatExists() async throws {
        let stocks = try await FilmRenderer().catalog()
        let profiles = try FilmCatalog.dataDirectory().appendingPathComponent("profiles")
        let names = try FileManager.default.contentsOfDirectory(atPath: profiles.path).filter { $0.hasSuffix(".json") }
        #expect(Set(stocks.map { $0.id + ".json" }) == Set(names) && stocks.count == names.count)
        let byID = Dictionary(uniqueKeysWithValues: stocks.map { ($0.id, $0) })
        for stock in stocks {
            #expect(!stock.name.isEmpty && stock.name != stock.id, "\(stock.id) has no name")
            switch stock.group {
            case .slide, .paper, .printFilm: #expect(stock.targetPrint == nil, "\(stock.id)")
            case .colorNegative, .cineNegative, .blackAndWhite:
                let print = try #require(stock.targetPrint.flatMap { byID[$0] }, "\(stock.id) names no print material")
                #expect(print.isPrintMaterial && print.isBlackAndWhite == stock.isBlackAndWhite, "\(stock.id)")
            }
        }
        #expect(Set(stocks.map(\.group)) == Set(FilmStock.Group.allCases))
        // Derived profiles take what they don't say from their base.
        #expect(byID["cinestill_800t"]?.group == .colorNegative && byID["cinestill_800t"]?.targetPrint == "kodak_2383")
        #expect(byID["kodak_elite_chrome_200"]?.group == .slide)
        #expect(byID["kodak_royal_supra_200"]?.group == .colorNegative)
        #expect(byID["kodak_vision2_250d"]?.group == .cineNegative)
        #expect(byID["kodak_double_x_5222"]?.group == .blackAndWhite)
        #expect(byID["kodak_2383"]?.group == .printFilm && byID["ilford_multigrade_iv_rc"]?.group == .paper)
    }

    @Test func parametersAndGaugesComeFromTheEngine() async throws {
        let renderer = FilmRenderer()
        let parameters = try await renderer.parameters()
        let byName = Dictionary(uniqueKeysWithValues: parameters.map { ($0.name, $0) })
        #expect(byName["output_color_space"] == nil && byName["input_color_space"] == nil)
        #expect(byName["auto_exposure"]?.defaultValue == .bool(false))
        #expect(byName["filter_shift_scale"]?.defaultValue == .number(40))
        #expect(byName["exposure_compensation_ev"]?.range == -8 ... 8)
        #expect(byName["grain_seed"]?.isInteger == true)
        #expect(byName["print_exposure"]?.isPrintSide == true && byName["grain_amount"]?.isPrintSide == false)
        let formats = try await renderer.filmEdgeFormats()
        let square = try #require(formats.first { $0.name == "120_6x6" })
        #expect(square.acrossMM == 56 && square.alongMM == 56 && square.filmMM == 61)
        #expect(formats.contains { $0.name == "135" } && formats.contains { $0.name == "65_15perf" })
    }

    // MARK: - Renders

    @Test func everyFilmRendersOnItsOwnPrintMaterial() async throws {
        let renderer = FilmRenderer()
        _ = try await renderer.open(.picture(try picture()))
        var seen: [FilmStock.Group: Int] = [:]
        for stock in try await renderer.catalog() where !stock.isPrintMaterial {
            let print = try await render(renderer, settings(film: stock.id))
            #expect(print.width == 96 && print.height == 64)
            #expect((0.12 ... 0.85).contains(print.brightness), "\(stock.id): \(print.brightness)")
            // A color film on the wrong pack, or a black-and-white one on a color paper, comes out orange.
            let cast = abs(print.mean(0) - print.mean(2))
            if stock.isBlackAndWhite { #expect(print.color < 0.01, "\(stock.id): \(print.color)") }
            else { #expect(cast < 0.2 && print.color > 0.1, "\(stock.id): \(print.mean(0)) \(print.mean(2))") }
            seen[stock.group, default: 0] += 1
        }
        #expect(seen.count == 4)
        // One engine session served them all: a change of stock is a change, not a new frame.
        #expect(await renderer.opens == 1)
    }

    /// Grain is left off where two renders are compared exactly: the engine's reprint of a kept negative draws it a
    /// hair differently from the render that developed it.
    private let still: [String: FilmValue] = ["grain_active": .bool(false)]

    @Test func everyPrintMaterialPrints() async throws {
        let renderer = FilmRenderer()
        let source = try picture()
        _ = try await renderer.open(.picture(source))
        for paper in try await renderer.catalog() where paper.isPrintMaterial {
            let film = paper.isBlackAndWhite ? "kodak_tri_x_400" : paper.group == .printFilm ? "kodak_vision3_250d" : "kodak_portra_400"
            let print = try await render(renderer, settings(still, film: film, paper: paper.id))
            #expect((0.12 ... 0.85).contains(print.brightness), "\(paper.id): \(print.brightness)")
            #expect(try await fresh(source, settings(still, film: film, paper: paper.id)).difference(print) < 0.01, "\(paper.id)")
        }
    }

    /// A multigrade paper's grade is its contrast; mid gray stays about where it was.
    @Test func paperGradesChangeContrastAndHoldMidGray() async throws {
        let renderer = FilmRenderer()
        _ = try await renderer.open(.picture(try picture()))
        func ramp(_ grade: String?) async throws -> (spread: Double, middle: Double) {
            var values = still
            if let grade { values["paper_grade"] = .text(grade) }
            let print = try await render(renderer, settings(values, film: "kodak_tri_x_400", paper: "ilford_multigrade_iv_rc"))
            return (print[x: 70, y: 16][1] - print[x: 25, y: 16][1], print[x: 43, y: 16][1])
        }
        let soft = try await ramp("00"), usual = try await ramp(nil), hard = try await ramp("5")
        #expect(soft.spread < usual.spread && usual.spread < hard.spread, "\(soft) \(usual) \(hard)")
        #expect(abs(soft.middle - usual.middle) < 0.15 && abs(hard.middle - usual.middle) < 0.15,
                "\(soft) \(usual) \(hard)")
    }

    /// What the engine is told: the Grain amount times the film's own, and a grade as its filter pack and exposure.
    @Test func grainAndPaperGradeAreTurnedIntoEngineSettings() throws {
        let catalog = try FilmCatalog(data: FilmCatalog.dataDirectory())
        func plan(_ settings: FilmSettings) -> [String: FilmValue] {
            FilmRenderPlan(settings: settings, isRAW: false, width: 96, height: 64, catalog: catalog, formats: [],
                           defaults: [:], integers: []).params
        }
        #expect(plan(settings())["grain_amount"] == .number(1.06))
        #expect(plan(settings(["grain_amount": .number(0.5)]))["grain_amount"] == .number(0.53))
        #expect(catalog.grainAmount(of: "fujifilm_superia_100") == 0.32)
        // Every film has a figure of its own.
        let data = try Data(contentsOf: FilmCatalog.dataDirectory().appendingPathComponent("film_grain.json"))
        let figures = try JSONDecoder().decode([String: Double].self, from: data)
        #expect(Set(figures.keys) == Set(catalog.stocks.filter { !$0.isPrintMaterial }.map(\.id)))

        let silver = plan(settings(["paper_grade": .text("4"), "print_exposure": .number(2), "y_filter_shift": .number(0.5)],
                                   film: "kodak_tri_x_400", paper: "ilford_multigrade_iv_rc"))
        #expect(silver["paper_grade"] == nil && silver["y_filter_shift"] == .number(0))
        #expect(silver["m_filter_neutral"] == .number(39.1) && silver["y_filter_neutral"] == .number(0))
        #expect(silver["print_exposure"] == .number(2 * 1.334))
        // A color paper takes no grade, and keeps its own pack.
        let color = plan(settings(["paper_grade": .text("4")]))
        #expect(color["paper_grade"] == nil && color["print_exposure"] == nil && color["y_filter_neutral"] != .number(0))
    }

    /// The window treats one pair as printing from a measured table; an engine update that adds another would show here.
    @Test func onlyPortraOnPortraEnduraPrintsFromAMeasuredTable() throws {
        let index = try Data(contentsOf: FilmCatalog.dataDirectory().appendingPathComponent("minilab/index.json"))
        let root = try #require(JSONSerialization.jsonObject(with: index) as? [String: Any])
        let pairs = try #require(root["pairs"] as? [String: Any])
        #expect(Array(pairs.keys) == ["kodak_portra_400|kodak_portra_endura"])
    }

    /// A combination the engine refuses says so, and the next render is made as if it had never been asked for.
    @Test func aRefusedRenderLeavesNoTrace() async throws {
        let renderer = FilmRenderer()
        _ = try await renderer.open(.picture(try picture()))
        let plain = try await render(renderer, settings(still))
        let refused = settings(["dir_couplers_amount": .number(2), "density_curve_gamma": .number(2)])
        let error = await #expect(throws: FilmError.self) { _ = try await renderer.render(refused, tier: .live) }
        // Said in the window's own words, not the engine's.
        #expect(error?.message.contains("Coupler amount") == true, "\(error?.message ?? "")")
        #expect(try await render(renderer, settings(still)).difference(plain) < 0.01)
    }

    /// Settings left out mean their defaults, whatever an earlier render was asked for.
    @Test func removingASettingReturnsItsDefault() async throws {
        let renderer = FilmRenderer()
        let source = try picture()
        _ = try await renderer.open(.picture(source))
        let plain = try await render(renderer, settings())
        let changed = try await render(renderer, settings([
            "exposure_compensation_ev": .number(1), "grain_amount": .number(2), "m_filter_neutral": .number(20),
            "y_filter_shift": .number(0.5), "halation_active": .bool(false), "auto_exposure": .bool(true),
            "grain_seed": .number(7.5),
        ]))
        #expect(changed.difference(plain) > 3)
        #expect(try await render(renderer, settings()).difference(plain) < 0.1)
        #expect(try await fresh(source, settings()).difference(plain) < 0.1)
        // Asking for the same thing again changes nothing in the engine.
        let changes = await renderer.changes
        _ = try await render(renderer, settings())
        #expect(await renderer.changes == changes)
        #expect(await renderer.opens == 1)
    }

    @Test func aFilmPrintsTheSameWhateverCameBefore() async throws {
        let renderer = FilmRenderer()
        let source = try picture()
        _ = try await renderer.open(.picture(source))
        /// The same picture from this renderer, with its history, and from one that has none.
        func matches(_ asked: FilmSettings) async throws -> Print {
            let print = try await render(renderer, asked)
            #expect(try await fresh(source, asked).difference(print) < 0.01, "\(asked.values)")
            return print
        }
        let color = try await matches(settings(still))
        let silver = try await matches(settings(still, film: "kodak_tri_x_400"))
        #expect(silver.color < 0.01)
        _ = try await matches(settings(still, film: "kodak_ektachrome_100"))
        // A paper grade is the window's setting: it leaves nothing behind for the next pair.
        _ = try await matches(settings(still.merging(["paper_grade": .text("5")]) { $1 }, film: "kodak_tri_x_400",
                                       paper: "ilford_multigrade_iv_rc"))
        // A pair with no filter pack of its own must not keep the last one's.
        _ = try await matches(settings(still, film: "kodak_tri_x_400", paper: FilmSettings.defaultPaper))
        #expect(try await matches(settings(still)).difference(color) < 0.01)
        // A caller's own filter pack holds across a change of stock.
        var pack = settings(still, film: "kodak_gold_200")
        let own = try await matches(pack)
        pack.values["m_filter_neutral"] = .number(150)
        #expect(try await matches(pack).difference(own) > 3)
        pack.film = "kodak_ektar_100"
        let kept = try await matches(pack)
        pack.values["m_filter_neutral"] = nil
        #expect(try await matches(pack).difference(kept) > 3)
        #expect(await renderer.opens == 1)
    }

    @Test func aDigitalIntermediateIsViewedThroughTheCube() async throws {
        let renderer = FilmRenderer()
        let source = try picture()
        _ = try await renderer.open(.picture(source))
        let printed = try await render(renderer, settings())
        let intermediate = try await render(renderer, settings(["digital_intermediate": .bool(true)]))
        #expect(intermediate.difference(printed) > 3)
        // Cineon code itself is flat and gray; through the cube the ramp keeps its black and white.
        #expect(intermediate[x: 1, y: 8][0] < 0.25 && intermediate[x: 94, y: 8][0] > 0.7)
        #expect(abs(intermediate[x: 48, y: 8][0] - intermediate[x: 48, y: 8][2]) < 0.08)
        // The channels keep their places: the red bar stays red, the blue one blue.
        #expect(intermediate[x: 12, y: 48][0] > intermediate[x: 12, y: 48][2] + 0.1)
        #expect(intermediate[x: 60, y: 48][2] > intermediate[x: 60, y: 48][0] + 0.1)
        #expect(try await render(renderer, settings()).difference(printed) < 0.1)
        // A slide has no negative to reverse: it is scanned either way.
        let slide = try await render(renderer, settings(film: "kodak_ektachrome_100"))
        let still = try await render(renderer, settings(["digital_intermediate": .bool(true)], film: "kodak_ektachrome_100"))
        #expect(still.difference(slide) < 0.1)
    }

    // MARK: - Transparency

    @Test func transparencyIsKeptAtEveryTier() async throws {
        let renderer = FilmRenderer()
        let source = try picture(2400, 1200) { $0 < 800 ? 0 : $0 < 1600 ? 0.5 : 1 }
        #expect(try await renderer.open(.picture(source)) == CGSize(width: 2400, height: 1200))
        let live = try await render(renderer, settings())
        #expect(live.width == 1600 && live.height == 800)
        for (x, alpha) in [(100, 0.0), (800, 0.5), (1500, 1.0)] {
            let pixel = live[x: x, y: 100]
            #expect(abs(pixel[3] - alpha) < 0.01, "\(x): \(pixel[3])")
            #expect(pixel[0] <= pixel[3] + 0.001 && pixel[1] <= pixel[3] + 0.001 && pixel[2] <= pixel[3] + 0.001)
        }
        // The half-transparent columns are printed from their own color, not one darkened by their opacity.
        let opaque = try await fresh(try picture(2400, 1200), settings())
        #expect(abs(live[x: 800, y: 100][0] / 0.5 - opaque[x: 800, y: 100][0]) < 0.08)
        let full = try await render(renderer, settings(), tier: .full)
        #expect(full.width == 2400 && full[x: 100, y: 600][3] == 0 && full[x: 2300, y: 600][3] == 1)

        // The transparency follows the engine's turns and flips.
        let turned = try await render(renderer, settings(["geometry_quarter_turns": .number(1)]))
        #expect(turned.width == 800 && turned.height == 1600)
        #expect(turned[x: 400, y: 50][3] == 0 && turned[x: 400, y: 1550][3] == 1 || turned[x: 400, y: 50][3] == 1 && turned[x: 400, y: 1550][3] == 0)
        let flipped = try await render(renderer, settings(["geometry_flip_h": .bool(true)]))
        #expect(flipped[x: 100, y: 100][3] == 1 && flipped[x: 1500, y: 100][3] == 0)
    }

    /// The turned and flipped transparency has to land where the engine puts the picture.
    @Test(arguments: 0 ..< 4, [false, true])
    func transparencyTurnsWithThePicture(turns: Int, flipped: Bool) async throws {
        // Black where transparent, so the print shows where the engine moved it.
        let width = 120, height = 80
        let context = try #require(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(CGColor(srgbRed: 0.8, green: 0.8, blue: 0.8, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.setFillColor(CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 0.5))
        context.setBlendMode(.copy)
        context.fill(CGRect(x: 0, y: 50, width: 45, height: 30))
        let renderer = FilmRenderer()
        _ = try await renderer.open(.picture(try #require(context.makeImage())))
        let print = try await render(renderer, settings([
            "geometry_quarter_turns": .number(Double(turns)), "geometry_flip_h": .bool(flipped), "grain_active": .bool(false),
        ]))
        #expect(print.width == (turns % 2 == 0 ? width : height))
        var wrong = 0
        for y in 0 ..< print.height {
            for x in 0 ..< print.width {
                let pixel = print[x: x, y: y]
                let dark = pixel[0] / max(pixel[3], 0.01) < 0.35, clear = pixel[3] < 0.75
                if dark != clear { wrong += 1 }
            }
        }
        // Only the corner's own edge pixels may disagree.
        #expect(wrong < 80, "\(turns) turns, flipped \(flipped): \(wrong) pixels")
    }

    // MARK: - The film edge

    @Test(arguments: ["135", "135_half", "120_645", "120_6x6", "120_6x9", "135_xpan", "8_super", "65_5perf"])
    func theFilmEdgeSurroundsTheGate(format: String) async throws {
        for (width, height) in [(400, 300), (300, 400)] {
            let renderer = FilmRenderer()
            _ = try await renderer.open(.picture(try picture(width, height) { $0 < 100 ? 0 : 1 }))
            let edged = settings(["overscan_active": .bool(true), "overscan_format": .text(format)])
            let print = try await render(renderer, edged)
            let gauge = try #require(try await renderer.filmEdgeFormats().first { $0.name == format })
            let gate = FilmRenderPlan.gate(gauge, pair: false, in: FilmCrop(x: 0, y: 0, width: width, height: height))
            #expect((gate.width >= gate.height) == (width >= height) || gate.width == gate.height)
            #expect(print.width > gate.width && print.height > gate.height, "\(format) \(width)x\(height): \(print.width)x\(print.height)")
            #expect(stride(from: 3, to: print.values.count, by: 4).allSatisfy { print.values[$0] == 65535 })
            // The canvas is the same as for a picture that already had the gate's shape: the film is laid out on
            // the cut, not on what it was cut from.
            // (To a few pixels: cutting an already cut picture can round one row further.) Cut by the engine, a
            // square from a 4:3 picture comes out on a canvas hundreds of pixels off.
            let precut = try await fresh(try picture(gate.width, gate.height), edged)
            #expect(abs(precut.width - print.width) <= 4 && abs(precut.height - print.height) <= 4,
                    "\(format): \(print.width)x\(print.height), precut \(precut.width)x\(precut.height)")

            // Off again, the whole picture comes back.
            let plain = try await render(renderer, settings())
            #expect(plain.width == width && plain.height == height)
            #expect(plain[x: 50, y: height / 2][3] == 0)
        }
    }

    @Test func aHalfFramePairIsCutToItsTwoGates() {
        let half = FilmEdgeFormat(name: "135_half", filmMM: 35, acrossMM: 24, alongMM: 18)
        let cut = FilmRenderPlan.gate(half, pair: true, in: FilmCrop(x: 0, y: 0, width: 600, height: 300))
        #expect(cut.height == 300 && cut.width == Int((300.0 * 37 / 24).rounded()) && cut.x == (600 - cut.width) / 2)
    }

    // MARK: - Camera RAW

    /// Camera files are too large to keep in the project: set `TEST_RUNNER_RAW_FILE` to one's path to run these on it.
    private var file: URL? { ProcessInfo.processInfo.environment["RAW_FILE"].map { URL(fileURLWithPath: $0) } }

    @Test func aCameraRawIsDevelopedFromLinearLight() async throws {
        guard let file else { return }
        let pixels = try FilmPixels(raw: file)
        #expect(pixels.isRAW && pixels.alpha == nil && pixels.rgb.count == pixels.width * pixels.height * 3)
        let renderer = FilmRenderer()
        let size = try await renderer.open(.raw(file))
        #expect(size == CGSize(width: pixels.width, height: pixels.height) && size.width > 2000)
        #expect(try await renderer.parameters().first { $0.name == "auto_exposure" }?.defaultValue == .bool(true))
        let print = try await render(renderer, settings())
        #expect((1598 ... 1600).contains(max(print.width, print.height)))
        #expect((0.15 ... 0.75).contains(print.brightness), "\(print.brightness)")
        Swift.print(String(format: "RAW %@: %dx%d, brightest %.3f, print %.3f", file.lastPathComponent, pixels.width,
                           pixels.height, pixels.rgb.max() ?? 0, print.brightness))
        await renderer.close()
    }

    /// A file the decoder starts dark or green of its camera's preview is put right for film as it is for an import.
    @Test func aCameraRawTakesThePreviewsExposureAndTint() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).dng")
        defer { try? FileManager.default.removeItem(at: url) }
        try SyntheticRAW.write(to: url)
        func mean(_ pixels: FilmPixels) -> [Float] {
            (0 ..< 3).map { c in stride(from: c, to: pixels.rgb.count, by: 3).reduce(Float(0)) { $0 + pixels.rgb[$1] } / Float(pixels.rgb.count / 3) }
        }
        var shot = try #require(RawImporter.asShot(url))
        #expect(shot.previewExposure == 0 && shot.previewTintOffset == 0)
        let plain = try FilmPixels(raw: url)
        #expect(try FilmPixels(raw: url, asShot: shot).rgb == plain.rgb)
        shot.previewExposure = 1
        let brighter = mean(try FilmPixels(raw: url, asShot: shot)), before = mean(plain)
        #expect((0 ..< 3).allSatisfy { abs(brighter[$0] / before[$0] - 2) < 0.05 }, "\(before) \(brighter)")
        shot.previewExposure = 0
        shot.previewTintOffset = 30
        let pinker = mean(try FilmPixels(raw: url, asShot: shot))
        #expect(pinker[1] / pinker[0] < before[1] / before[0] * 0.98, "\(before) \(pinker)")
    }

    // MARK: - Failures

    @Test func failuresAreFilmErrorsAndTheNextRenderWorks() async throws {
        let renderer = FilmRenderer()
        await #expect(throws: FilmError.self) { try await renderer.render(FilmSettings(), tier: .live) }
        let text = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).dng")
        try Data("not a RAW".utf8).write(to: text)
        defer { try? FileManager.default.removeItem(at: text) }
        await #expect(throws: FilmError.self) { try await renderer.open(.raw(text)) }
        _ = try await renderer.open(.picture(try picture()))
        let good = try await render(renderer, settings())
        for bad in [settings(film: "no_such_film"), settings(["no_such_setting": .number(1)]),
                    settings(["grain_amount": .number(99)]), settings(["grain_amount": .text("a lot")]),
                    settings(["exposure_compensation_ev": .number(.nan)]),
                    settings(["overscan_active": .bool(true), "overscan_format": .text("no_such_gauge")])] {
            await #expect(throws: FilmError.self, "\(bad.values)") { try await renderer.render(bad, tier: .live) }
            #expect(try await render(renderer, settings()).difference(good) < 0.1)
        }
        await renderer.close()
        await #expect(throws: FilmError.self) { try await renderer.render(FilmSettings(), tier: .live) }
        // Closed is not spent.
        _ = try await renderer.open(.picture(try picture()))
        #expect(try await render(renderer, settings()).difference(good) < 0.1)
    }
}
