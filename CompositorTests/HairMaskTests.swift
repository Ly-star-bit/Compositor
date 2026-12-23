import CoreGraphics
import Foundation
import Testing
@testable import Compositor

/// The hair mask on a head drawn by hand: a high bare forehead, brown strands round it that fall over the shoulders, a neck
/// and what is worn under it.
@MainActor struct HairMaskTests {

    nonisolated enum Clothes { case white, coat, dress }
    /// The drawing is laid out on 1000 × 1700, at half that size: places in these tests are the layout's.
    nonisolated static let width = 500, height = 850

    /// The eyes lie at (400, 500) and (600, 500). `coat` is of the hair's color and as finely patterned, `dress` as dark and smooth.
    nonisolated static func head(_ clothes: Clothes = .white, light: Double = 1) -> (pixels: [UInt8], person: MaskPlane) {
        var pixels = [UInt8](repeating: 255, count: width * height * 4), person = MaskPlane(width: width, height: height)
        func inside(_ x: Int, _ y: Int, _ cx: Double, _ cy: Double, _ rx: Double, _ ry: Double) -> Bool {
            let dx = (Double(x) - cx) / rx, dy = (Double(y) - cy) / ry
            return dx * dx + dy * dy < 1
        }
        for row in 0..<height {
            for column in 0..<width {
                let x = column * 2, y = row * 2, strand = 45 * sin(Double(column) * 1.3 + 3 * sin(Double(y) * 0.011)), i = row * width + column
                var color = (110.0, 140.0, 90.0), isPerson = true
                if inside(x, y, 500, 510, 190, 330) || abs(x - 500) < 80 && y > 700 && y < 1010 {
                    color = (224, 172, 150)
                } else if inside(x, y, 500, 480, 300, 400) || y > 480 && y < 1400 && abs(abs(x - 500) - 245) < 55 {
                    color = (92 + strand, 62 + strand * 0.8, 46 + strand * 0.7)
                } else if y > 1000 {
                    switch clothes {
                    case .white: color = (236, 236, 238)
                    case .coat: color = (92 + strand, 62 + strand * 0.8, 46 + strand * 0.7)
                    case .dress: color = (92, 62, 46)
                    }
                } else { isPerson = false }
                pixels[i * 4] = UInt8(color.0 * light); pixels[i * 4 + 1] = UInt8(color.1 * light); pixels[i * 4 + 2] = UInt8(color.2 * light)
                person.data[i] = isPerson ? 255 : 0
            }
        }
        return (pixels, person)
    }

    private func hair(_ head: (pixels: [UInt8], person: MaskPlane), withPerson: Bool = true) throws -> (Int, Int) -> Int {
        let set = try #require(try FaceMasks.masks(for: [AutoPortraitTests.face(center: CGPoint(x: 500, y: 500)).scaled(by: 0.5)], over: head.pixels, width: Self.width,
                                                   height: Self.height, includeHair: true, person: withPerson ? head.person : nil))
        return { Int(set.hair.data[$1 / 2 * Self.width + $0 / 2]) }
    }

    @Test(arguments: [1, 0.55]) func aBareForeheadIsNotHair(light: Double) throws {
        let hair = try hair(Self.head(light: light))
        for (x, y) in [(500, 230), (500, 330), (420, 380), (580, 380)] { #expect(hair(x, y) < 15, "forehead at \(x), \(y)") }
        for (x, y) in [(500, 130), (250, 420), (750, 420), (240, 700), (760, 700)] { #expect(hair(x, y) > 220, "hair at \(x), \(y)") }
        #expect(hair(500, 650) < 5 && hair(500, 920) < 15 && hair(60, 500) < 5)
    }

    @Test func hairIsFoundWithoutAPersonsMask() throws {
        let hair = try hair(Self.head(), withPerson: false)
        #expect(hair(500, 330) < 15 && hair(500, 130) > 220 && hair(250, 420) > 220 && hair(60, 500) < 5)
    }

    @Test func longHairIsHairAllTheWayDown() throws {
        let hair = try hair(Self.head())
        for y in stride(from: 900, through: 1360, by: 20) { #expect(hair(255, y) > 200 && hair(745, y) > 200, "at \(y)") }
        #expect(hair(255, 1450) < 15 && hair(500, 1200) < 5)
    }

    @Test(arguments: [Clothes.coat, .dress]) func clothesOfTheHairsColorAreNotHair(_ clothes: Clothes) throws {
        let hair = try hair(Self.head(clothes))
        for (x, y) in [(500, 1100), (500, 1400), (60, 1300), (940, 1300)] { #expect(hair(x, y) < 15, "clothes at \(x), \(y)") }
        #expect(hair(250, 420) > 220 && hair(750, 700) > 220)
    }

    /// A head with no hair has none to color: its forehead isn't taken for it.
    @Test func aBaldHeadHasNoHair() throws {
        var head = Self.head()
        for y in 0..<500 {
            for x in 0..<Self.width where head.person.data[y * Self.width + x] > 0 && !(abs(x - 250) < 95 && y > 90) {
                head.person.data[y * Self.width + x] = 0
                for (k, v) in [110, 140, 90].enumerated() { head.pixels[(y * Self.width + x) * 4 + k] = UInt8(v) }
            }
            for x in 156..<345 where head.pixels[(y * Self.width + x) * 4] < 200 && head.person.data[y * Self.width + x] > 0 {
                for (k, v) in [224, 172, 150].enumerated() { head.pixels[(y * Self.width + x) * 4 + k] = UInt8(v) }
            }
        }
        let hair = try hair(head)
        for (x, y) in [(500, 230), (500, 330), (330, 420), (500, 920)] { #expect(hair(x, y) < 15, "head at \(x), \(y)") }
    }
}
