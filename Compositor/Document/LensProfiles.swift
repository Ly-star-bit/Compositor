import Foundation
import ImageIO

/// Lensfun's measurements of lenses, for Camera Raw's lens profiles: converted from its database by
/// scripts/make-lens-profiles.py, which describes the file, and read when something first asks for a lens.
nonisolated final class LensProfiles: Sendable {
    struct Camera: Equatable, Sendable {
        let maker, model, name, mount: String
        /// How much smaller than a full frame its sensor is, by their diagonals.
        let crop: Double
    }

    /// One set of measurements of a lens, on a camera of one sensor size.
    struct Calibration: Sendable {
        let crop, aspect: Double
        let focals: ClosedRange<Double>?
        fileprivate let distortions, fringings, vignettings: Range<Int>
    }

    struct Lens: Identifiable, Sendable {
        let maker, model, name: String
        let isFisheye: Bool
        let mounts: [String]
        fileprivate(set) var calibrations: [Calibration]
        var id: String { maker + "\n" + model }
        var focals: ClosedRange<Double>? {
            let all = calibrations.compactMap(\.focals)
            return all.isEmpty ? nil : all.map(\.lowerBound).min()!...all.map(\.upperBound).max()!
        }
        /// With its maker, unless the name says it: "Sigma 35mm F1.4 DG HSM | A".
        var title: String { name.range(of: maker, options: [.caseInsensitive, .diacriticInsensitive]) == nil ? maker + " " + name : name }
    }

    let cameras: [Camera]
    let lenses: [Lens]
    private let mounts: [String: [String]]
    private let models: [UInt8]
    private let distortions, fringings, vignettings: [[Float]]
    private let index: [String: Int]
    /// What each lens's names say, for `match`.
    private let namings: [[LensNaming]]

    /// The database, read and kept from the first time it's asked for; nil when the app has none.
    static let shared: LensProfiles? = Bundle.main.url(forResource: "LensProfiles", withExtension: "bin")
        .flatMap { try? Data(contentsOf: $0) }.flatMap { LensProfiles($0) }

    /// The same, read off the main thread.
    @concurrent static func load() async -> LensProfiles? { shared }

    init?(_ file: Data) {
        guard file.prefix(4) == Data("LNP1".utf8), let data = try? (file.dropFirst(4) as NSData).decompressed(using: .lzma) as Data else { return nil }
        var reader = Reader(bytes: [UInt8](data))
        let counts = (0..<8).map { _ in Int(reader.uint32()) }
        guard counts.allSatisfy({ $0 <= 1 << 24 }), let names = reader.text(counts[7])?.split(separator: "\n", omittingEmptySubsequences: false).map(String.init),
              names.count == counts[0] + 1 else { return nil }
        func name() -> String {
            let at = Int(reader.uint16())
            if at >= counts[0] { reader.failed = true; return "" }
            return names[at]
        }
        var mounts: [String: [String]] = [:]
        for _ in 0..<counts[1] {
            let mount = name()
            mounts[mount] = (0..<Int(reader.uint16())).map { _ in name() }
            if reader.failed { return nil }
        }
        var cameras: [Camera] = []
        for _ in 0..<counts[2] where !reader.failed {
            cameras.append(Camera(maker: name(), model: name(), name: name(), mount: name(), crop: Double(reader.float())))
        }
        var lenses: [Lens] = [], index: [String: Int] = [:], next = [0, 0, 0]
        for _ in 0..<counts[3] where !reader.failed {
            let maker = name(), model = name(), shown = name(), kind = reader.uint8()
            let fits = (0..<Int(reader.uint8())).map { _ in name() }
            let crop = Double(reader.float()), aspect = Double(reader.float()), low = Double(reader.float()), high = Double(reader.float())
            _ = reader.float()
            let own = (0..<3).map { list in
                let start = next[list]
                next[list] += Int(reader.uint16())
                return start..<next[list]
            }
            guard crop > 0, aspect > 0 else { return nil }
            let calibration = Calibration(crop: crop, aspect: aspect, focals: low > 0 && high >= low ? low...high : nil,
                                          distortions: own[0], fringings: own[1], vignettings: own[2])
            // The same lens measured on several sensors is one lens, with its measurements on each.
            var lens = Lens(maker: maker, model: model, name: shown, isFisheye: kind == 1, mounts: fits, calibrations: [calibration])
            if let known = index[lens.id] {
                lens = Lens(maker: maker, model: model, name: lenses[known].name, isFisheye: lenses[known].isFisheye,
                            mounts: lenses[known].mounts + fits.filter { !lenses[known].mounts.contains($0) },
                            calibrations: lenses[known].calibrations + [calibration])
                lenses[known] = lens
            } else {
                index[lens.id] = lenses.count
                lenses.append(lens)
            }
        }
        guard next == Array(counts[4...6]) else { return nil }
        models = reader.take(counts[4])
        distortions = (0..<4).map { _ in reader.column(counts[4]) }
        fringings = (0..<7).map { _ in reader.column(counts[5]) }
        vignettings = (0..<6).map { _ in reader.column(counts[6]) }
        guard !reader.failed, reader.isAtEnd else { return nil }
        self.mounts = mounts; self.cameras = cameras; self.lenses = lenses; self.index = index
        namings = lenses.map { lens in ([lens.model] + (lens.name == lens.model ? [] : [lens.name])).map { LensNaming($0) } }
    }

    /// The file's bytes in order; past its end, or on a name it hasn't, it has `failed` and gives nothing more.
    private struct Reader {
        let bytes: [UInt8]
        var at = 0, failed = false
        var isAtEnd: Bool { at == bytes.count }
        mutating func take(_ count: Int) -> [UInt8] {
            guard !failed, count >= 0, bytes.count - at >= count else { failed = true; return [] }
            defer { at += count }
            return Array(bytes[at..<at + count])
        }
        mutating func integer(_ size: Int) -> UInt32 {
            guard !failed, bytes.count - at >= size else { failed = true; return 0 }
            var value: UInt32 = 0
            for i in 0..<size { value |= UInt32(bytes[at + i]) << (8 * i) }
            at += size
            return value
        }
        mutating func uint8() -> UInt8 { UInt8(integer(1)) }
        mutating func uint16() -> UInt16 { UInt16(integer(2)) }
        mutating func uint32() -> UInt32 { integer(4) }
        mutating func float() -> Float { Float(bitPattern: integer(4)) }
        mutating func text(_ count: Int) -> String? { String(bytes: take(count), encoding: .utf8) }
        mutating func column(_ count: Int) -> [Float] {
            let planes = take(count * 4)
            guard planes.count == count * 4 else { return [] }
            return (0..<count).map { i in
                Float(bitPattern: UInt32(planes[i]) | UInt32(planes[count + i]) << 8 | UInt32(planes[count * 2 + i]) << 16 | UInt32(planes[count * 3 + i]) << 24)
            }
        }
    }

    func lens(maker: String, model: String) -> Lens? { index[maker + "\n" + model].map { lenses[$0] } }

    // MARK: What a lens does at one setting

    /// What `lens` does to a photo of a sensor `crop` times smaller than a full frame, at a focal length, aperture (0: not
    /// known, so its falloff isn't either) and distance in meters (0: far). Each fault is from the measurements on the
    /// sensor closest in size that isn't smaller: past the corners of what was measured, the formulas go anywhere.
    /// The interpolation is Lensfun's, so that a setting between two measurements comes out as it does everywhere else.
    func resolve(_ lens: Lens, crop: Double, focal: Double, aperture: Double, distance: Double) -> CameraRawLensProfile {
        var result = CameraRawLensProfile(maker: lens.maker, model: lens.model, name: lens.title, focal: focal, aperture: aperture, distance: distance, crop: crop)
        func closest(_ has: (Calibration) -> Bool) -> Calibration? {
            lens.calibrations.filter { has($0) && crop / $0.crop >= Self.smallestRatio }.max { $0.crop < $1.crop }
        }
        if let set = closest({ !$0.distortions.isEmpty }) {
            let terms = Self.spline(distortions, set.distortions, at: focal) { _ in true }
            // Lensfun's formulas measure from the center in halves of the measured sensor's shorter side; the profile's in
            // halves of the photo's diagonal.
            let unit = set.crop / crop * hypot(set.aspect, 1)
            switch models[set.distortions.lowerBound] {
            case 0:
                let d = 1 - terms[0] - terms[1] - terms[2]
                result.distortion = [terms[2] / pow(d, 2) * unit, terms[1] / pow(d, 3) * pow(unit, 2), terms[0] / pow(d, 4) * pow(unit, 3), 0]
            case 1: result.distortion = [0, terms[0] / pow(1 - terms[0], 3) * pow(unit, 2), 0, 0]
            default: result.distortion = [0, terms[0] * pow(unit, 2), 0, terms[1] * pow(unit, 4)]
            }
        }
        if let set = closest({ !$0.fringings.isEmpty }) {
            // Its first two terms, a magnification, don't change with the focal length the way the others do.
            let terms = Self.spline(fringings, set.fringings, at: focal) { $0 > 1 }
            let unit = set.crop / crop * hypot(set.aspect, 1)
            result.red = [terms[0], terms[2] * unit, terms[4] * unit * unit]
            result.blue = [terms[1], terms[3] * unit, terms[5] * unit * unit]
        }
        if aperture > 0, let set = closest({ !$0.vignettings.isEmpty }), let terms = falloff(set, focal: focal, aperture: aperture, distance: distance > 0 ? distance : 1000) {
            let unit = set.crop / crop
            result.vignetting = [terms[0] * pow(unit, 2), terms[1] * pow(unit, 4), terms[2] * pow(unit, 6)]
        }
        return result
    }

    /// A photo's sensor may be a little bigger than the measured one, their sizes being rounded.
    static let smallestRatio = 0.96

    /// The terms at a focal length between measurements: a Hermite spline through the two around it, leaning on the next
    /// ones out, over the terms times their focal length where `scales`; past the last measurement, that one's.
    private static func spline(_ columns: [[Float]], _ range: Range<Int>, at focal: Double, scales: (Int) -> Bool) -> [Double] {
        func terms(_ i: Int) -> [Double] { columns.dropFirst().map { Double($0[i]) } }
        // Measured twice at one focal length, the first counts.
        var points: [(focal: Double, at: Int)] = []
        for i in range where !points.contains(where: { $0.focal == Double(columns[0][i]) }) { points.append((Double(columns[0][i]), i)) }
        points.sort { $0.focal < $1.focal }
        if let exact = points.first(where: { abs($0.focal - focal) < 1e-4 }) { return terms(exact.at) }
        guard let after = points.firstIndex(where: { $0.focal > focal }) else { return terms(points[points.count - 1].at) }
        guard after > 0 else { return terms(points[0].at) }
        let near = (after - 2...after + 1).map { points.indices.contains($0) ? points[$0] : nil }
        let start = near[1]!, end = near[2]!, t = (focal - start.focal) / (end.focal - start.focal)
        return (0..<columns.count - 1).map { term in
            let y = near.map { point in point.map { Double(columns[term + 1][$0.at]) * (scales(term) ? $0.focal : 1) } }
            let from = y[1]!, to = y[2]!
            let leaving = y[0].map { (to - $0) / 2 } ?? to - from, arriving = y[3].map { ($0 - from) / 2 } ?? to - from
            let t2 = t * t, t3 = t2 * t
            let value = (2 * t3 - 3 * t2 + 1) * from + (t3 - 2 * t2 + t) * leaving + (3 * t2 - 2 * t3) * to + (t3 - t2) * arriving
            return value / (scales(term) ? focal : 1)
        }
    }

    /// The falloff at a focal length, aperture and distance: the measurements weighted by how near they are, on axes where
    /// it changes evenly (one over the aperture and the distance). Nil when none is near enough to tell.
    private func falloff(_ set: Calibration, focal: Double, aperture: Double, distance: Double) -> [Double]? {
        let low = set.focals?.lowerBound ?? 0, span = (set.focals?.upperBound ?? 0) - low
        var sum = [0.0, 0.0, 0.0], total = 0.0, nearest = Double.infinity
        for i in set.vignettings {
            let across = (Double(vignettings[0][i]) - focal) / (span > 0 ? span : 1)
            let open = 4 / Double(vignettings[1][i]) - 4 / aperture, far = 0.1 / Double(vignettings[2][i]) - 0.1 / distance
            let away = (across * across + open * open + far * far).squareRoot()
            let terms = (3...5).map { Double(vignettings[$0][i]) }
            if away < 1e-4 { return terms }
            nearest = min(nearest, away)
            let weight = pow(away, -3.5)
            for term in 0..<3 { sum[term] += weight * terms[term] }
            total += weight
        }
        return nearest > 1 || total == 0 ? nil : sum.map { $0 / total }
    }

    // MARK: Which lens took a photo

    struct Match: Sendable {
        var camera: Camera?
        /// How much smaller than a full frame the photo's sensor is; nil when neither the camera nor its metadata says.
        var crop: Double?
        /// The lens, when the photo names one and only one here is it.
        var lens: Lens?
        /// Otherwise those it may be, likeliest first.
        var suggestions: [Lens] = []
        /// The photo names its lens, and none of the suggestions is it, only like it.
        var isUnmeasured = false
    }

    /// The camera and lens a photo's metadata names, allowing for the ways brands and models are spelled.
    func match(_ photo: LensPhoto) -> Match {
        let camera = camera(photo)
        var result = Match(camera: camera, crop: photo.crop(of: camera))
        let naming = LensNaming(photo.lens)
        // The mounts its lens can have: the camera's own and those it takes; for a camera not known here, its maker's.
        let maker = Set(LensNaming.words(photo.maker))
        var fits: (Lens) -> Bool = { [mounts] lens in lens.mounts.contains { mounts[$0] != nil } }
        if let camera {
            let takes = Set([camera.mount] + (mounts[camera.mount] ?? []))
            fits = { !takes.isDisjoint(with: $0.mounts) }
        } else if let own = Self.makersMounts.first(where: { maker.contains($0.key) })?.value {
            fits = { lens in lens.mounts.contains { mount in own.contains { mount.hasPrefix($0) } } }
        }
        func measured(_ lens: Lens) -> Bool { lens.calibrations.contains { (result.crop ?? 100) / $0.crop >= Self.smallestRatio } }
        if let camera, mounts[camera.mount] == nil {
            // A camera with its lens built in, named after the camera: several are of its aspect ratios.
            let own = lenses.filter { $0.mounts.contains(camera.mount) && measured($0) }
            result.lens = own.count == 1 ? own[0] : nil
            result.suggestions = own.count == 1 ? [] : own
            return result
        }
        // With a converter, or by another lens than it says, a photo is outside what was measured.
        func reaches(_ lens: Lens) -> Bool {
            guard let focal = photo.focal, let focals = lens.focals else { return true }
            return focal > focals.lowerBound * 0.9 && focal < focals.upperBound * 1.1
        }
        let focals = naming.focals ?? photo.specification?.focals, aperture = naming.aperture ?? photo.specification?.aperture
        guard focals != nil || !naming.words.isEmpty else { return result }
        func isCoded(_ names: [LensNaming]) -> Bool {
            let codes = names.compactMap(\.code)
            return codes.isEmpty || naming.code.map { codes.contains($0) } ?? true
        }
        // By its numbers alone, a lens is taken for the photo's only when it needs no adapter there.
        let isNumbers = Set(naming.words).isSubset(of: maker)
        func isOwn(_ lens: Lens) -> Bool { !maker.isDisjoint(with: LensNaming.words(lens.maker)) }
        func isNative(_ lens: Lens) -> Bool { isOwn(lens) || camera.map { lens.mounts.contains($0.mount) } ?? false }
        var found: [(lens: Lens, score: Double, isSure: Bool, own: Bool)] = []
        for (lens, names) in zip(lenses, namings) where fits(lens) && measured(lens) && reaches(lens) {
            var best = 0.0, isSure = false
            for name in names {
                guard let score = name.score(naming, focals: focals, aperture: aperture, measured: lens.focals, maker: lens.maker) else { continue }
                best = max(best, score)
                isSure = isSure || name.isNamed(by: naming, measured: lens.focals, maker: lens.maker, camera: maker)
            }
            if best > 0 { found.append((lens, best, isSure && isCoded(names) && (!isNumbers || isNative(lens)), isOwn(lens))) }
        }
        // Among equals, the camera's own maker's first.
        found.sort { $0.score != $1.score ? $0.score > $1.score : $0.own && !$1.own }
        guard let first = found.first else { return result }
        // Clearly ahead of the rest but itself under another spelling, or the only one it can be on a camera whose lenses are known.
        let others = found.dropFirst().filter { $0.lens.title != first.lens.title }
        if first.isSure, others.isEmpty ? first.score >= 0.4 || camera != nil && focals != nil : first.score >= 0.4 && first.score - others[0].score > 0.01 {
            result.lens = first.lens
        } else {
            result.suggestions = found.prefix(8).map(\.lens)
            result.isUnmeasured = !isNumbers && !found.contains(where: \.isSure)
        }
        return result
    }

    /// The measurements of `lens` for a photo, at what its metadata says and otherwise at `set`, as they were last chosen.
    func profile(_ lens: Lens, for photo: LensPhoto?, crop: Double?, set: CameraRawLensProfile? = nil) -> CameraRawLensProfile {
        func reaches(_ focal: Double?) -> Double? { focal.flatMap { focal in lens.focals.map { focal > $0.lowerBound * 0.9 && focal < $0.upperBound * 1.1 } ?? true ? focal : nil } }
        return resolve(lens, crop: set?.crop ?? crop ?? lens.calibrations.map(\.crop).min() ?? 1, focal: reaches(photo?.focal) ?? reaches(set?.focal) ?? lens.focals?.lowerBound ?? 50,
                       aperture: photo?.aperture ?? set?.aperture ?? 0, distance: photo?.distance ?? set?.distance ?? 0)
    }

    /// The lens the photo names, measured at what it says; nil when that isn't certain.
    func profile(of photo: LensPhoto, _ match: Match) -> CameraRawLensProfile? {
        guard let lens = match.lens, let crop = match.crop, photo.focal != nil || lens.focals.map({ $0.lowerBound == $0.upperBound }) == true else { return nil }
        return profile(lens, for: photo, crop: crop)
    }

    var makers: [String] { Set(lenses.map(\.maker)).sorted { $0.localizedStandardCompare($1) == .orderedAscending } }

    /// Every lens with each word of `text` in its name, "24-70 2.8", in the order of their makers and names.
    func search(_ text: String, maker: String? = nil) -> [Lens] {
        func folded(_ text: String) -> String { text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil).replacingOccurrences(of: "/", with: "") }
        let words = folded(text).split(separator: " ")
        return lenses.filter { lens in
            guard maker == nil || lens.maker == maker else { return false }
            guard !words.isEmpty else { return true }
            let name = folded(lens.title)
            return words.allSatisfy { name.contains($0) }
        }.sorted { $0.maker != $1.maker ? $0.maker.localizedStandardCompare($1.maker) == .orderedAscending : $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    private func camera(_ photo: LensPhoto) -> Camera? {
        let maker = Set(LensNaming.words(photo.maker)), key = LensNaming.key(photo.model, without: maker)
        guard !key.isEmpty else { return nil }
        let found = cameras.filter { camera in
            let own = Set(LensNaming.words(camera.maker))
            guard maker.isEmpty || !own.isDisjoint(with: maker) || Self.sameHouse(own, maker) else { return false }
            return [camera.model, camera.name].contains { LensNaming.key($0, without: own.union(maker)) == key }
        }
        // Listed once for each of its aspect ratios: the one whose sensor the focal length in 35 mm terms is of.
        guard let ratio = photo.ratio else { return found.first }
        return found.min { abs($0.crop - ratio) < abs($1.crop - ratio) }
    }

    /// Makers whose cameras carry another's name.
    private static func sameHouse(_ one: Set<String>, _ other: Set<String>) -> Bool {
        [["ricoh", "pentax", "asahi"], ["olympus", "om"], ["konica", "minolta"], ["panasonic", "leica"], ["honor", "huawei"]].contains { house in
            !one.isDisjoint(with: house) && !other.isDisjoint(with: house)
        }
    }
    private static let makersMounts: [String: [String]] = [
        "canon": ["Canon"], "nikon": ["Nikon"], "sony": ["Sony", "Minolta AF"], "fujifilm": ["Fujifilm"], "olympus": ["Micro 4/3", "4/3", "Olympus"],
        "om": ["Micro 4/3"], "panasonic": ["Micro 4/3", "Leica L"], "leica": ["Leica"], "sigma": ["Sigma", "Leica L"], "pentax": ["Pentax"], "ricoh": ["Pentax"],
        "hasselblad": ["Hasselblad"], "samsung": ["Samsung"],
    ]
}

/// What a photo's metadata says of how it was taken, as far as a lens profile needs it.
nonisolated struct LensPhoto: Equatable, Sendable {
    var maker = "", model = "", lens = ""
    var focal, focal35, aperture, distance: Double?
    /// The lens's focal lengths and widest aperture, from its own numbers rather than its name.
    var specification: Specification?
    struct Specification: Equatable, Sendable { var focals: ClosedRange<Double>?, aperture: Double? }

    init(maker: String = "", model: String = "", lens: String = "", focal: Double? = nil, focal35: Double? = nil, aperture: Double? = nil, distance: Double? = nil) {
        self.maker = maker; self.model = model; self.lens = lens; self.focal = focal; self.focal35 = focal35; self.aperture = aperture; self.distance = distance
    }

    /// Nil when it names neither a camera nor a lens.
    init?(_ photo: PhotoMetadata?) {
        guard let photo else { return nil }
        func text(_ group: PhotoMetadata.Group, _ key: CFString) -> String { if case .text(let text) = photo[group, key] { text } else { "" } }
        func number(_ key: CFString, _ range: ClosedRange<Double>) -> Double? {
            guard case .number(let number) = photo[.exif, key], range.contains(number) else { return nil }
            return number
        }
        maker = text(.tiff, kCGImagePropertyTIFFMake); model = text(.tiff, kCGImagePropertyTIFFModel)
        lens = text(.exif, kCGImagePropertyExifLensModel)
        guard !model.isEmpty || !lens.isEmpty else { return nil }
        let lensMaker = text(.exif, kCGImagePropertyExifLensMake)
        if !lens.isEmpty, !lensMaker.isEmpty, lens.range(of: lensMaker, options: .caseInsensitive) == nil { lens = lensMaker + " " + lens }
        focal = number(kCGImagePropertyExifFocalLength, 0.5...5000)
        focal35 = number(kCGImagePropertyExifFocalLenIn35mmFilm, 1...10000)
        aperture = number(kCGImagePropertyExifFNumber, 0.5...200) ?? number(kCGImagePropertyExifApertureValue, 0.1...16).map { pow(2, $0 / 2) }
        // Far, or a camera's way of saying it can't tell.
        distance = number(kCGImagePropertyExifSubjectDistance, 0.001...1000)
        if case .numbers(let numbers) = photo[.exif, kCGImagePropertyExifLensSpecification], numbers.count >= 2, numbers[0] > 0, numbers[1] >= numbers[0] {
            specification = Specification(focals: numbers[0]...numbers[1], aperture: numbers.count > 2 && numbers[2] > 0 ? numbers[2] : nil)
        }
    }

    /// The crop factor its focal length in 35 mm terms comes to: rounded, so not to be read finely.
    var ratio: Double? {
        guard let focal, let focal35 else { return nil }
        let ratio = focal35 / focal
        return (0.3...12).contains(ratio) ? ratio : nil
    }

    /// The part of the full frame the photo was taken on: the camera's, or less when it was set to use the middle of its
    /// sensor, which the focal length in 35 mm terms gives away. Without either, unknown.
    func crop(of camera: LensProfiles.Camera?) -> Double? {
        guard let camera else {
            // Within a rounding of a full frame.
            return ratio.map { abs($0 - 1) < 0.08 ? 1 : $0 }
        }
        if let ratio, ratio / camera.crop > 1.2 { return ratio }
        return camera.crop
    }
}

/// A lens's name taken apart: "EF24-105mm f/4L IS USM", "Canon EF 24-105mm f/4L IS USM" and "24.0-105.0 mm f/4.0" are the
/// same numbers and, as far as they go, the same words.
nonisolated struct LensNaming: Equatable, Sendable {
    var focals: ClosedRange<Double>?
    var aperture: Double?
    /// The rest of its words, sorted.
    var words: [String] = []

    init(_ name: String) {
        let folded = name.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
            .replacingOccurrences(of: "[–—]", with: "-", options: .regularExpression).replacingOccurrences(of: "×", with: "x")
        var rest = folded
        func take(_ expression: NSRegularExpression) -> [Double]? {
            guard let found = expression.firstMatch(in: rest, range: NSRange(rest.startIndex..., in: rest)), let whole = Range(found.range, in: rest) else { return nil }
            let numbers = (1..<found.numberOfRanges).compactMap { Range(found.range(at: $0), in: rest).flatMap { Double(rest[$0]) } }
            rest.replaceSubrange(whole, with: " ")
            return numbers
        }
        // The aperture first: "1:4-5.6" would pass for focal lengths. Zeiss puts it before the focal length: "2/25".
        if let zeiss = take(Self.zeiss), zeiss.count == 2 {
            aperture = zeiss[0]; focals = zeiss[1]...zeiss[1]
        } else {
            aperture = take(Self.aperture)?.first
            if let zoom = take(Self.zoom), zoom.count == 2, zoom[0] <= zoom[1] {
                focals = zoom[0]...zoom[1]
            } else if let prime = take(Self.prime)?.first {
                focals = prime...prime
            }
        }
        words = Self.words(rest).sorted()
    }
    private static let number = #"(\d+(?:\.\d+)?)"#
    private static let zeiss = try! NSRegularExpression(pattern: #"(?<![\d.])(\d(?:\.\d+)?)/(\d{2,3})(?![\d.-]*(?:mm|/))"#)
    private static let aperture = try! NSRegularExpression(pattern: #"(?:\bf\s*/?\s*|/f\s*|(?<=mm)\s*f\s*/?\s*|1:)"# + number + "(?:-" + number + ")?")
    private static let zoom = try! NSRegularExpression(pattern: number + #"(?:\s*mm)?\s*-\s*"# + number + #"\s*(?:mm|(?=\s|$))"#)
    private static let prime = try! NSRegularExpression(pattern: number + #"\s*mm"#)

    /// Letters and numbers apart, small and without accents. A plus is a word: it tells some models apart.
    static func words(_ text: String) -> [String] {
        var words: [String] = [], word = "", isNumber = false
        func end() {
            if word.hasSuffix(".0") { word.removeLast(2) }
            word = word.trimmingCharacters(in: CharacterSet(charactersIn: "."))
            if !word.isEmpty, !["mm", "f"].contains(word) { words.append(word) }
            word = ""
        }
        for character in text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil) {
            let digit = character.isNumber || (character == "." && isNumber)
            if character == "+" { end(); words.append("+"); isNumber = false; continue }
            guard digit || character.isLetter else { end(); isNumber = false; continue }
            if digit != isNumber { end() }
            isNumber = digit
            word.append(character)
        }
        end()
        return words
    }

    /// A model's letters and numbers run together, without its maker's name: "E-M5 Mark III" is "em5markiii".
    static func key(_ model: String, without maker: Set<String>) -> String { words(model).filter { !maker.contains($0) }.joined() }

    private static let converters: Set<String> = ["extender", "converter", "teleconverter", "tc", "ext", "1.4", "2x", "1.7"]

    /// How well a photo's naming fits this one, 0–1; nil when it can't be the same lens: other focal lengths, another
    /// widest aperture, or a converter only one of them has.
    func score(_ photo: LensNaming, focals theirs: ClosedRange<Double>?, aperture theirAperture: Double?, measured: ClosedRange<Double>?, maker: String) -> Double? {
        func same(_ one: Double, _ other: Double) -> Bool { abs(one - other) <= max(0.35, other * 0.015) }
        if let theirs {
            guard let own = focals ?? measured, same(own.lowerBound, theirs.lowerBound), same(own.upperBound, theirs.upperBound) else { return nil }
        }
        if let theirAperture, let aperture, abs(theirAperture / aperture - 1) > 0.035 { return nil }
        let brand = Set(Self.words(maker)), own = Set(words).union(brand), given = Set(photo.words)
        guard own.isDisjoint(with: Self.converters) == given.isDisjoint(with: Self.converters) else { return nil }
        // Its maker counts only when the photo names one.
        let ours = given.isDisjoint(with: brand) ? own.subtracting(brand) : own
        guard !ours.isEmpty || !given.isEmpty else { return 0.5 }
        // A camera that gives only the numbers leaves nothing to tell its lenses apart by.
        if given.isEmpty { return 0.5 }
        let score = 2 * Double(ours.intersection(given).count) / Double(ours.count + given.count)
        // The numbers alone already say a good deal.
        return theirs == nil ? score : 0.3 + 0.7 * score
    }

    /// Words that tell a lens from another of its numbers that has the rest of its words: a later version, or one with
    /// something in it for softer edges.
    private static let versions: Set<String> = ["ii", "iii", "iv", "vi", "mk", "mark", "ds", "apd", "stf"]
    /// The same in Canon's names, which its cameras write in full: "EF24mm f/2.8" is not the "EF24mm f/2.8 IS USM".
    private static let canons: Set<String> = ["is", "usm", "stm", "vcm"]
    /// Sigma's lines, by the letter on the lens.
    private static let lines = ["a": "art", "c": "contemporary", "s": "sports"]

    /// Sigma's or Tamron's own number for a lens: "012", or the one of "A036".
    var code: String? { words.first { $0.count == 3 && Int($0) != nil } }

    /// Whether every word of a photo's naming is this lens's too, and no version of it goes unsaid. "FE 85mm F1.4 GM II"
    /// is not the first GM, however alike the two are: that one bends lines another way. The names of the lens's maker
    /// and the camera's, its numbers again and a maker's code ("A036", "012") say nothing against it.
    func isNamed(by photo: LensNaming, measured: ClosedRange<Double>?, maker: String, camera: Set<String>) -> Bool {
        let brand = Set(Self.words(maker)), isSigma = brand.contains("sigma")
        func lined(_ words: [String]) -> Set<String> { Set(isSigma ? words.map { Self.lines[$0] ?? $0 } : words) }
        let own = lined(words).union(brand), given = lined(photo.words)
        let code = photo.code
        let others = given.subtracting(own).subtracting(camera).filter { word in
            guard let number = Double(word) else { return code == nil || !["a", "b"].contains(word) }
            let known = [1, aperture, (focals ?? measured)?.lowerBound, (focals ?? measured)?.upperBound].compactMap { $0 }
            return word != code && !known.contains { abs(number - $0) < 0.05 }
        }
        guard others.isEmpty else { return false }
        // Tamron's "Di III" is a kind of lens, and one measured for two versions names both.
        if own.contains("di") || own.contains("vers") || given.isSubset(of: camera) { return true }
        return own.subtracting(given).isDisjoint(with: brand.contains("canon") ? Self.versions.union(Self.canons) : Self.versions)
    }
}
