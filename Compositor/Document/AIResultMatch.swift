import CoreGraphics
import Foundation

/// A filled or removed area made to sit in its photo. The service is sent the area's surroundings and should leave them
/// as they were: how its picture differs there is the drift in color and tone it gave the whole, which is taken back
/// out. Where what it made is smoother than the photo's grain, grain is added to it.
nonisolated enum AIResultMatch {
    /// Mask values under this leave the picture as it was; over the other, the result shows whole.
    private static let kept: UInt8 = 8, shown: UInt8 = 248
    /// The fewest pixels a color or a grain is read from.
    private static let enough = 256

    /// `result` matched to `original`, the picture it was made from. `mask` is white where the result shows. All three
    /// are the same size.
    static func matched(_ result: CGImage, to original: CGImage, mask: CGImage) throws -> CGImage {
        let width = result.width, height = result.height
        guard original.width == width, original.height == height, mask.width == width, mask.height == height else { return result }
        let before = try BrushRaster.copy(original), after = try BrushRaster.copy(result)
        let cover = try BrushRaster.context(width: width, height: height, mask: true)
        BrushRaster.draw(mask, in: CGRect(x: 0, y: 0, width: width, height: height), mask: true, context: cover)
        guard let was = before.data?.assumingMemoryBound(to: UInt8.self), let now = after.data?.assumingMemoryBound(to: UInt8.self),
              let weight = cover.data?.assumingMemoryBound(to: UInt8.self) else { throw ExportError.render }
        let count = width * height, row = cover.bytesPerRow
        func covered(_ index: Int) -> UInt8 { weight[index / width * row + index % width] }
        recolor(now, from: was, count: count, covered: covered)
        grain(now, like: was, width: width, height: height, covered: covered)
        guard let matched = after.makeImage() else { throw ExportError.render }
        return matched
    }

    /// Each channel's middle and spread where the picture was kept, brought back to the original's.
    private static func recolor(_ now: UnsafeMutablePointer<UInt8>, from was: UnsafeMutablePointer<UInt8>, count: Int,
                                covered: (Int) -> UInt8) {
        var sums = [Double](repeating: 0, count: 6), squares = [Double](repeating: 0, count: 6), read = 0
        for index in 0..<count where covered(index) < kept && was[index * 4 + 3] == 255 && now[index * 4 + 3] == 255 {
            read += 1
            for channel in 0..<3 {
                let old = Double(was[index * 4 + channel]), new = Double(now[index * 4 + channel])
                sums[channel] += old; squares[channel] += old * old
                sums[channel + 3] += new; squares[channel + 3] += new * new
            }
        }
        guard read >= enough else { return }
        var tables: [[UInt8]] = []
        for channel in 0..<3 {
            let old = sums[channel] / Double(read), new = sums[channel + 3] / Double(read)
            let oldSpread = max(0, squares[channel] / Double(read) - old * old).squareRoot()
            let newSpread = max(0, squares[channel + 3] / Double(read) - new * new).squareRoot()
            // Held near where it was: a service that redrew the surroundings isn't followed all the way.
            let gain = newSpread > 2 ? min(1.25, max(0.8, oldSpread / newSpread)) : 1
            let shift = min(40, max(-40, old - new))
            tables.append((0..<256).map { UInt8(min(255, max(0, ((Double($0) - new) * gain + new + shift).rounded()))) })
        }
        for index in 0..<count where now[index * 4 + 3] == 255 {
            for channel in 0..<3 { now[index * 4 + channel] = tables[channel][Int(now[index * 4 + channel])] }
        }
    }

    /// Adds, where the result shows, as much noise as it lacks of the original's around it.
    private static func grain(_ now: UnsafeMutablePointer<UInt8>, like was: UnsafeMutablePointer<UInt8>, width: Int, height: Int,
                              covered: (Int) -> UInt8) {
        let count = width * height
        guard let wanted = noise(was, width: width, height: height, where: { covered($0) < kept }),
              let there = noise(now, width: width, height: height, where: { covered($0) >= shown }) else { return }
        let missing = wanted * wanted - there * there
        // Under half a level, it wouldn't be seen.
        guard missing > 0.25 else { return }
        let strength = min(12, missing.squareRoot())
        var random = SplitMix(state: 0x436F_6D70), spare: Double?
        // Two at a time from one pair of numbers (Box–Muller), the same every time for the same picture.
        func normal() -> Double {
            if let value = spare { spare = nil; return value }
            let radius = (-2 * log(max(random.unit(), 1e-12))).squareRoot(), angle = 2 * Double.pi * random.unit()
            spare = radius * sin(angle)
            return radius * cos(angle)
        }
        for index in 0..<count {
            let cover = covered(index), alpha = Int(now[index * 4 + 3])
            guard cover > 0, alpha == 255 else { continue }
            let added = Int((normal() * strength * Double(cover) / 255).rounded())
            for channel in 0..<3 { now[index * 4 + channel] = UInt8(min(255, max(0, Int(now[index * 4 + channel]) + added))) }
        }
    }

    /// The standard deviation of the noise in the flatter parts of the pixels `included`, in levels, or nil with too few
    /// to tell. It's read from the response to Immerkær's noise mask, which flat color and even slopes don't stir: a
    /// quarter of the way up its values, below where edges and texture are.
    private static func noise(_ pixels: UnsafeMutablePointer<UInt8>, width: Int, height: Int, where included: (Int) -> Bool) -> Double? {
        guard width > 2, height > 2 else { return nil }
        var light = [Int16](repeating: 0, count: width * height)
        for index in light.indices {
            let red = Int(pixels[index * 4]) * 54, green = Int(pixels[index * 4 + 1]) * 183, blue = Int(pixels[index * 4 + 2]) * 19
            light[index] = Int16((red + green + blue + 128) >> 8)
        }
        var histogram = [Int](repeating: 0, count: 16 * 255 + 1), read = 0
        for y in 1..<height - 1 {
            for x in 1..<width - 1 {
                let at = y * width + x
                guard included(at), pixels[at * 4 + 3] == 255 else { continue }
                let corners = Int(light[at - width - 1]) + Int(light[at - width + 1]) + Int(light[at + width - 1]) + Int(light[at + width + 1])
                let sides = Int(light[at - width]) + Int(light[at - 1]) + Int(light[at + 1]) + Int(light[at + width])
                histogram[abs(corners - 2 * sides + 4 * Int(light[at]))] += 1
                read += 1
            }
        }
        guard read >= enough else { return nil }
        let target = Double(read) / 4
        var passed = 0.0
        for (value, amount) in histogram.enumerated() where amount > 0 {
            if passed + Double(amount) >= target {
                let within = max(0, Double(value) - 0.5 + (target - passed) / Double(amount))
                // A normal spread's quarter point is 0.3186 of its deviation, and the mask's is 6 times the noise's.
                return within / (6 * 0.3186)
            }
            passed += Double(amount)
        }
        return nil
    }

    private nonisolated struct SplitMix {
        var state: UInt64
        /// The next number, from 0 up to 1.
        mutating func unit() -> Double {
            state &+= 0x9E37_79B9_7F4A_7C15
            var value = state
            value = (value ^ (value >> 30)) &* 0xBF58_476D_1CE4_E5B9
            value = (value ^ (value >> 27)) &* 0x94D0_49BB_1331_11EB
            return Double((value ^ (value >> 31)) >> 11) / Double(1 << 53)
        }
    }
}
