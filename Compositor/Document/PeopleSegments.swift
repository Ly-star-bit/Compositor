import CoreGraphics
import CoreVideo
import Vision

/// What in a picture is skin, hair, a beard, teeth or glasses, told by how it looks and not by its color, which a brown
/// jacket or a dark coat can share: soft masks that follow single strands, of everyone in it, with a face or without.
///
/// macOS has had these in Vision since 14.5, and its Camera and Photos use them, but Vision's headers don't name them, so
/// they are asked for by name and every step may come back empty. For a system without them, or with others in their place,
/// Google's model stands in for skin and hair if the person has downloaded it (`SelfieModel`); otherwise there is nil, and
/// whoever asked goes by its own rules as before.
nonisolated struct PeopleSegments: Sendable {
    enum Part: String, CaseIterable, Sendable {
        case skin = "human_attribute_skin", hair = "human_attribute_hair", beard = "human_attribute_facial_hair", teeth = "human_attribute_teeth"
        /// Frames and lenses, clear or dark.
        case glasses
    }
    /// White over each part, all of one size.
    private(set) var planes: [Part: MaskPlane]

    init(planes: [Part: MaskPlane]) { self.planes = planes }

    /// The longest side they are looked for at: a larger picture's are found on a copy.
    static let longestSide = 6000

    /// What there is in `image`, at its size or smaller; nil where nothing here finds it. `vision` finds it first, and `model`
    /// after it.
    static func find(in image: CGImage, vision: (CGImage) -> PeopleSegments? = { PeopleSegments(vision: $0) }, model: SelfieModel = SelfieModel()) -> PeopleSegments? {
        guard let copy = sized(image) else { return nil }
        return vision(copy) ?? PeopleSegments(model, in: copy)
    }

    /// What Vision finds in `image`, at its size; nil where this system has no such finder.
    init?(vision image: CGImage) {
        guard let found = Self.perform("VNGenerateHumanAttributesSegmentationRequest", on: image) else { return nil }
        var planes: [Part: MaskPlane] = [:]
        for (name, plane) in found { if let part = Part(rawValue: name) { planes[part] = plane } }
        // Without these two it is another finder than the one meant.
        guard planes[.skin] != nil, planes[.hair] != nil else { return nil }
        planes[.glasses] = Self.perform("VNGenerateGlassesSegmentationRequest", on: image)?.first?.plane
        self.init(planes: planes)
    }

    /// `part` as a mask of `width` × `height`; nil when nothing was found that could tell.
    func plane(_ part: Part, width: Int, height: Int) throws -> MaskPlane? {
        guard let plane = planes[part] else { return nil }
        guard plane.width != width || plane.height != height else { return plane }
        return try FaceMasks.plane(of: plane.image(width: plane.width, height: plane.height), width: width, height: height)
    }

    /// `image` as the finders are given it.
    static func sized(_ image: CGImage) -> CGImage? {
        let size = FaceMasks.workingSize(image, side: longestSide)
        guard size.factor < 1 else { return image }
        guard let context = try? BrushRaster.context(width: size.width, height: size.height, mask: false) else { return nil }
        context.interpolationQuality = .high
        BrushRaster.draw(image, in: CGRect(x: 0, y: 0, width: size.width, height: size.height), mask: false, context: context)
        return context.makeImage()
    }

    /// The masks a request Vision doesn't name gives for `image`, each under its own name; nil where there is no such request
    /// or it fails.
    private static func perform(_ name: String, on image: CGImage) -> [(name: String, plane: MaskPlane)]? {
        guard let request = (NSClassFromString(name) as? NSObject.Type)?.init() as? VNImageBasedRequest,
              (try? VNImageRequestHandler(cgImage: image, orientation: .up).perform([request])) != nil,
              let found = request.results as? [VNPixelBufferObservation], !found.isEmpty else { return nil }
        let planes = found.compactMap { mask in levels(mask.pixelBuffer).map { (name: mask.featureName ?? "", plane: $0) } }
        return planes.count == found.count ? planes : nil
    }

    /// A one-component buffer's shares, 0…255; nil for one that holds anything else.
    private static func levels(_ buffer: CVPixelBuffer) -> MaskPlane? {
        guard CVPixelBufferGetPixelFormatType(buffer) != kCVPixelFormatType_OneComponent8 else { return BodySkin.plane(buffer) }
        guard CVPixelBufferGetPixelFormatType(buffer) == kCVPixelFormatType_OneComponent32Float else { return nil }
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(buffer) else { return nil }
        var plane = MaskPlane(width: CVPixelBufferGetWidth(buffer), height: CVPixelBufferGetHeight(buffer))
        let stride = CVPixelBufferGetBytesPerRow(buffer)
        for y in 0..<plane.height {
            let row = (base + y * stride).assumingMemoryBound(to: Float.self)
            for x in 0..<plane.width { plane.data[y * plane.width + x] = UInt8(max(0, min(1, row[x])) * 255) }
        }
        return plane
    }
}

/// One face parted into its features, a label for each place of a square laid over it; from Vision as `PeopleSegments` is,
/// and as likely to be missing. Eyes behind dark glasses it can't see it guesses at, wildly at times.
nonisolated struct FaceSegments: Sendable {
    enum Label: UInt8, CaseIterable, Sendable {
        case background, face, neck
        /// By the side of the picture they are on, not the person's own.
        case rightBrow, leftBrow, rightEyeWhite, leftEyeWhite, rightIris, leftIris
        case nose
        /// With the teeth between them.
        case lips
        case beard, leftEar, rightEar, hair
    }
    /// The square, in the picture's pixels, rows top-down, and how many places it has across and down.
    let box: CGRect
    let width: Int, height: Int
    let labels: [UInt8]

    /// The features of the faces in `boxes` (the picture's pixels), one for each in their order, nil for a face it has none of.
    /// `ask` finds them. Those of a face under some 240 pixels come out a pixel or two too high, an eye's white on its lid:
    /// such faces are asked about enlarged, all at once on a sheet of their own.
    static func find(in image: CGImage, faces boxes: [CGRect], ask: (CGImage, [CGRect]) -> [FaceSegments?] = { asked(of: $0, faces: $1) }) -> [FaceSegments?] {
        let small = boxes.indices.filter { boxes[$0].width >= 1 && boxes[$0].width < 240 }
        guard let sheet = enlarged(small.map { boxes[$0] }, in: image) else { return ask(image, boxes) }
        var found = [FaceSegments?](repeating: nil, count: boxes.count)
        let large = boxes.indices.filter { !small.contains($0) }
        for (i, parts) in zip(large, large.isEmpty ? [] : ask(image, large.map { boxes[$0] })) { found[i] = parts }
        for (i, (place, parts)) in zip(small, zip(sheet.places, ask(sheet.image, sheet.places))) {
            guard let parts else { continue }
            let box = boxes[i], scale = box.width / place.width
            found[i] = FaceSegments(box: CGRect(x: box.minX + (parts.box.minX - place.minX) * scale, y: box.minY + (parts.box.minY - place.minY) * scale,
                                                width: parts.box.width * scale, height: parts.box.height * scale), width: parts.width, height: parts.height, labels: parts.labels)
        }
        return found
    }

    /// The faces in `boxes` side by side, each 320 pixels wide or, of very many, less, with half as much of the picture round
    /// it, and where on the sheet they are; nil for none.
    private static func enlarged(_ boxes: [CGRect], in image: CGImage) -> (image: CGImage, places: [CGRect])? {
        guard !boxes.isEmpty else { return nil }
        let across = Int(Double(boxes.count).squareRoot().rounded(.up)), cell = min(640, 4096 / across), face = CGFloat(cell) / 2
        guard let context = try? BrushRaster.context(width: cell * across, height: cell * ((boxes.count + across - 1) / across), mask: false) else { return nil }
        context.interpolationQuality = .high
        let places = boxes.enumerated().map { i, box -> CGRect in
            let middle = CGPoint(x: (CGFloat(i % across) + 0.5) * CGFloat(cell), y: (CGFloat(i / across) + 0.5) * CGFloat(cell)), scale = face / box.width
            let area = CGRect(x: box.midX - box.width, y: box.midY - box.width, width: box.width * 2, height: box.width * 2)
                .integral.intersection(CGRect(x: 0, y: 0, width: image.width, height: image.height))
            if !area.isEmpty, let part = image.cropping(to: area) {
                context.saveGState()
                context.clip(to: CGRect(x: middle.x - face, y: middle.y - face, width: face * 2, height: face * 2))
                BrushRaster.draw(part, in: CGRect(x: middle.x + (area.minX - box.midX) * scale, y: middle.y + (area.minY - box.midY) * scale,
                                                  width: area.width * scale, height: area.height * scale), mask: false, context: context)
                context.restoreGState()
            }
            return CGRect(x: middle.x - face / 2, y: middle.y - box.height * scale / 2, width: face, height: box.height * scale)
        }
        return context.makeImage().map { ($0, places) }
    }

    /// What Vision says of the faces in `boxes`, asked about `image` as it is.
    static func asked(of image: CGImage, faces boxes: [CGRect]) -> [FaceSegments?] {
        let none = [FaceSegments?](repeating: nil, count: boxes.count), size = CGSize(width: image.width, height: image.height)
        guard !boxes.isEmpty, let request = (NSClassFromString("VNGenerateFaceSegmentsRequest") as? NSObject.Type)?.init() as? VNImageBasedRequest,
              let asked = request as? any VNFaceObservationAccepting else { return none }
        asked.inputFaceObservations = boxes.map { box in
            VNFaceObservation(boundingBox: CGRect(x: box.minX / size.width, y: 1 - box.maxY / size.height,
                                                  width: box.width / size.width, height: box.height / size.height))
        }
        guard (try? VNImageRequestHandler(cgImage: image, orientation: .up).perform([request])) != nil,
              let found = request.results as? [VNFaceObservation] else { return none }
        return matched(found.compactMap { FaceSegments($0, size: size) }, to: boxes)
    }

    /// `found` in the order of the faces in `boxes`, each the one that lies on it most: of several faces they come in any order.
    static func matched(_ found: [FaceSegments], to boxes: [CGRect]) -> [FaceSegments?] {
        boxes.map { box in
            func share(_ parts: FaceSegments) -> CGFloat {
                let both = parts.box.intersection(box), area = both.isNull ? 0 : both.width * both.height
                return area / max(1, parts.box.width * parts.box.height + box.width * box.height - area)
            }
            return found.max { share($0) < share($1) }.flatMap { share($0) > 0.3 ? $0 : nil }
        }
    }

    private init?(_ face: VNFaceObservation, size: CGSize) {
        /// Asked for only where it answers: what isn't there would end the app.
        func value(_ object: NSObject, _ key: String) -> Any? { object.responds(to: NSSelectorFromString(key)) ? object.value(forKey: key) : nil }
        guard let parts = value(face, "faceSegments") as? NSObject, let data = value(parts, "outputBufferData") as? Data,
              let width = value(parts, "outputBufferWidth") as? Int, let height = value(parts, "outputBufferHeight") as? Int,
              let count = value(parts, "numberOfFaceSegments") as? Int, count == Label.allCases.count,
              let place = (value(parts, "boundingBox") as? NSValue)?.rectValue, place.width > 0, place.height > 0,
              width > 0, height > 0, data.count == width * height, data.allSatisfy({ $0 < count }) else { return nil }
        self.init(box: CGRect(x: place.minX * size.width, y: (1 - place.maxY) * size.height, width: place.width * size.width, height: place.height * size.height),
                  width: width, height: height, labels: [UInt8](data))
    }

    init(box: CGRect, width: Int, height: Int, labels: [UInt8]) {
        self.box = box
        self.width = width
        self.height = height
        self.labels = labels
    }

    func label(_ x: Int, _ y: Int) -> Label? { Label(rawValue: labels[y * width + x]) }
}
