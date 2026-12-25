import AppKit

/// A part of the people in a picture that can be masked or selected by itself, whoever's it is.
nonisolated enum PeoplePart: String, CaseIterable, Sendable {
    case skin = "Skin", hair = "Hair", lips = "Lips", eyes = "Eyes"
}

/// The skin, hair, lips and eyes of everyone in a picture, found by their faces on this Mac: what the Camera Raw panel's masks
/// of those names and the Select menu's Skin, Hair and Lips are made from. Held at the size they were worked out at.
nonisolated struct PeopleParts: Sendable {
    enum Failure: LocalizedError {
        case noFace
        /// There are faces, and no such part of them shows: a bald head has no hair, eyes behind dark glasses can't be seen.
        case none(PeoplePart)
        var errorDescription: String? {
            switch self {
            case .noFace: return String(localized: "No face was found in the picture. Skin, hair, lips and eyes are found by the face.")
            case .none(.skin): return String(localized: "No skin was found in the picture.")
            case .none(.hair): return String(localized: "No hair was found in the picture.")
            case .none(.lips): return String(localized: "No lips were found in the picture.")
            case .none(.eyes): return String(localized: "No open eyes were found in the picture.")
            }
        }
    }

    /// The face's skin and the body's together, without eyes, brows, lips, hair, beard and glasses; in a black-and-white picture
    /// the head's and the neck's alone.
    var skin: MaskPlane
    var hair: MaskPlane
    /// Without the teeth between them.
    var lips: MaskPlane
    /// The whites and the irises.
    var eyes: MaskPlane

    /// The longest side they are worked out at: a larger photo's are found on a copy.
    static let workSide = 2560

    /// The parts of the people in `image`; nil when there's no face in it.
    static func find(in image: CGImage) throws -> PeopleParts? {
        // The people are found beside their faces, as neither waits for the other.
        let people = Later { BodySkin.people(in: image) }, outlined = Later { try PortraitLookMasks.person(in: image) }
        let (first, more) = try FaceDetection.everyone(in: image)
        guard !first.isEmpty else { return nil }
        let size = FaceMasks.workingSize(image, side: workSide)
        let pixels = try FaceMasks.workingPixels(image, width: size.width, height: size.height)
        let person = try outlined.value().map { try FaceMasks.plane(of: $0, width: size.width, height: size.height) }
        func masks(_ faces: [FaceLandmarks], others: FaceMaskSet? = nil) throws -> FaceMaskSet? {
            try FaceMasks.masks(for: faces.map { $0.scaled(by: size.factor) }, over: pixels, width: size.width, height: size.height,
                                includeHair: true, person: person, others: others)
        }
        let found = try masks(first), small = try more.value()
        guard let masks = small.isEmpty ? found : try masks(small, others: found) else { return nil }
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

    /// `part` as a mask of `width` × `height`, white over it; throws where none shows.
    func mask(_ part: PeoplePart, width: Int, height: Int) throws -> CGImage {
        let plane = plane(part)
        guard !plane.isEmpty else { throw Failure.none(part) }
        return try plane.image(width: width, height: height)
    }

    private func plane(_ part: PeoplePart) -> MaskPlane {
        switch part {
        case .skin: return skin
        case .hair: return hair
        case .lips: return lips
        case .eyes: return eyes
        }
    }
}

extension EditorSession {
    /// Select → Skin, Hair and Lips: that part of everyone in the canvas as it is shown, outlined as a selection.
    /// `findParts` finds the parts, nil where there's no face.
    func selectPeople(_ part: PeoplePart, mode: SelectionMode = .replace,
                      findParts: @escaping @Sendable (CGImage) throws -> PeopleParts? = { try PeopleParts.find(in: $0) }) async {
        guard canSelectSubject, let document, let shown = selectionSample(document, sampleAllLayers: true) else { return }
        isProjectBusy = true
        let found = await Task.detached(priority: .userInitiated) {
            Result { () -> CGImage in
                let image = try shown.image()
                guard let parts = try findParts(image) else { throw PeopleParts.Failure.noFace }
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
