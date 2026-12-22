import CoreGraphics
import Vision

nonisolated enum BodyJoint: String, CaseIterable, Sendable, Codable, CodingKeyRepresentable {
    case nose, neck, leftShoulder, rightShoulder, leftElbow, rightElbow, leftWrist, rightWrist
    case leftHip, rightHip, leftKnee, rightKnee, leftAnkle, rightAnkle

    var vision: VNHumanBodyPoseObservation.JointName {
        switch self {
        case .nose: .nose
        case .neck: .neck
        case .leftShoulder: .leftShoulder
        case .rightShoulder: .rightShoulder
        case .leftElbow: .leftElbow
        case .rightElbow: .rightElbow
        case .leftWrist: .leftWrist
        case .rightWrist: .rightWrist
        case .leftHip: .leftHip
        case .rightHip: .rightHip
        case .leftKnee: .leftKnee
        case .rightKnee: .rightKnee
        case .leftAnkle: .leftAnkle
        case .rightAnkle: .rightAnkle
        }
    }

    /// The joint on the other side of the body.
    var mirrored: BodyJoint {
        switch self {
        case .nose, .neck: self
        case .leftShoulder: .rightShoulder
        case .rightShoulder: .leftShoulder
        case .leftElbow: .rightElbow
        case .rightElbow: .leftElbow
        case .leftWrist: .rightWrist
        case .rightWrist: .leftWrist
        case .leftHip: .rightHip
        case .rightHip: .leftHip
        case .leftKnee: .rightKnee
        case .rightKnee: .leftKnee
        case .leftAnkle: .rightAnkle
        case .rightAnkle: .leftAnkle
        }
    }
}

/// A body's joints as Vision finds them, in the layer's pixels (rows top-down). Sides are the picture's: `left…` is the one
/// nearer its left edge, whichever of the person's sides that is.
nonisolated struct BodyPose: Equatable, Sendable, Codable {
    var joints: [BodyJoint: CGPoint]
    /// How much of the sliders this body takes, 0…1: less where a recipe is lighter on some of the people.
    var share = 1.0

    func scaled(by factor: CGFloat) -> BodyPose {
        BodyPose(joints: joints.mapValues { CGPoint(x: $0.x * factor, y: $0.y * factor) }, share: share)
    }
}

/// Body Liquify's sliders, each −100…100: positive makes the waist, shoulders, arms and legs slimmer, the legs longer and
/// the head smaller; negative the other way.
nonisolated struct BodyAdjustments: Equatable, Sendable, Codable {
    var waist = 0.0, shoulders = 0.0, arms = 0.0, legs = 0.0, legLength = 0.0, headSize = 0.0
    static let range = -100.0...100.0

    var normalized: Self {
        func clamp(_ v: Double) -> Double { v.isFinite ? min(Self.range.upperBound, max(Self.range.lowerBound, v)) : 0 }
        return Self(waist: clamp(waist), shoulders: clamp(shoulders), arms: clamp(arms), legs: clamp(legs),
                    legLength: clamp(legLength), headSize: clamp(headSize))
    }
    var isNeutral: Bool { self == Self() }

    func scaled(by share: Double) -> Self {
        Self(waist: waist * share, shoulders: shoulders * share, arms: arms * share, legs: legs * share, legLength: legLength * share, headSize: headSize * share)
    }
}

nonisolated enum BodyLiquify {
    /// The bodies in `image`, left to right, with the joints Vision is sure of. Found on a copy no more than 1536 pixels across.
    static func detect(in image: CGImage) throws -> [BodyPose] {
        let factor = min(1, 1536 / CGFloat(max(image.width, image.height)))
        var source = image
        if factor < 1 {
            let width = max(1, Int((CGFloat(image.width) * factor).rounded())), height = max(1, Int((CGFloat(image.height) * factor).rounded()))
            let context = try BrushRaster.context(width: width, height: height, mask: false)
            context.interpolationQuality = .high
            context.translateBy(x: 0, y: CGFloat(height))
            context.scaleBy(x: 1, y: -1)
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            guard let small = context.makeImage() else { throw ExportError.render }
            source = small
        }
        let request = VNDetectHumanBodyPoseRequest()
        try VNImageRequestHandler(cgImage: source, options: [:]).perform([request])
        let toImage = CGSize(width: CGFloat(image.width), height: CGFloat(image.height))
        var poses: [BodyPose] = []
        for observation in request.results ?? [] {
            guard let points = try? observation.recognizedPoints(.all) else { continue }
            var joints: [BodyJoint: CGPoint] = [:]
            for joint in BodyJoint.allCases {
                guard let point = points[joint.vision], point.confidence >= 0.25 else { continue }
                // Vision's points are in 0…1 with y up from the bottom; the layer's rows run down from the top.
                joints[joint] = CGPoint(x: point.location.x * toImage.width, y: (1 - point.location.y) * toImage.height)
            }
            // Named by the picture's side, whichever way the person faces.
            let swapped: Bool
            if let l = joints[.leftShoulder], let r = joints[.rightShoulder] { swapped = l.x > r.x }
            else if let l = joints[.leftHip], let r = joints[.rightHip] { swapped = l.x > r.x }
            else { swapped = false }
            if swapped {
                var mirrored: [BodyJoint: CGPoint] = [:]
                for (joint, point) in joints { mirrored[joint.mirrored] = point }
                joints = mirrored
            }
            // A body to work on has at least a pair of shoulders or of hips.
            guard (joints[.leftShoulder] != nil && joints[.rightShoulder] != nil) || (joints[.leftHip] != nil && joints[.rightHip] != nil) else { continue }
            poses.append(BodyPose(joints: joints))
        }
        func meanX(_ pose: BodyPose) -> Double {
            let xs = pose.joints.values.map { Double($0.x) }
            return xs.reduce(0, +) / Double(max(1, xs.count))
        }
        return poses.sorted { meanX($0) < meanX($1) }
    }

    /// Every body's pushes for the sliders, in the pixels its joints are in. Each part is squeezed or stretched about its
    /// own middle (a limb across its length, the waist across the torso), so no silhouette has to be found.
    static func primitives(_ settings: BodyAdjustments, bodies: [BodyPose]) -> [warp_primitive] {
        bodies.flatMap { primitives(settings, body: $0) }
    }

    static func primitives(_ settings: BodyAdjustments, body: BodyPose) -> [warp_primitive] {
        let a = settings.normalized.scaled(by: body.share)
        guard !a.isNeutral else { return [] }
        typealias Vector = SIMD2<Double>
        func vec(_ joint: BodyJoint) -> Vector? { body.joints[joint].map { Vector(Double($0.x), Double($0.y)) } }
        func mid(_ p: Vector, _ q: Vector) -> Vector { (p + q) / 2 }
        func length(_ v: Vector) -> Double { (v * v).sum().squareRoot() }
        func amount(_ v: Double) -> Double { v / 100 }
        var result: [warp_primitive] = []
        /// An ellipse about `center`, `along` its reach along the unit `axis` and `across` at right angles to it.
        func push(_ center: Vector, axis: Vector, along: Double, across: Double, m: (Double, Double, Double, Double) = (0, 0, 0, 0),
                  t: Vector = .zero) {
            guard along > 1, across > 1 else { return }
            let b = Vector(-axis.y, axis.x)
            result.append(warp_primitive(cx: Float(center.x), cy: Float(center.y),
                                         s00: Float(axis.x / along), s01: Float(axis.y / along), s10: Float(b.x / across), s11: Float(b.y / across),
                                         m00: Float(m.0), m01: Float(m.1), m10: Float(m.2), m11: Float(m.3), tx: Float(t.x), ty: Float(t.y)))
        }
        /// A squeeze by `amount` along `axis` (positive pulls toward the center, negative pushes away).
        func squeeze(_ axis: Vector, _ amount: Double) -> (Double, Double, Double, Double) {
            (-amount * axis.x * axis.x, -amount * axis.x * axis.y, -amount * axis.y * axis.x, -amount * axis.y * axis.y)
        }
        func stretch(_ axis: Vector, _ amount: Double) -> (Double, Double, Double, Double) {
            (amount * axis.x * axis.x, amount * axis.x * axis.y, amount * axis.y * axis.x, amount * axis.y * axis.y)
        }
        /// A limb from `from` to `to`, squeezed across its length: its ellipse a little past both ends, wide enough for it.
        func limb(_ from: Vector?, _ to: Vector?, _ value: Double) {
            guard value != 0, let from, let to else { return }
            let along = to - from, long = length(along)
            guard long > 4 else { return }
            let axis = along / long, across = Vector(-axis.y, axis.x)
            push(mid(from, to), axis: axis, along: long * 0.62, across: long * 0.42, m: squeeze(across, amount(value) * 0.3))
        }

        let shoulders = [vec(.leftShoulder), vec(.rightShoulder)].compactMap { $0 }
        let hips = [vec(.leftHip), vec(.rightHip)].compactMap { $0 }
        let shoulderMid = shoulders.count == 2 ? mid(shoulders[0], shoulders[1]) : nil
        let hipMid = hips.count == 2 ? mid(hips[0], hips[1]) : nil
        let shoulderSpan = shoulders.count == 2 ? length(shoulders[1] - shoulders[0]) : nil
        let hipSpan = hips.count == 2 ? length(hips[1] - hips[0]) : nil

        // Waist: the torso squeezed across, between the shoulders and the hips.
        if a.waist != 0, let shoulderMid, let hipMid {
            let down = hipMid - shoulderMid, torso = length(down)
            if torso > 8 {
                let axis = Vector(-down.y, down.x) / torso
                let width = max(shoulderSpan ?? 0, (hipSpan ?? 0) * 1.3, torso * 0.4)
                push(shoulderMid + down * 0.62, axis: axis, along: width * 0.85, across: torso * 0.3, m: squeeze(axis, amount(a.waist) * 0.16))
            }
        }
        // Shoulders: narrowed or broadened across.
        if a.shoulders != 0, let shoulderMid, let shoulderSpan, shoulderSpan > 8 {
            let axis = (shoulders[1] - shoulders[0]) / shoulderSpan
            push(shoulderMid, axis: axis, along: shoulderSpan * 0.95, across: shoulderSpan * 0.3, m: squeeze(axis, amount(a.shoulders) * 0.1))
        }
        // Arms and legs: each part of a limb between its joints.
        for (shoulder, elbow, wrist) in [(BodyJoint.leftShoulder, BodyJoint.leftElbow, BodyJoint.leftWrist),
                                         (.rightShoulder, .rightElbow, .rightWrist)] {
            limb(vec(shoulder), vec(elbow), a.arms)
            limb(vec(elbow), vec(wrist), a.arms)
        }
        for (hip, knee, ankle) in [(BodyJoint.leftHip, BodyJoint.leftKnee, BodyJoint.leftAnkle), (.rightHip, .rightKnee, .rightAnkle)] {
            limb(vec(hip), vec(knee), a.legs)
            limb(vec(knee), vec(ankle), a.legs)
        }
        // Longer legs: stretched down from the hips, the hips themselves staying where they are.
        if a.legLength != 0, let hipMid {
            let ankles = [vec(.leftAnkle), vec(.rightAnkle)].compactMap { $0 }
            let feet = ankles.isEmpty ? [vec(.leftKnee), vec(.rightKnee)].compactMap { $0 } : ankles
            if !feet.isEmpty {
                let foot = feet.reduce(Vector.zero, +) / Double(feet.count)
                let down = foot - hipMid, long = length(down)
                if long > 8 {
                    let axis = down / long
                    let center = hipMid + down * 0.5
                    let stretchBy = amount(a.legLength) * 0.1
                    let move = axis * (stretchBy * ((center - hipMid) * axis).sum())
                    let width = max(hipSpan ?? 0, long * 0.3) * 2.2
                    push(center, axis: axis, along: long * 0.62, across: width, m: stretch(axis, stretchBy), t: move)
                }
            }
        }
        // A smaller head: shrunk toward its middle, which is a little above the nose.
        if a.headSize != 0, let nose = vec(.nose) {
            let neck = vec(.neck) ?? shoulderMid
            if let neck {
                let up = nose - neck, long = length(up)
                if long > 6 {
                    let center = nose + up * 0.35
                    push(center, axis: up / long, along: long * 1.15, across: long * 1.15,
                         m: (-amount(a.headSize) * 0.14, 0, 0, -amount(a.headSize) * 0.14))
                }
            }
        }
        return result
    }

    /// `image` with each body reshaped by the sliders; the joints are in its pixels. `freedom` holds back what's outside a
    /// selection (see `FaceLiquify.apply`).
    static func apply(_ settings: BodyAdjustments, bodies: [BodyPose], to image: CGImage, freedom: [UInt8]? = nil) throws -> CGImage {
        try FaceLiquify.warp(primitives(settings, bodies: bodies), image: image, freedom: freedom)
    }
}
