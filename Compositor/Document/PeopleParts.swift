import AppKit

/// A part of the people in a picture that can be masked or selected by itself, whoever's it is.
nonisolated enum PeoplePart: String, CaseIterable, Sendable {
    case skin = "Skin", hair = "Hair", lips = "Lips", eyes = "Eyes", beard = "Beard", glasses = "Glasses", clothes = "Clothes"
}

/// The skin, hair, beards, glasses, lips and eyes of everyone in a picture, found on this Mac: what the Camera Raw panel's masks
/// of those names and the Select menu's Skin, Hair and Lips are made from. Skin, hair, beards and glasses are told by how they
/// look (`PeopleSegments`), with a face or without one; lips and eyes by the faces.
nonisolated struct PeopleParts: Sendable {
    enum Failure: LocalizedError, Equatable {
        case nobody
        /// There are people, and no face, which only lips and eyes need.
        case noFace
        /// Nor is there one where this system can't tell skin and hair by themselves, and all is found by the face.
        case noFaceToGoBy
        /// There are people, and no such part of them shows: a bald head has no hair, eyes behind dark glasses can't be seen.
        case none(PeoplePart)
        /// Nothing here can tell such a part: this macOS has no finder for it, or, for clothes, the model isn't downloaded.
        case noFinder(PeoplePart)
        var errorDescription: String? {
            switch self {
            case .nobody: return String(localized: "No one was found in the picture.")
            case .noFace: return String(localized: "No face was found in the picture. Lips and eyes are found by the face.")
            case .noFaceToGoBy: return String(localized: "No face was found in the picture. Skin, hair, lips and eyes are found by the face.")
            case .none(.skin): return String(localized: "No skin was found in the picture.")
            case .none(.hair): return String(localized: "No hair was found in the picture.")
            case .none(.lips): return String(localized: "No lips were found in the picture.")
            case .none(.eyes): return String(localized: "No open eyes were found in the picture.")
            case .none(.beard): return String(localized: "No beard was found in the picture.")
            case .none(.glasses): return String(localized: "No glasses were found in the picture.")
            case .none(.clothes): return String(localized: "No clothes were found in the picture.")
            case .noFinder(.beard): return String(localized: "This version of macOS can’t find beards.")
            case .noFinder(.glasses): return String(localized: "This version of macOS can’t find glasses.")
            case .noFinder(.clothes): return String(localized: "Clothes are found with a model that isn’t on this Mac yet. Download it once in Settings › AI.")
            case .noFinder(let part): return Failure.none(part).errorDescription
            }
        }
    }

    /// The face's skin and the body's together, without eyes, brows, lips, hair, beard and glasses, but with what shows through
    /// clear lenses. Told by the face, it is the head's and the neck's alone in a black-and-white picture.
    var skin: MaskPlane
    var hair: MaskPlane
    /// Without the teeth between them.
    var lips: MaskPlane
    /// The whites and the irises.
    var eyes: MaskPlane
    /// Beards and moustaches, without brows; nil where nothing could tell, and empty where there are none.
    var beard: MaskPlane? = nil
    /// Frames and lenses, or nil and empty as beards are.
    var glasses: MaskPlane? = nil
    /// False where none of the people shows a face to find lips and eyes by.
    var hasFace = true

    /// The longest side that what goes by the face is worked out at: a larger photo's is found on a copy. The rest is found at
    /// the photo's own size, for its finest strands (`PeopleSegments.longestSide`), so not all planes are of one size.
    static let workSide = 2560

    /// What finds the people the parts are put together from: Vision, or in a test what is drawn by hand.
    struct Finders: Sendable {
        var segments: PeopleEvidence.Finder = { PeopleSegments.find(in: $0) }
        var faces: @Sendable (CGImage) throws -> (first: [FaceLandmarks], more: Later<[FaceLandmarks]>) = { try FaceDetection.everyone(in: $0) }
        var features: @Sendable (CGImage, [CGRect]) -> [FaceSegments?] = { FaceSegments.find(in: $0, faces: $1) }
        var showsPeople: @Sendable (CGImage) -> Bool = { PeopleEvidence.showsPeople($0) }
    }

    /// The parts of the people in `image`; nil when there's no one in it.
    static func find(in image: CGImage, finders: Finders = Finders()) throws -> PeopleParts? {
        // The faces are looked for beside the rest, as neither waits for the other.
        let faces = Later { try finders.faces(image) }
        guard let seen = finders.segments(image) else { return try byTheFace(in: image, faces: faces) }
        let stray = Later { try PeopleEvidence.strayPieces(of: seen, in: image, find: finders.segments) }
        let (first, more) = try faces.value(), all = first + (try more.value())
        // Before anything is said of who is there: whoever is small in the picture is seen only close up.
        let found = try seen.nearer(to: all.map(\.bounds), in: image, find: finders.segments)
        let size = FaceMasks.workingSize(image, side: workSide)
        let known = zip(all, finders.features(image, all.map(\.bounds))).compactMap { face, parts -> KnownFace? in
            let near = face.scaled(by: size.factor), features = parts.flatMap { FaceFeatures($0, factor: size.factor) }
            // What passes for a face in leaves or on a bookshelf has neither skin nor a mouth; a statue's has a mouth.
            let hasSkin = found.share(of: .skin, in: near.bounds, over: size) > 0.15
            guard hasSkin || features?.agrees(with: near) == true, let frame = FaceFrame(near) else { return nil }
            return KnownFace(face: near, frame: frame, features: features, hasSkin: hasSkin)
        }
        let isAnyones = try known.contains(where: \.hasSkin) || PeopleEvidence.isSomeones(found, in: image, showsPeople: finders.showsPeople, find: finders.segments)
        guard isAnyones || !known.isEmpty else { return nil }
        let closer = try found.closer(on: known.filter(\.hasSkin).map { $0.face.scaled(by: 1 / size.factor).bounds }, in: image, find: finders.segments)
        let (lips, eyes) = try lipsAndEyes(of: known, in: image, closer)
        // A statue's face has lips and eyes, and nothing that is anyone's skin or hair.
        let theirs = isAnyones ? closer : PeopleSegments(planes: closer.planes.mapValues { _ in MaskPlane(width: 1, height: 1) })
        var parts = try PeopleParts(theirs, stray: found.confirmed(stray.value(), since: seen), faces: known, lips: lips, eyes: eyes)
        try parts.addUnseen(of: known, in: image, finders: finders)
        return parts
    }

    /// Adds the skin and hair of those of `faces` that the finder misses close up too, as they are found where there is no finder:
    /// by the face. Not of a statue: nobody else is there, or the face has no color in a picture that has.
    private mutating func addUnseen(of faces: [KnownFace], in image: CGImage, finders: Finders) throws {
        guard faces.contains(where: { !$0.hasSkin }), finders.showsPeople(image) else { return }
        let size = FaceMasks.workingSize(image, side: Self.workSide), pixels = try FaceMasks.workingPixels(image, width: size.width, height: size.height)
        /// How strong the color in `box` is, for its lightness.
        func color(_ box: CGRect) -> Float {
            var sum = SIMD3<Float>.zero
            pixels.withUnsafeBufferPointer { pixels in
                for y in FaceMasks.span(box.minY, box.maxY, limit: size.height) { for x in FaceMasks.span(box.minX, box.maxX, limit: size.width) {
                    let c = FaceMasks.ycc(pixels.baseAddress! + (y * size.width + x) * 4)
                    sum += SIMD3(c.y, abs(c.cb - 128), abs(c.cr - 128))
                } }
            }
            return (sum.y + sum.z) / max(1, sum.x)
        }
        let isGray = color(CGRect(x: 0, y: 0, width: size.width, height: size.height)) < 0.03
        let missed = faces.indices.filter { index in
            let box = faces[index].face.bounds
            return !faces[index].hasSkin && (isGray || color(box.insetBy(dx: box.width / 4, dy: box.height / 4)) > 0.05)
        }
        let marks = missed.map { faces[$0].face.scaled(by: 1 / size.factor) }
        guard !missed.isEmpty, let others = try? Self.byTheFace(in: image, faces: Later { (marks, Later { [] }) }) else { return }
        let places = faces.map(\.place)
        for part in [\PeopleParts.skin, \.hair] {
            var plane = others[keyPath: part]
            for y in 0..<plane.height { for x in 0..<plane.width where plane.data[y * plane.width + x] > 0 {
                if !missed.contains(FacePlace.owner(Float(x), Float(y), of: places)) { plane.data[y * plane.width + x] = 0 }
            } }
            let there = self[keyPath: part]
            // Nothing at all is one place.
            self[keyPath: part] = there.width <= 1 ? plane
                : there.union(try FaceMasks.plane(of: plane.image(width: plane.width, height: plane.height), width: there.width, height: there.height))
        }
    }

    /// The same without `PeopleSegments`: found by the faces, and told by their colors and how fine their detail is.
    private static func byTheFace(in image: CGImage, faces: Later<(first: [FaceLandmarks], more: Later<[FaceLandmarks]>)>) throws -> PeopleParts {
        let people = Later { BodySkin.people(in: image) }, outlined = Later { try PortraitLookMasks.person(in: image) }
        let (first, more) = try faces.value()
        guard !first.isEmpty else { throw Failure.noFaceToGoBy }
        let size = FaceMasks.workingSize(image, side: workSide)
        let pixels = try FaceMasks.workingPixels(image, width: size.width, height: size.height)
        let person = try outlined.value().map { try FaceMasks.plane(of: $0, width: size.width, height: size.height) }
        func masks(_ faces: [FaceLandmarks], others: FaceMaskSet? = nil) throws -> FaceMaskSet? {
            try FaceMasks.masks(for: faces.map { $0.scaled(by: size.factor) }, over: pixels, width: size.width, height: size.height,
                                includeHair: true, person: person, others: others)
        }
        let found = try masks(first), small = try more.value()
        guard let masks = small.isEmpty ? found : try masks(small, others: found) else { throw Failure.noFaceToGoBy }
        // The body's skin takes up where the faces' leaves off, by each face's own color.
        let framed = (first + small).sorted { $0.bounds.midX < $1.bounds.midX }.compactMap { face -> (face: FaceLandmarks, frame: FaceFrame)? in
            let near = face.scaled(by: size.factor)
            return FaceFrame(near).map { (near, $0) }
        }
        let frames = framed.map(\.frame), places = framed.map { FacePlace(box: $0.face.bounds, frame: $0.frame) }
        let bodies = try BodySkin.completed(people.value(), in: image, faces: places.map { $0.scaled(by: 1 / size.factor) })
        let body = try bodies.flatMap { try BodySkin.find(pixels: pixels, masks: masks, frames: frames, people: $0) }?.skin
        // And the head's round the face, with what of the hair's mask is hair.
        let heads = try FaceMasks.inParallel(framed) { try PeopleHead($0.face, frame: $0.frame, pixels: pixels, masks: masks, body: body, person: person) }
        // In a picture without color a body can't be told from its shirt, and is left out.
        let colored = heads.compactMap { $0?.hasColor }, bare = colored.contains(false) && !colored.contains(true) ? nil : body
        var skin = bare.map(masks.skin.adding) ?? masks.skin, hair = bare.map(masks.hair.subtracting) ?? masks.hair
        var eyes = masks.eyeWhites.union(masks.irises), lips = masks.lips
        for (index, head) in heads.enumerated() {
            guard let head else { continue }
            try head.finish(framed[index].face, eyes: &eyes, lips: &lips, frame: frames[index], pixels: pixels)
            try head.lay(over: &skin, &hair, masks: masks, pixels: pixels, person: person, unit: frames[index].eyeDistance) { x, y in
                FacePlace.owner(x, y, of: places) == index
            }
        }
        return PeopleParts(skin: skin, hair: hair, lips: lips, eyes: eyes)
    }

    /// `part` as a mask of `width` × `height`, white over it; throws where none shows. Clothes aren't among these: they are
    /// found by themselves (`PeopleClothes`).
    func mask(_ part: PeoplePart, width: Int, height: Int) throws -> CGImage {
        guard hasFace || part != .lips && part != .eyes else { throw Failure.noFace }
        guard let plane = plane(part) else { throw Failure.noFinder(part) }
        guard !plane.isEmpty else { throw Failure.none(part) }
        return try plane.image(width: width, height: height)
    }

    private func plane(_ part: PeoplePart) -> MaskPlane? {
        switch part {
        case .skin: return skin
        case .hair: return hair
        case .lips: return lips
        case .eyes: return eyes
        case .beard: return beard
        case .glasses: return glasses
        case .clothes: return nil
        }
    }
}

extension EditorSession {
    /// Select → Skin, Hair and Lips: that part of everyone in the canvas as it is shown, outlined as a selection.
    /// `findParts` finds the parts, nil where there's no one.
    func selectPeople(_ part: PeoplePart, mode: SelectionMode = .replace,
                      findParts: @escaping @Sendable (CGImage) throws -> PeopleParts? = { try PeopleParts.find(in: $0) }) async {
        guard canSelectSubject, let document, let shown = selectionSample(document, sampleAllLayers: true) else { return }
        isProjectBusy = true
        let found = await Task.detached(priority: .userInitiated) {
            Result { () -> CGImage in
                let image = try shown.image()
                guard let parts = try findParts(image) else { throw PeopleParts.Failure.nobody }
                return try parts.mask(part, width: image.width, height: image.height)
            }
        }.value
        isProjectBusy = false
        guard self.document?.id == document.id else { return }
        switch found {
        case .failure(let error):
            brushError = error.localizedDescription
        case .success(let mask):
            guard let traced = MaskTracing.whitePixels(in: mask) else { NSSound.beep(); return }
            var toDocument = BrushRaster.pixelToDocument(LayerTransform(origin: .zero, size: document.size),
                                                         width: mask.width, height: mask.height)
            guard let outline = traced.copy(using: &toDocument) else { return }
            applySelection(outline, mode: mode, name: "Select \(part.rawValue)")
        }
    }
}
