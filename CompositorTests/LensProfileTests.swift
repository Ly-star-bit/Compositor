import CoreGraphics
import Foundation
import ImageIO
import Testing
@testable import Compositor

/// Camera Raw's lens profiles: the database and what it makes of a photo's metadata, that a lens's faults are taken out as
/// Lensfun measured them, at every depth, and that settings draw the same without the database.
@MainActor struct LensProfileTests {
    private func database() async throws -> LensProfiles { try #require(await LensProfiles.load()) }

    @Test func theDatabaseIsWholeAndEveryLensCanBeUsed() async throws {
        let profiles = try await database()
        #expect(profiles.cameras.count == 1062 && profiles.lenses.count == 1481)
        #expect(Set(profiles.lenses.map(\.id)).count == profiles.lenses.count)
        var bent = 0, unusable: [String] = []
        for lens in profiles.lenses {
            for calibration in lens.calibrations {
                let focals = calibration.focals ?? 50...50
                for focal in [focals.lowerBound, (focals.lowerBound + focals.upperBound) / 2, focals.upperBound] {
                    let profile = profiles.resolve(lens, crop: calibration.crop, focal: focal, aperture: 5.6, distance: 0)
                    if !profile.isValid { unusable.append("\(lens.title) at \(focal)") }
                    if !profile.distortion.isEmpty { bent += 1 }
                }
            }
        }
        #expect(unusable.isEmpty)
        #expect(bent > 4000)
        // Not a database: refused, not trusted.
        let url = try #require(Bundle.main.url(forResource: "LensProfiles", withExtension: "bin")), file = try Data(contentsOf: url)
        #expect(LensProfiles(Data()) == nil && LensProfiles(file.prefix(5000)) == nil && LensProfiles(Data("LNP1".utf8) + Data(repeating: 7, count: 900)) == nil)
    }

    /// Where Lensfun's own steps, followed from its source and its files, find a pixel and its red and blue in the photo,
    /// and how much light the lens lost there: between focal lengths, on smaller sensors, upright, and by all its formulas.
    @Test func itFindsWhatLensfunDoes() async throws {
        let profiles = try await database()
        let cases: [(lens: String, crop: Double, focal: Double, aperture: Double, distance: Double, width: Double, height: Double, points: [[Double]])] = [
            ("Canon EF 24-105mm f/4L IS USM", 1.0, 31.0, 5.0, 1000.0, 600, 400, [
                [0.0000, 0.0000, 1.1690, 0.7787, 0.9220, 0.6142, 1.1869, 0.7906, 0.423110],
                [186.0000, 48.0000, 186.8834, 49.1791, 186.7892, 49.0534, 186.8682, 49.1589, 0.852574],
                [599.0000, 200.0000, 596.4119, 199.9957, 596.6587, 199.9961, 596.4190, 199.9957, 0.642750]]),
            ("Canon EF 24-105mm f/4L IS USM", 1.0, 24.0, 4.0, 1000.0, 400, 600, [
                [0.0000, 0.0000, 11.2512, 16.8908, 11.0497, 16.5883, 11.2634, 16.9092, 0.281533],
                [240.0000, 599.0000, 237.9833, 584.0866, 238.0256, 584.3991, 237.9835, 584.0881, 0.542211]]),
            ("Canon EF 24-105mm f/4L IS USM", 1.611, 90.0, 7.1, 3.0, 600, 400, [
                [0.0000, 0.0000, -1.9700, -1.3122, -1.8221, -1.2137, -1.8476, -1.2307, 0.858112],
                [360.0000, 399.0000, 359.8838, 398.6170, 359.8535, 398.5170, 359.8731, 398.5814, 0.949851]]),
            ("FE 24-70mm f/2.8 GM", 1.0, 58.0, 3.2, 20.0, 600, 400, [
                [0.0000, 0.0000, -9.7451, -6.4913, -9.7256, -6.4783, -9.7252, -6.4781, 0.500530],
                [599.0000, 200.0000, 604.0708, 200.0085, 604.0517, 200.0084, 604.0513, 200.0084, 0.738739]]),
            ("E 16mm f/2.8", 1.534, 16.0, 4.5, 1000.0, 600, 400, [
                [0.0000, 0.0000, -1.5159, -1.0098, -1.5271, -1.0172, -1.6739, -1.1150, 0.235633],
                [186.0000, 48.0000, 187.4948, 49.9953, 187.4094, 49.8812, 187.5288, 50.0407, 0.689014]]),
            ("Lumix G X Vario 12-35mm f/2.8 Asph. Power OIS", 2.0, 20.0, 4.0, 1000.0, 400, 300, [
                [0.0000, 0.0000, 0.7953, 0.5960, 0.7383, 0.5532, 0.7936, 0.5947, 1.000000],
                [399.0000, 150.0000, 398.2465, 149.9981, 398.3036, 149.9983, 398.2483, 149.9981, 1.000000]]),
            ("Canon PowerShot G12 & compatibles (Standard)", 4.6, 12.0, 4.0, 1000.0, 400, 300, [
                [0.0000, 0.0000, 7.4163, 5.5576, 7.3315, 5.4940, 7.3870, 5.5356, 1.000000],
                [240.0000, 299.0000, 239.5025, 297.1637, 239.5198, 297.2275, 239.5089, 297.1873, 1.000000]]),
            ("E 24mm f/1.8 ZA", 1.534, 24.0, 4.0, 1000.0, 600, 400, [
                [0.0000, 0.0000, -4.3731, -2.9129, -4.4946, -2.9939, -4.4338, -2.9534, 1.000000],
                [186.0000, 48.0000, 185.9819, 47.9759, 185.9365, 47.9153, 185.9592, 47.9456, 1.000000]]),
        ]
        for item in cases {
            let lens = try #require(profiles.lenses.first { $0.model == item.lens }, "\(item.lens)")
            let profile = profiles.resolve(lens, crop: item.crop, focal: item.focal, aperture: item.aperture, distance: item.distance)
            let radius = hypot(item.width, item.height) / 2, center = ((item.width - 1) / 2, (item.height - 1) / 2)
            for point in item.points {
                let x = point[0] - center.0, y = point[1] - center.1, d = profile.distortion
                let r = hypot(x, y) / radius, bend = 1 + d[0] * r + d[1] * r * r + d[2] * r * r * r + d[3] * r * r * r * r
                let there = r * bend
                func at(_ terms: [Double]) -> Double { terms.isEmpty ? bend : bend * (terms[0] + terms[1] * there + terms[2] * there * there) }
                let v = profile.vignetting.isEmpty ? [0, 0, 0] : profile.vignetting
                let light = 1 + v[0] * pow(there, 2) + v[1] * pow(there, 4) + v[2] * pow(there, 6)
                for (found, expected) in [(center.0 + x * bend, point[2]), (center.1 + y * bend, point[3]), (center.0 + x * at(profile.red), point[4]),
                                          (center.1 + y * at(profile.red), point[5]), (center.0 + x * at(profile.blue), point[6]), (center.1 + y * at(profile.blue), point[7])] {
                    #expect(abs(found - expected) < 0.002, "\(item.lens) at \(item.focal): \(found), not \(expected)")
                }
                #expect(abs(light - point[8]) < 0.0001, "\(item.lens) at \(item.focal): \(light), not \(point[8])")
            }
        }
    }

    @Test func aPhotosMetadataNamesItsLens() async throws {
        let profiles = try await database()
        // As the cameras write them, and as the database has them. Nil: the metadata fits several, or none.
        let photos: [(maker: String, model: String, lens: String, focal: Double, focal35: Double?, expected: String?, crop: Double?)] = [
            ("Canon", "Canon EOS 5D Mark II", "EF24-105mm f/4L IS USM", 24, nil, "Canon EF 24-105mm f/4L IS USM", 1),
            ("Canon", "Canon EOS R5m2", "RF85mm F1.2 L USM", 85, nil, "Canon RF 85mm F1.2L USM", 1),
            ("Canon", "Canon EOS 700D", "EF-S18-55mm f/3.5-5.6 IS STM", 18, nil, "Canon EF-S 18-55mm f/3.5-5.6 IS STM", 1.613),
            ("Canon", "Canon EOS 5D Mark III", "EF50mm f/1.8 STM", 50, nil, "Canon EF 50mm f/1.8 STM", 1),
            ("Canon", "Canon EOS 5D Mark III", "EF50mm f/1.4 USM", 50, nil, "Canon EF 50mm f/1.4 USM", 1),
            ("Canon", "Canon EOS 6D", "24-70mm F2.8 DG OS HSM | Art 017", 24, nil, "Sigma 24-70mm F2.8 DG OS HSM | Art 017", 1),
            ("NIKON CORPORATION", "NIKON D7000", "18.0-105.0 mm f/3.5-5.6", 18, 27, "Nikon Nikkor AF-S 18-105mm f/3.5-5.6G DX ED VR", 1.523),
            ("NIKON CORPORATION", "NIKON Z 6_2", "NIKKOR Z 24-70mm f/2.8 S", 24, 24, "Nikon Nikkor Z 24-70mm f/2.8 S", 1),
            ("NIKON CORPORATION", "NIKON D810", "24.0-70.0 mm f/2.8", 24, 24, nil, 1),
            ("SONY", "ILCE-7M3", "FE 24-70mm F2.8 GM", 24, 24, "Sony FE 24-70mm f/2.8 GM", 1),
            // Set to use the middle of its sensor.
            ("SONY", "ILCE-7M3", "FE 24-70mm F2.8 GM", 50, 75, "Sony FE 24-70mm f/2.8 GM", 1.5),
            // With a converter on: outside what was measured.
            ("Canon", "Canon EOS 5D Mark III", "EF70-200mm f/2.8L IS II USM", 280, nil, nil, 1),
            ("SONY", "ILCE-7M3", "ZEISS Batis 2/25", 25, 25, "Zeiss Batis 25mm f/2", 1),
            ("FUJIFILM", "X-T3", "XF23mmF1.4 R", 23, 35, "Fujifilm XF 23mm f/1.4 R", 1.529),
            ("FUJIFILM", "GFX 50S", "GF63mmF2.8 R WR", 63, 50, "Fujifilm GF63mmF2.8 R WR", 0.79),
            ("OLYMPUS CORPORATION", "E-M5MarkII", "OLYMPUS M.12-40mm F2.8", 12, 24, "Olympus M.Zuiko Digital ED 12-40mm f/2.8 Pro", 2),
            ("Panasonic", "DMC-LX3", "", 5.1, 24, "Leica DMC-LX3 & compatibles (Standard)", 4.7),
            ("RICOH IMAGING COMPANY, LTD.", "PENTAX K-1", "HD PENTAX-D FA 24-70mm F2.8ED SDM WR", 24, 24, "HD Pentax-D FA 24-70mm f/2.8 ED SDM WR", 1),
            ("Apple", "iPhone 15 Pro", "iPhone 15 Pro back triple camera 6.86mm f/1.78", 6.86, 24, nil, nil),
        ]
        for item in photos {
            let photo = LensPhoto(maker: item.maker, model: item.model, lens: item.lens, focal: item.focal, focal35: item.focal35, aperture: 4)
            let match = profiles.match(photo)
            #expect(match.lens?.title == item.expected, "\(item.model), \(item.lens)")
            if let crop = item.crop { #expect(abs((match.crop ?? 0) - crop) < 0.01, "\(item.model): \(match.crop ?? 0)") }
            #expect((profiles.profile(of: photo, match) != nil) == (item.expected != nil))
        }
        // Which of several is asked, the camera's own maker's first; a phone nobody measured gets nothing of another's.
        let nikon = profiles.match(LensPhoto(maker: "NIKON CORPORATION", model: "NIKON D810", lens: "24.0-70.0 mm f/2.8", focal: 24, aperture: 2.8))
        #expect(nikon.suggestions.count > 2 && nikon.suggestions[0].maker == "Nikon")
        #expect(profiles.match(LensPhoto(maker: "Apple", model: "iPhone 15 Pro", lens: "iPhone 15 Pro back triple camera 6.86mm f/1.78", focal: 6.86, focal35: 24)).suggestions.isEmpty)
        #expect(profiles.search("24-70 f2.8 gm").map(\.title).contains("Sony FE 24-70mm f/2.8 GM"))
        #expect(profiles.search("70", maker: "Tamron").allSatisfy { $0.maker == "Tamron" } && profiles.search("no such lens").isEmpty)
    }

    // MARK: Pictures

    /// The wide end of a zoom, straight from Lensfun's file: a, b and c, the radius in halves of the short side.
    private static let ptlens = (a: 0.017263, b: -0.049244, c: 0.0)

    /// Lines every 40 pixels, across (`rows`) or down, as a photo the published formula bent: a point at Ru is found at
    /// Rd = aRu⁴ + bRu³ + cRu² + (1 − a − b − c)Ru.
    private func bentLines(_ width: Int, _ height: Int, rows: Bool) throws -> CGImage {
        let context = try DeepLayer.context(width: width, height: height, hdr: false)
        let data = context.data!.assumingMemoryBound(to: UInt16.self), k = Self.ptlens, unit = Double(min(width, height)) / 2
        for y in 0..<height { for x in 0..<width {
            let dx = Double(x) - Double(width - 1) / 2, dy = Double(y) - Double(height - 1) / 2, bent = hypot(dx, dy) / unit
            var r = bent
            for _ in 0..<30 {
                let value = ((k.a * r + k.b) * r + k.c) * r * r + (1 - k.a - k.b - k.c) * r - bent
                r -= value / ((4 * k.a * r + 3 * k.b) * r * r + 2 * k.c * r + 1 - k.a - k.b - k.c)
            }
            let along = (rows ? dy : dx) * (bent > 0 ? r / bent : 1), line = along - (along / 40).rounded() * 40
            let value = UInt16(60000 - 50000 * exp(-line * line / 4))
            let at = y * context.bytesPerRow / 2 + x * 4
            for c in 0..<3 { data[at + c] = value }
            data[at + 3] = 65535
        } }
        return context.makeImage()!
    }

    /// Where the lines cross each row (or column) of a picture, by their darkness: the most any strays from straight, and
    /// how far apart they are.
    private func lines(_ image: CGImage, rows: Bool) throws -> (strays: Double, spacing: Double) {
        let pixels = try values(image), length = rows ? image.width : image.height, across = rows ? image.height : image.width
        func dark(_ a: Int, _ c: Int) -> Double { 60000 - pixels[(rows ? c * image.width + a : a * image.width + c) * 4] * 65535 }
        var lines: [[Double]] = []
        for a in stride(from: 4, to: length - 4, by: 7) {
            var c = 3, found: [Double] = []
            while c < across - 3 {
                // One line's middle: a peak of darkness and the weight around it.
                if dark(a, c) > 25000, dark(a, c) >= dark(a, c - 1), dark(a, c) > dark(a, c + 1) {
                    var sum = 0.0, weight = 0.0
                    for o in max(0, c - 7)...min(across - 1, c + 7) { let d = max(0, dark(a, o)); sum += d * Double(o); weight += d }
                    if c > 8, c < across - 9 { found.append(sum / weight) }
                    c += 8
                } else { c += 1 }
            }
            for position in found {
                if let near = lines.firstIndex(where: { abs($0.last! - position) < 9 }) { lines[near].append(position) } else { lines.append([position]) }
            }
        }
        let whole = lines.filter { $0.count > length / 7 / 2 }
        try #require(whole.count >= 6)
        let middles = whole.map { ($0.min()! + $0.max()!) / 2 }.sorted()
        return (whole.map { $0.max()! - $0.min()! }.max()!, (middles.last! - middles.first!) / Double(middles.count - 1))
    }

    /// Premultiplied, 0–1 up to white.
    private func values(_ image: CGImage) throws -> [Double] {
        let hdr = DeepLayer.isHDR(image), context = try DeepLayer.context(width: image.width, height: image.height, hdr: hdr)
        BrushRaster.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height), mask: false, context: context)
        let data = context.data!.assumingMemoryBound(to: UInt16.self), row = context.bytesPerRow / 2
        return (0..<image.height).flatMap { y in (0..<image.width * 4).map { x in hdr ? Double(Float(Float16(bitPattern: data[y * row + x]))) : Double(data[y * row + x]) / 65535 } }
    }

    private func wide(aperture: Double = 0) async throws -> CameraRawLensProfile {
        let profiles = try await database(), lens = try #require(profiles.lenses.first { $0.model == "Canon EF 24-105mm f/4L IS USM" })
        return profiles.resolve(lens, crop: 1, focal: 24, aperture: aperture, distance: 0)
    }

    @Test func linesTheLensBentComeBackStraight() async throws {
        var lens = try await wide()
        lens.red = []; lens.blue = []
        for (width, height) in [(900, 600), (600, 900)] {
            for rows in [true, false] {
                let photo = try bentLines(width, height, rows: rows), bent = try lines(photo, rows: rows)
                for sixteenBit in [true, false] {
                    let result = try lens.corrected(photo, distorts: 1, lightens: 1, sixteenBit: sixteenBit), straight = try lines(result, rows: rows)
                    #expect(result.width == width && result.height == height)
                    #expect(bent.strays > 4 && straight.strays < 0.12, "\(width)×\(height), rows \(rows): \(bent.strays) before, \(straight.strays) after")
                    // Lensfun's formula also shrinks the picture's middle by 1 − a − b − c; the frame it's fitted to does the rest.
                    let scale = lens_profile_scale(width, height, lens.distortion), middle = 1 - Self.ptlens.a - Self.ptlens.b - Self.ptlens.c
                    #expect(abs(straight.spacing - 40 * middle / scale) < 0.05)
                }
                let half = try lines(try lens.corrected(photo, distorts: 0.5, lightens: 0, sixteenBit: true), rows: rows)
                #expect(half.strays < bent.strays * 0.65 && half.strays > bent.strays * 0.35)
            }
        }
    }

    @Test func theCornersComeBackAsBrightAsTheMiddle() async throws {
        var lens = try await wide(aperture: 4)
        lens.distortion = []; lens.red = []; lens.blue = []
        func encoded(_ v: Double) -> Double { v <= 0.0031308 ? v * 12.92 : 1.055 * pow(v, 1 / 2.4) - 0.055 }
        for (hdr, light) in [(false, 0.4), (true, 3.0)] {
            // An even gray, or one three times as bright as white, as the lens left it.
            let width = 300, height = 200, context = try DeepLayer.context(width: width, height: height, hdr: hdr), data = context.data!.assumingMemoryBound(to: UInt16.self)
            for y in 0..<height { for x in 0..<width {
                let r2 = (pow(Double(x) - 149.5, 2) + pow(Double(y) - 99.5, 2)) / (150 * 150 + 100 * 100), v = lens.vignetting
                let value = encoded(light * (1 + v[0] * r2 + v[1] * r2 * r2 + v[2] * r2 * r2 * r2)), at = y * context.bytesPerRow / 2 + x * 4
                for c in 0..<4 { data[at + c] = hdr ? Float16(c == 3 ? 1 : value).bitPattern : UInt16(((c == 3 ? 1 : value) * 65535).rounded()) }
            } }
            let photo = context.makeImage()!, even = encoded(light)
            func strays(_ lightens: Double, sixteenBit: Bool = true) throws -> Double {
                let pixels = try values(try lens.corrected(photo, distorts: 1, lightens: lightens, sixteenBit: sixteenBit))
                return stride(from: 0, to: pixels.count, by: 4).map { abs(pixels[$0] - even) }.max()!
            }
            #expect(try strays(0) > 0.25 * even)
            #expect(try strays(1) < (hdr ? 0.003 : 0.0001))
            #expect(try strays(0.5) > 0.04 && strays(0.5) < strays(0) * 0.7)
            if !hdr { #expect(try strays(1, sixteenBit: false) < 0.008) }
        }
    }

    @Test func redAndBlueComeBackTogether() async throws {
        var lens = try await wide()
        lens.distortion = []; lens.red = [1.004, 0, 0]; lens.blue = [0.997, 0, 0]
        // A smooth pattern whose red is found 0.4 % further out and its blue 0.3 % further in than its green.
        let width = 600, height = 400, context = try DeepLayer.context(width: width, height: height, hdr: false), data = context.data!.assumingMemoryBound(to: UInt16.self)
        for y in 0..<height { for x in 0..<width {
            for (c, k) in [1.004, 1, 0.997, 1].enumerated() {
                let u = (Double(x) - 299.5) / k, v = (Double(y) - 199.5) / k
                data[y * context.bytesPerRow / 2 + x * 4 + c] = c == 3 ? 65535 : UInt16(30000 + 20000 * sin(u / 4) * cos(v / 5))
            }
        } }
        let photo = context.makeImage()!
        func apart(_ image: CGImage) throws -> Double {
            let pixels = try values(image)
            var most = 0.0
            for y in 6..<height - 6 { for x in 6..<width - 6 {
                let at = (y * width + x) * 4
                most = max(most, abs(pixels[at] - pixels[at + 1]), abs(pixels[at + 2] - pixels[at + 1]))
            } }
            return most
        }
        #expect(try apart(photo) > 0.08)
        #expect(try apart(try lens.corrected(photo, distorts: 1, lightens: 1, sixteenBit: true)) < 0.004)
    }

    @Test func everyDepthDrawsTheSame() async throws {
        let photo = try CameraRawCompareTests.pattern(360, 240), sixteen = try DeepLayer.image(photo), hdr = try #require(try DeepLayer.hdr(photo).makeImage())
        func apart(_ one: CGImage, _ other: CGImage) throws -> Double { try zip(values(one), values(other)).map { abs(min(1, $0) - min(1, $1)) }.max()! }
        // The corners it brightens past white are cut off there in 8 and 16 bits, not in HDR.
        let lens = try await wide(aperture: 4), deep = try lens.corrected(sixteen, distorts: 1, lightens: 1, sixteenBit: true)
        let bright = try lens.corrected(hdr, distorts: 1, lightens: 1, sixteenBit: true)
        #expect(!DeepLayer.isHDR(deep) && deep.bitsPerComponent == 16 && DeepLayer.isHDR(bright))
        #expect(try values(bright).max()! > 1.05)
        #expect(try apart(bright, deep) < 0.002)
        #expect(try apart(try lens.corrected(photo, distorts: 1, lightens: 1, sixteenBit: false), deep) < 0.006)
        // The same with the rest of Camera Raw after it.
        var raw = CameraRawSettings()
        raw.optics.enableLensProfile = true; raw.optics.lens = try await wide()
        raw.exposure = 0.3; raw.contrast = 20
        let made = try raw.apply(sixteen, sixteenBit: true)
        #expect(try apart(try raw.apply(photo), made) < 0.012)
        #expect(try apart(try raw.apply(hdr, sixteenBit: true), made) < 0.012)
        // Colors outside sRGB, below zero in HDR, stay as they are away from the lens's faults.
        let context = try DeepLayer.context(width: 60, height: 40, hdr: true), data = context.data!.assumingMemoryBound(to: UInt16.self)
        for y in 0..<40 { for x in 0..<60 { for (c, v) in [Float16(1.09), -0.2, 2.5, 1].enumerated() { data[y * context.bytesPerRow / 2 + x * 4 + c] = v.bitPattern } } }
        let vivid = try values(try lens.corrected(context.makeImage()!, distorts: 1, lightens: 0, sixteenBit: true))
        #expect(abs(vivid[0] - 1.09) < 0.002 && abs(vivid[1] + 0.2) < 0.001 && abs(vivid[2] - 2.5) < 0.003)
    }

    @Test func nothingToCorrectChangesNothing() async throws {
        var lens = try await wide(aperture: 4)
        let photo = try DeepLayer.image(try CameraRawCompareTests.pattern(300, 200))
        var optics = CameraRawOpticsSettings()
        optics.enableLensProfile = true; optics.lens = lens
        optics.profileDistortion = 0; optics.profileVignetting = 0
        #expect(optics.lensCorrection != nil, "its color fringing has no slider")
        lens.red = []; lens.blue = []
        optics.lens = lens
        #expect(optics.lensCorrection == nil)
        #expect(try values(try lens.corrected(photo, distorts: 0, lightens: 0, sixteenBit: true)) == values(photo))
        var raw = CameraRawSettings()
        raw.optics = optics
        #expect(try values(try raw.apply(photo, sixteenBit: true)) == values(photo), "and it isn't the generic correction instead")
        raw.optics.enableLensProfile = false
        #expect(try raw.apply(photo, sixteenBit: true) === photo, "a lens that isn't switched on does nothing")
    }

    // MARK: Settings

    @Test func settingsKeepTheirLensAndSurviveABadOne() async throws {
        let lens = try await wide(aperture: 4)
        var raw = CameraRawSettings()
        raw.optics.enableLensProfile = true; raw.optics.lens = lens
        let data = try JSONEncoder().encode(raw)
        #expect(try JSONDecoder().decode(CameraRawSettings.self, from: data) == raw)
        #expect(data.count < 12_000)

        // From before there were lenses: the generic correction, as it was.
        var generic = raw
        generic.optics.lens = nil
        #expect(try !String(decoding: JSONEncoder().encode(generic), as: UTF8.self).contains("\"lens\""))
        #expect(generic.optics.normalized == generic.optics && !generic.optics.usesLens && generic.optics.lensCorrection == nil)
        let photo = try CameraRawCompareTests.pattern(120, 80)
        #expect(try values(generic.apply(photo)) != values(raw.apply(photo)))

        // Damaged or made up: neither the lens nor, in its place, the generic correction.
        var json = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any]), optics = try #require(json["optics"] as? [String: Any])
        let whole = try #require(optics["lens"] as? [String: Any])
        for damage in [["distortion": [1, 2]], ["distortion": [0, 1e9, 0, 0]], ["vignetting": "x"], ["red": []], ["focal": -3], ["crop": 0]] as [[String: Any]] {
            optics["lens"] = whole.merging(damage) { $1 }
            json["optics"] = optics
            let read = try JSONDecoder().decode(CameraRawSettings.self, from: JSONSerialization.data(withJSONObject: json)).optics.normalized
            #expect(read.lens == nil && !read.enableLensProfile, "\(damage)")
        }
        optics["lens"] = "nonsense"; json["optics"] = optics
        #expect(try JSONDecoder().decode(CameraRawSettings.self, from: JSONSerialization.data(withJSONObject: json)).optics.normalized.enableLensProfile == false)
    }

    private func photo(_ lens: String?, width: CGFloat = 480, height: CGFloat = 360) -> PhotoMetadata {
        var exif: [CFString: Any] = [kCGImagePropertyExifFocalLength: 24, kCGImagePropertyExifFNumber: 4]
        exif[kCGImagePropertyExifLensModel] = lens
        var photo = PhotoMetadata(properties: [kCGImagePropertyTIFFDictionary: [kCGImagePropertyTIFFMake: "Canon", kCGImagePropertyTIFFModel: "Canon EOS 5D Mark II"] as [CFString: Any],
                                               kCGImagePropertyExifDictionary: exif])
        photo.frame = CGSize(width: width, height: height)
        return photo
    }

    @Test func switchingTheProfileOnFindsThePhotosLens() async throws {
        let (session, edit) = try await CameraRawCompareTests.opened { $0.document?.photo = photo("EF24-105mm f/4L IS USM") }
        #expect(!edit.settings.cameraRaw.optics.enableLensProfile && edit.settings.cameraRaw.optics.lens == nil, "never by itself")
        await session.enableLensProfile()
        let optics = edit.settings.cameraRaw.optics, lens = try #require(optics.lens)
        #expect(optics.enableLensProfile && lens.name == "Canon EF 24-105mm f/4L IS USM" && lens.focal == 24 && lens.aperture == 4 && lens.crop == 1)
        #expect(!lens.distortion.isEmpty && !lens.vignetting.isEmpty && !lens.red.isEmpty)
        #expect(edit.settings.cameraRaw.exposure == 1.2, "the other settings stay")

        // The preview is what OK makes, and OK is one step.
        try await CameraRawCompareTests.settle(edit)
        let preview = try values(try #require(edit.preparedPreview)), steps = session.history.undoCount
        await session.commitFilter()
        #expect(session.history.undoCount == steps + 1)
        let made = try values(try #require(session.activeLayer?.asset?.image))
        #expect(preview.count == made.count && zip(preview, made).map { abs($0 - $1) }.max()! < 0.02)
        session.undo()

        // One it can't name, or can't tell: the generic correction, as before.
        for unknown in ["Homemade 1:3 lens", nil] as [String?] {
            session.document?.photo = photo(unknown)
            session.beginFilter(.cameraRaw)
            let edit = try #require(session.filterEdit)
            var settings = edit.settings
            settings.cameraRaw = CameraRawSettings()
            session.updateFilter(settings, preview: true)
            await session.enableLensProfile()
            #expect(edit.settings.cameraRaw.optics.enableLensProfile && edit.settings.cameraRaw.optics.lens == nil)
            session.cancelFilter()
        }
    }

    @Test func aLensPickedByHandIsReadAtThePhotosSettings() async throws {
        let profiles = try await database(), photo = LensPhoto(maker: "Canon", model: "Canon EOS 5D Mark II", focal: 24, aperture: 4)
        func lens(_ model: String) throws -> LensProfiles.Lens { try #require(profiles.lenses.first { $0.model == model }) }
        let zoom = try lens("Canon EF 24-105mm f/4L IS USM"), prime = try lens("Canon EF 85mm f/1.8 USM"), small = try lens("Canon EF-S 18-55mm f/3.5-5.6 IS STM")
        #expect(try await profiles.profile(zoom, for: photo, crop: 1) == wide(aperture: 4))
        // A focal length the lens hasn't isn't the photo's; without its metadata, what was typed stays.
        #expect(profiles.profile(prime, for: photo, crop: 1).focal == 85)
        var typed = profiles.profile(zoom, for: nil, crop: nil)
        #expect(typed.focal == 24 && typed.crop == 1 && typed.aperture == 0 && typed.vignetting.isEmpty)
        typed = profiles.resolve(zoom, crop: 1.5, focal: 50, aperture: 5.6, distance: 3)
        let kept = profiles.profile(try lens("Tamron SP 24-70mm f/2.8 Di VC USD"), for: nil, crop: nil, set: typed)
        #expect(kept.focal == 50 && kept.crop == 1.5 && kept.aperture == 5.6 && kept.distance == 3)
        // Measured on a smaller sensor only, it says nothing of a full frame's corners.
        let guess = profiles.profile(small, for: photo, crop: 1)
        #expect(guess.distortion.isEmpty && guess.vignetting.isEmpty && guess.red.isEmpty && guess.isValid)
        #expect(!profiles.profile(small, for: photo, crop: 1.6).distortion.isEmpty)
    }

    @Test func anImportedPhotoKeepsItsSize() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("lens-\(UUID().uuidString).jpg")
        defer { try? FileManager.default.removeItem(at: url) }
        let target = try #require(CGImageDestinationCreateWithURL(url as CFURL, "public.jpeg" as CFString, 1, nil))
        CGImageDestinationAddImage(target, try CameraRawCompareTests.pattern(300, 200), photo("EF24-105mm f/4L IS USM").properties(location: false) as CFDictionary)
        try #require(CGImageDestinationFinalize(target))
        let session = EditorSession()
        await session.importImages([url])
        #expect(session.document?.photo?.frame == CGSize(width: 300, height: 200) && session.document?.photo?.rawLensCorrected == nil)
        #expect(session.lensPhoto?.lens == "EF24-105mm f/4L IS USM" && session.lensPhoto?.focal == 24)
    }

    @Test func thePhotoIsBentOnceForAllTheOtherSliders() async throws {
        let cache = CameraRawLensCache(), photo = try CameraRawCompareTests.pattern(120, 80), lens = try await wide(aperture: 4)
        let whole = CameraRawLensProfile.Correction(lens: lens, distorts: 1, lightens: 1), first = try cache.corrected(photo, by: whole, sixteenBit: false)
        #expect(try cache.corrected(photo, by: whole, sixteenBit: false) === first)
        #expect(try cache.corrected(photo, by: .init(lens: lens, distorts: 0.5, lightens: 1), sixteenBit: false) !== first)
        #expect(try cache.corrected(try CameraRawCompareTests.pattern(120, 80), by: whole, sixteenBit: false) !== first)
    }

    @Test func aCropOrACorrectedRawIsToldApart() throws {
        let frame = CGSize(width: 6000, height: 4000)
        #expect(LensPhoto.isWhole(frame, frame: frame, crop: 1) && LensPhoto.isWhole(CGSize(width: 1000, height: 1500), frame: frame, crop: 1.5))
        #expect(!LensPhoto.isWhole(CGSize(width: 4000, height: 4000), frame: frame, crop: 1))
        #expect(!LensPhoto.isWhole(CGSize(width: 6000, height: 3375), frame: CGSize(width: 6000, height: 3375), crop: 1), "cropped before it was imported")
        #expect(LensPhoto.isWhole(CGSize(width: 4000, height: 3000), frame: nil, crop: 2) && !LensPhoto.isWhole(frame, frame: nil, crop: 2))
        #expect(LensPhoto.isWhole(CGSize(width: 4000, height: 3000), frame: nil, crop: 4.7) && LensPhoto.isWhole(frame, frame: nil, crop: 2.7))

        // Kept in the project, not in an export, and older photos don't say.
        var photo = photo("EF24-105mm f/4L IS USM")
        photo.rawLensCorrected = true
        let read = try JSONDecoder().decode(PhotoMetadata.self, from: JSONEncoder().encode(photo))
        #expect(read == photo && read.frame == CGSize(width: 480, height: 360) && read.rawLensCorrected == true)
        #expect(photo.properties(location: true).count == 2)
        let older = try JSONDecoder().decode(PhotoMetadata.self, from: Data(#"{"tiff": {"Make": "Leica"}, "frame": [0, 3], "rawLensCorrected": "x"}"#.utf8))
        #expect(older.frame == nil && older.rawLensCorrected == nil && !older.isEmpty)
    }
}
