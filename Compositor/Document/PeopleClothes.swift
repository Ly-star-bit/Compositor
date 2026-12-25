import CoreGraphics

/// The clothes of everyone in a picture. Google's selfie model tells what is worn from what isn't, coarsely, and only where
/// it has been downloaded (`SelfieModel`); where the clothes end is known better by others: the outline of the people, and what
/// Vision finds of their skin and hair.
nonisolated enum PeopleClothes {
    /// The clothes in `image`, `PeopleParts.workSide` at the longest; throws where there are none, or no `model` to tell.
    /// `finders`: what finds the people who wear them, if not Vision.
    static func find(in image: CGImage, model: SelfieModel = SelfieModel(), finders: PeopleParts.Finders? = nil) throws -> MaskPlane {
        let finders = finders ?? .init(segments: { PeopleSegments.find(in: $0, model: model) })
        let size = FaceMasks.workingSize(image, side: PeopleParts.workSide), copy: CGImage
        if size.factor < 1 {
            let context = try BrushRaster.context(width: size.width, height: size.height, mask: false)
            context.interpolationQuality = .high
            BrushRaster.draw(image, in: CGRect(x: 0, y: 0, width: size.width, height: size.height), mask: false, context: context)
            guard let made = context.makeImage() else { throw ExportError.render }
            copy = made
        } else { copy = image }
        guard model.isReady else { throw PeopleParts.Failure.noFinder(.clothes) }
        let known = Later { () -> (parts: PeopleSegments?, faces: [CGRect]) in
            let faces = Later { let (first, more) = try finders.faces(copy); return (first + (try more.value())).map(\.bounds) }
            let parts = finders.segments(copy), near = try parts?.nearer(to: faces.value(), in: copy, find: finders.segments)
            return (near, try faces.value().filter { near?.isFace($0, in: copy) == true })
        }
        guard var shares = model.shares(in: copy) else {
            if model.isReady { throw ExportError.render }
            throw PeopleParts.Failure.noFinder(.clothes)
        }
        let (parts, faces) = try known.value()
        // The model sees clothes on a chair and a dog too: someone has to be there, a face that is one, or a body or a hand.
        guard try !faces.isEmpty || finders.showsPeople(copy)
                || parts.map({ try PeopleEvidence.isSomeones($0, in: copy, showsPeople: { _ in false }, find: finders.segments) }) == true else { throw PeopleParts.Failure.nobody }
        var person: CGImage?
        do { person = try CameraRawMaskCutout.people(in: copy) } catch CameraRawMaskPicture.Failure.noPerson {}
        // Whoever is small; and of those who are fairly small, whoever has nothing on yet or isn't in the outline.
        let nearby = PeopleNearby(copy), side = min(nearby.whole.width, nearby.whole.height), outlined = try person.map { try FaceMasks.plane(of: $0, width: size.width, height: size.height) }
        let worn = shares.plane(.clothes), small = nearby.parts(round: faces.filter { face in
            guard face.width * 12 < side, let outlined else { return face.width * 12 < side }
            let x = face.midX / nearby.whole.width, y = min(0.999, (face.midY + face.width) / nearby.whole.height)
            return face.width * 20 < side || outlined.data[Int(y * CGFloat(size.height)) * size.width + Int(x * CGFloat(size.width))] < 128
                || worn[Int(y * CGFloat(shares.height)) * shares.width + Int(x * CGFloat(shares.width))] < 0.3
        }, legs: true)
        if !small.isEmpty {
            shares = try closer(shares, on: small, of: nearby, in: copy, model: model)
            person = try closer(person, on: small, of: nearby, in: copy)
        }
        guard let person else { throw PeopleParts.Failure.none(.clothes) }
        let outline = try FaceMasks.plane(of: CameraRawMaskCutout.refined(person, in: copy), width: size.width, height: size.height)
        let clothes = try clothes(shares, person: outline, known: parts, over: copy)
        guard !clothes.isEmpty else { throw PeopleParts.Failure.none(.clothes) }
        return clothes
    }

    /// `shares` with the clothes the model sees besides in `parts` of `image` by themselves, where small people are larger.
    static func closer(_ shares: SelfieModel.Shares, on parts: [PeopleNearby.Part], of nearby: PeopleNearby, in image: CGImage, model: SelfieModel) throws -> SelfieModel.Shares {
        var values = shares.values
        let width = shares.width, count = width * shares.height, looks = try FaceMasks.inParallel(parts) { image.cropping(to: $0.area).flatMap(model.shares) }
        for (part, look) in zip(parts, looks) {
            guard let look else { continue }
            let place = nearby.place(part, width: width, height: shares.height), w = place.across.count, h = place.down.count
            guard w > 0, h > 0 else { continue }
            let own = try SelfieModel.Shares.Thing.allCases.map { try FaceMasks.plane(of: GuidedMatte.image(look.plane($0), width: look.width, height: look.height), width: w, height: h) }
            let clothes = SelfieModel.Shares.Thing.clothes.rawValue
            for y in 0..<h { for x in 0..<w {
                let i = (place.y0 + y) * width + place.x0 + x, new = Float(own[clothes].data[y * w + x]) / 255
                guard new > values[clothes * count + i] else { continue }
                let share = place.across[x] * place.down[y]
                for thing in own.indices { values[thing * count + i] = values[thing * count + i] * (1 - share) + Float(own[thing].data[y * w + x]) / 255 * share }
            } }
        }
        return SelfieModel.Shares(width: width, height: shares.height, values: values)
    }

    /// `person`, the outline of the people in `image`, with whom Vision finds in `parts` of it by themselves; nil if nobody.
    private static func closer(_ person: CGImage?, on parts: [PeopleNearby.Part], of nearby: PeopleNearby, in image: CGImage) throws -> CGImage? {
        var plane = MaskPlane(width: image.width, height: image.height)
        if let person { plane = try FaceMasks.plane(of: person, width: plane.width, height: plane.height) }
        for (part, look) in zip(parts, try FaceMasks.inParallel(parts) { part in image.cropping(to: part.area).flatMap { try? CameraRawMaskCutout.people(in: $0) } }) {
            if let look { try nearby.lay(FaceMasks.plane(of: look, width: look.width, height: look.height), of: part, over: &plane) }
        }
        return plane.isEmpty ? nil : try plane.image(width: plane.width, height: plane.height)
    }

    /// The clothes from `shares`, at the size of `person`, the outline of everyone in `image`. What is `known` of them, their
    /// skin, hair, beards and glasses, is taken off, and what they carry or wear besides clothes isn't theirs to begin with.
    static func clothes(_ shares: SelfieModel.Shares, person: MaskPlane, known: PeopleSegments?, over image: CGImage) throws -> MaskPlane {
        let width = shares.width, height = shares.height
        let worn = shares.plane(.clothes), others = shares.plane(.others), behind = shares.plane(.background), bare = shares.plane(.bodySkin, .faceSkin, .hair)
        // Inside the outline and off the skin and the hair the model has only to tell clothes from what is held or stands
        // before them. So where it is in two minds between clothes and skin or the picture behind, as it is for some way on
        // either side of every edge, that counts for less against the clothes than a bag does, and they reach to the edge.
        // What it is sure is skin or hair is, though Vision missed it.
        var share = worn
        for i in share.indices {
            share[i] = worn[i] / (worn[i] + others[i] + 0.8 * behind[i] + 0.5 * bare[i] + 1e-6) * (1 - FaceMasks.smooth(bare[i], 0.5, 0.75))
        }
        share = try onEdges(share, of: image, width: width, height: height)
        for i in share.indices { share[i] = FaceMasks.smooth(share[i], 0.25, 0.5) }
        var clothes = try FaceMasks.plane(of: GuidedMatte.image(share, width: width, height: height), width: person.width, height: person.height).multiplied(by: person)
        // Skin found on what is surely clothes is a sleeve or a scarf of its color.
        if let skin = try known?.plane(.skin, width: person.width, height: person.height) {
            let sure = worn.map { FaceMasks.smooth($0, 0.55, 0.85) }
            clothes = try clothes.subtracting(skin.subtracting(FaceMasks.plane(of: GuidedMatte.image(sure, width: width, height: height), width: person.width, height: person.height)))
        }
        for part in [PeopleSegments.Part.hair, .beard, .glasses] {
            if let plane = try known?.plane(part, width: person.width, height: person.height) { clothes = clothes.subtracting(plane) }
        }
        return clothes
    }

    /// `shares` of a picture, `width` × `height`, drawn onto the edges of `image`: the model's own are off by several pixels.
    static func onEdges(_ shares: [Float], of image: CGImage, width: Int, height: Int) throws -> [Float] {
        GuidedMatte.filter(mask: shares, guide: try GuidedMatte.levels(of: image, width: width, height: height), width: width, height: height,
                           radius: max(2, max(width, height) / 200), epsilon: 1e-3)
    }
}

nonisolated extension PeopleSegments {
    /// Skin and hair from Google's model, for a system whose Vision has no finder for them: softer at the edges and without
    /// single strands, and nothing of beards, teeth and glasses. Nil where the model hasn't been downloaded.
    init?(_ model: SelfieModel, in image: CGImage) {
        guard let shares = model.shares(in: image) else { return nil }
        // It sees a face in a bare wall now and then: what is far from anyone isn't theirs.
        var near = MaskPlane(width: shares.width, height: shares.height)
        if let people = try? CameraRawMaskCutout.people(in: image), let outline = try? FaceMasks.plane(of: people, width: near.width, height: near.height) {
            near = outline.grown(by: max(near.width, near.height) / 50)
        }
        self.init(shares, near: near, over: image)
    }
    init?(_ shares: SelfieModel.Shares, near people: MaskPlane, over image: CGImage) {
        func plane(_ share: [Float]) -> MaskPlane? {
            guard let drawn = try? PeopleClothes.onEdges(share, of: image, width: shares.width, height: shares.height) else { return nil }
            var plane = MaskPlane(width: shares.width, height: shares.height)
            for i in drawn.indices { plane.data[i] = UInt8(FaceMasks.smooth(drawn[i], 0.3, 0.7) * 255) }
            return plane.multiplied(by: people)
        }
        guard let skin = plane(shares.plane(.bodySkin, .faceSkin)), let hair = plane(shares.plane(.hair)) else { return nil }
        self.init(planes: [.skin: skin, .hair: hair])
    }
}
