import Foundation
import Testing
@testable import Compositor

/// A mask's sums, worked through pointers, give what the plain sums give.
struct MaskPlaneTests {
    private let width = 37, height = 29

    /// Levels all over the scale, the same every time.
    private func plane(_ seed: Int) -> MaskPlane {
        var plane = MaskPlane(width: width, height: height)
        for i in plane.data.indices { plane.data[i] = UInt8(truncatingIfNeeded: (i * 7919 + seed * 104_729) >> 3) }
        return plane
    }

    @Test func twoMasksTogetherAreWhatTheirLevelsMake() {
        let a = plane(1), b = plane(2)
        let pairs = zip(a.data, b.data).map { (Int($0), Int($1)) }
        #expect(a.multiplied(by: b).data == pairs.map { UInt8(($0 * $1 + 127) / 255) })
        #expect(a.subtracting(b).data == pairs.map { UInt8(($0 * (255 - $1) + 127) / 255) })
        #expect(a.union(b).data == pairs.map { UInt8(max($0, $1)) })
        #expect(a.adding(b).data == pairs.map { UInt8(min(255, $0 + $1)) })
        #expect(a.inverted().data == a.data.map { 255 - $0 })
        for factor in [0, 0.37, 1, 1.8] { #expect(a.scaled(by: factor).data == a.data.map { UInt8(min(255, (Double($0) * factor).rounded())) }) }
    }

    @Test func aPartIsTakenOutAndLaidBackInItsPlace() {
        let whole = plane(3), part = whole.cropped(x0: 5, y0: 4, x1: 22, y1: 19)
        #expect(part.width == 17 && part.height == 15)
        #expect((0..<15).allSatisfy { y in (0..<17).allSatisfy { part.data[y * 17 + $0] == whole.data[(y + 4) * width + $0 + 5] } })
        var laid = plane(4)
        let under = laid
        laid.lay(part, x0: 5, y0: 4)
        for y in 0..<height { for x in 0..<width {
            let i = y * width + x, isIn = (5..<22).contains(x) && (4..<19).contains(y)
            #expect(laid.data[i] == (isIn ? max(under.data[i], whole.data[i]) : under.data[i]))
        } }
    }

    /// Only what a mask covers is blurred: wherever that is, a dot spreads the same.
    @Test func aDotSpreadsTheSameWhereverItIs() {
        var middle = MaskPlane(width: 64, height: 64)
        middle.data[32 * 64 + 32] = 255
        let spread = middle.blurred(sigma: 1.5)
        for (x, y) in [(17, 23), (24, 40), (41, 18), (39, 39)] {
            var other = MaskPlane(width: 64, height: 64)
            other.data[y * 64 + x] = 255
            let moved = other.blurred(sigma: 1.5)
            for down in -8...8 { for across in -8...8 {
                #expect(moved.data[(y + down) * 64 + x + across] == spread.data[(32 + down) * 64 + 32 + across])
            } }
        }
        #expect(spread.data[32 * 64 + 32] > 0 && MaskPlane(width: 64, height: 64).blurred(sigma: 1.5).isEmpty)
    }

    /// Each pixel's average is summed in the order it always was, to the last bit.
    @Test func numbersBlurAsColumnByColumn() {
        let values = plane(5).data.map { Float($0) * 0.731 }
        func plain(sigma: Double) -> [Float] {
            let radius = max(1, Int((((4 * sigma * sigma + 1).squareRoot() - 1) / 2).rounded())), size = Float(radius * 2 + 1)
            var current = values
            for _ in 0..<3 {
                for (lines, length, step, stride) in [(height, width, 1, width), (width, height, width, 1)] {
                    let source = current
                    for line in 0..<lines {
                        func at(_ k: Int) -> Float { source[line * stride + min(length - 1, max(0, k)) * step] }
                        var sum: Float = 0
                        for k in -radius...radius { sum += at(k) }
                        for i in 0..<length { current[line * stride + i * step] = sum / size; sum += at(i + radius + 1) - at(i - radius) }
                    }
                }
            }
            return current
        }
        for sigma in [0.8, 2.4, 30] { #expect(FaceMasks.blurredFloat(values, width: width, height: height, sigma: sigma) == plain(sigma: sigma)) }
    }
}
