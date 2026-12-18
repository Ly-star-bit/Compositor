import CoreGraphics
import Testing
@testable import Compositor

@MainActor struct ToneGraphTests {
    /// A curve's points at either end draw whole inside the well, and a drag reads back the level drawn there.
    @Test func plotKeepsTheEndsInsideAndDragsReadWhatIsDrawn() {
        let size = CGSize(width: 320, height: 320)
        let plot = ToneGraph.plot(in: size)
        let black = ToneGraph.location(of: .zero, in: plot), white = ToneGraph.location(of: CGPoint(x: 1, y: 1), in: plot)
        // A selected point's dot is 4.5 across from its center.
        for end in [black, white] {
            #expect(end.x - 4.5 >= 1 && end.x + 4.5 <= size.width - 1)
            #expect(end.y - 4.5 >= 1 && end.y + 4.5 <= size.height - 1)
        }
        #expect(black.y > white.y, "output rises up the graph")
        for level in [CGPoint(x: 0.25, y: 0.8), CGPoint(x: 0.6, y: 0.1), .zero, CGPoint(x: 1, y: 1)] {
            let back = ToneGraph.level(at: ToneGraph.location(of: level, in: plot), in: plot)
            #expect(abs(back.x - level.x) < 1e-9 && abs(back.y - level.y) < 1e-9)
        }
        // Camera Raw's parametric plot leaves its dividers' strip clear along the foot.
        let parametric = ToneGraph.plot(in: size, bottom: 14)
        #expect(parametric.maxY == plot.maxY - 14 && parametric.width == plot.width)
    }

    /// The three histograms stack without gaps or overlaps: each bin is covered from the foot up to its highest channel
    /// exactly once, by regions named for the channels that reach there.
    @Test func overlapsTileEveryBin() {
        let red: [CGFloat] = [0.9, 0.2, 0.5, 0, 0.3, 0.7]
        let green: [CGFloat] = [0.4, 0.6, 0.5, 0, 0.3, 0.1]
        let blue: [CGFloat] = [0.1, 0.8, 0.2, 0, 0.3, 0.7]
        let regions = ToneGraph.overlaps([red, green, blue])
        for bin in red.indices {
            let values = [red[bin], green[bin], blue[bin]]
            let spans = regions.compactMap { mask, region -> (mask: Int, lower: CGFloat, upper: CGFloat)? in
                region.upper[bin] > region.lower[bin] ? (mask, region.lower[bin], region.upper[bin]) : nil
            }.sorted { $0.lower < $1.lower }
            var top: CGFloat = 0
            for span in spans {
                #expect(span.lower == top, "bin \(bin): no gap or overlap below \(span.mask)")
                top = span.upper
                // Every channel named reaches the region's top; every other one stops at or below its foot.
                for channel in 0..<3 {
                    if span.mask & (1 << channel) != 0 { #expect(values[channel] >= span.upper) }
                    else { #expect(values[channel] <= span.lower) }
                }
            }
            #expect(top == values.max()!, "bin \(bin) is covered up to its highest channel")
        }
        // Red alone over green and blue in the first bin; all three, equal, in the fifth; nothing in the fourth.
        #expect(regions[1]?.upper[0] == 0.9 && regions[1]?.lower[0] == 0.4)
        #expect(regions[7]?.upper[4] == 0.3)
        #expect(regions.values.allSatisfy { $0.upper[3] == $0.lower[3] })
        #expect(ToneGraph.overlaps([red, green]).isEmpty, "three channels or none")
    }

    /// Curves shows the layer's histogram behind its graph, measured as Levels measures it: inside the selection, and
    /// for an adjustment layer, of what lies under it.
    @Test func curvesMeasuresTheHistogramBehindItsGraph() async throws {
        let fixtures = AdjustmentLayerTests()
        let session = EditorSession()
        session.createDocument(width: 2, height: 2)
        session.insert(try fixtures.image(.white))
        session.beginFilter(.curves)
        var edit = try #require(session.filterEdit)
        for _ in 0..<400 where edit.histogram == nil { try await Task.sleep(for: .milliseconds(10)) }
        var bins = try #require(edit.histogram)
        #expect(bins.count == 4 && abs(bins[0][255] - 4) < 1e-9 && abs(bins[1][255] - 4) < 1e-9)
        session.cancelFilter()

        // Two of the four pixels selected.
        session.applySelection(CGPath(rect: CGRect(x: 0, y: 0, width: 1, height: 2), transform: nil), mode: .replace, name: "Select")
        session.beginFilter(.curves)
        edit = try #require(session.filterEdit)
        for _ in 0..<400 where edit.histogram == nil { try await Task.sleep(for: .milliseconds(10)) }
        bins = try #require(edit.histogram)
        #expect(abs(bins[0][255] - 2) < 1e-9)
        session.cancelFilter()

        // Other filters measure nothing.
        session.beginFilter(.gaussianBlur)
        edit = try #require(session.filterEdit)
        try await Task.sleep(for: .milliseconds(100))
        #expect(edit.histogram == nil)
        session.cancelFilter()

        session.deselect()
        session.addAdjustment(.curves)
        let id = try #require(session.adjustmentEditingID)
        await session.beginAdjustmentEditing(id)
        edit = try #require(session.filterEdit)
        for _ in 0..<400 where edit.histogram == nil { try await Task.sleep(for: .milliseconds(10)) }
        bins = try #require(edit.histogram)
        #expect(abs(bins[0][255] - 4) < 1e-9, "the white layer under the adjustment")
        session.cancelFilter()
    }
}
