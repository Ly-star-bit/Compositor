import CoreGraphics
import Testing
@testable import Compositor

/// Body Liquify's pushes on a body laid out by hand, as Vision would find it: what each slider moves, and where.
@MainActor struct BodyLiquifyTests {
    static func body() -> BodyPose {
        BodyPose(joints: [
            .nose: CGPoint(x: 300, y: 100), .neck: CGPoint(x: 300, y: 180),
            .leftShoulder: CGPoint(x: 200, y: 200), .rightShoulder: CGPoint(x: 400, y: 200),
            .leftElbow: CGPoint(x: 170, y: 340), .rightElbow: CGPoint(x: 430, y: 340),
            .leftWrist: CGPoint(x: 160, y: 470), .rightWrist: CGPoint(x: 440, y: 470),
            .leftHip: CGPoint(x: 240, y: 500), .rightHip: CGPoint(x: 360, y: 500),
            .leftKnee: CGPoint(x: 235, y: 700), .rightKnee: CGPoint(x: 365, y: 700),
            .leftAnkle: CGPoint(x: 230, y: 900), .rightAnkle: CGPoint(x: 370, y: 900)])
    }

    static func displacement(_ primitives: [warp_primitive], _ x: Double, _ y: Double) -> (dx: Double, dy: Double) {
        var dx: Float = 0, dy: Float = 0
        primitives.withUnsafeBufferPointer { warp_field_displacement($0.baseAddress, Int32($0.count), Float(x), Float(y), &dx, &dy) }
        return (Double(dx), Double(dy))
    }

    @Test func neutralSlidersMoveNothing() {
        #expect(BodyLiquify.primitives(BodyAdjustments(), bodies: [Self.body()]).isEmpty)
    }

    @Test func slidersAreClampedAndNonFiniteIsZero() {
        var settings = BodyAdjustments()
        settings.waist = 400; settings.legs = -900; settings.headSize = .nan
        let normalized = settings.normalized
        #expect(normalized.waist == 100 && normalized.legs == -100 && normalized.headSize == 0)
    }

    @Test func aSlimWaistPullsTheTorsosSidesIn() {
        var settings = BodyAdjustments()
        settings.waist = 100
        let pushes = BodyLiquify.primitives(settings, bodies: [Self.body()])
        // Content at the torso's right and left moves toward its middle; the middle itself stays.
        #expect(Self.displacement(pushes, 400, 400).dx < -3)
        #expect(Self.displacement(pushes, 200, 400).dx > 3)
        #expect(abs(Self.displacement(pushes, 300, 400).dx) < 0.5)
        settings.waist = -100
        #expect(Self.displacement(BodyLiquify.primitives(settings, bodies: [Self.body()]), 400, 400).dx > 3)
    }

    @Test func longerLegsMoveTheFeetDownAndTheHipsNot() {
        var settings = BodyAdjustments()
        settings.legLength = 100
        let pushes = BodyLiquify.primitives(settings, bodies: [Self.body()])
        #expect(Self.displacement(pushes, 300, 850).dy > 3)
        #expect(abs(Self.displacement(pushes, 300, 500).dy) < 1)
    }

    @Test func aSlimLegPullsItsSidesInAcrossItsLength() {
        var settings = BodyAdjustments()
        settings.legs = 100
        let pushes = BodyLiquify.primitives(settings, bodies: [Self.body()])
        // Half way along the left thigh, a little to either side of its line.
        let left = Self.displacement(pushes, 237, 600)
        let off = Self.displacement(pushes, 265, 600)
        #expect(off.dx < left.dx)
    }

    @Test func aSmallerHeadShrinksAboutItsMiddle() {
        var settings = BodyAdjustments()
        settings.headSize = 100
        let pushes = BodyLiquify.primitives(settings, bodies: [Self.body()])
        #expect(Self.displacement(pushes, 250, 60).dx > 1 && Self.displacement(pushes, 350, 60).dx < -1)
    }

    @Test func aBodyWithoutTheJointsAPartNeedsIsLeftAlone() {
        var settings = BodyAdjustments()
        settings.legLength = 100; settings.arms = 100
        let torsoOnly = BodyPose(joints: [.leftShoulder: CGPoint(x: 200, y: 200), .rightShoulder: CGPoint(x: 400, y: 200)])
        #expect(BodyLiquify.primitives(settings, bodies: [torsoOnly]).isEmpty)
    }

    @Test func scaledPoseScalesEveryJoint() {
        let pose = Self.body().scaled(by: 0.5)
        #expect(pose.joints[.nose] == CGPoint(x: 150, y: 50))
    }
}
