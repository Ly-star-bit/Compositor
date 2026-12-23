import AppKit
import Testing
@testable import Compositor

/// The fields a liquify layer's steps leave in history: held as what differs, and exactly what they were when read.
@MainActor struct LiquifyFieldTests {
    private static let columns = 300, rows = 200
    /// A field and those made from it one after the other, each changed in `regions`, and what each should read as.
    private static func chain(_ regions: [CGRect]) -> (fields: [LiquifyField], values: [[Float]]) {
        var values = (0..<columns * rows * 2).map { _ in Float.random(in: -9...9) }
        var fields = [LiquifyField(columns: columns, rows: rows, values: values)], all = [values]
        for region in regions {
            for y in Int(region.minY)..<Int(region.maxY) { for x in Int(region.minX)..<Int(region.maxX) {
                values[(y * columns + x) * 2] += 1; values[(y * columns + x) * 2 + 1] = .random(in: -9...9)
            } }
            let next = LiquifyField(columns: columns, rows: rows, values: values)
            fields.last?.keepDifference(from: next)
            fields.append(next); all.append(values)
        }
        return (fields, all)
    }
    private static let regions = [CGRect(x: 0, y: 0, width: 1, height: 1), CGRect(x: 280, y: 190, width: 20, height: 10), CGRect(x: 40, y: 50, width: 60, height: 30),
                                  .zero, CGRect(x: 50, y: 40, width: 30, height: 90), CGRect(x: 0, y: 0, width: 300, height: 200), CGRect(x: 0, y: 199, width: 300, height: 1),
                                  CGRect(x: 299, y: 0, width: 1, height: 200), CGRect(x: 10, y: 10, width: 20, height: 20)]

    @Test func eachReadsAsItWasInAnyOrder() {
        let (fields, all) = Self.chain(Self.regions), whole = Self.columns * Self.rows * 8
        // One stroke over all of it leaves two whole.
        #expect(fields.filter { $0.bytes == whole }.count == 2)
        #expect(fields.map(\.bytes).reduce(0, +) < whole * 5 / 2)
        for index in Array(fields.indices.reversed()) + Array(fields.indices) + (0..<60).map({ _ in Int.random(in: 0..<fields.count) }) {
            #expect(fields[index].values == all[index])
        }
        #expect(fields.filter { $0.bytes == whole }.count == 2)
        // Said again, or the other way round, it stays as it is.
        fields[3].keepDifference(from: fields[4]); fields[4].keepDifference(from: fields[3])
        for index in fields.indices { #expect(fields[index].values == all[index]) }
    }

    /// Taken back and gone on from differently, or with those between let go, the rest still read as they were.
    @Test func branchesAndGapsReadAsTheyWere() {
        var (fields, all) = Self.chain(Array(Self.regions.prefix(5)))
        #expect(fields[2].values == all[2])
        var other = all[2]
        for index in 7000..<9000 { other[index] = 4 }
        let branch = LiquifyField(columns: Self.columns, rows: Self.rows, values: other)
        fields[2].keepDifference(from: branch)
        #expect(fields[5].values == all[5] && branch.values == other && fields[0].values == all[0])
        fields.remove(at: 3); all.remove(at: 3)
        fields.removeLast(); all.removeLast()
        for index in fields.indices { #expect(fields[index].values == all[index]) }
        #expect(branch.values == other)
    }

    /// Only its oldest step still held, a history far longer than anyone's goes without running out of stack. A background
    /// thread has the least of that.
    @Test func aLongHistoryIsLetGo() async {
        nonisolated(unsafe) weak var last: LiquifyField?
        nonisolated(unsafe) var oldest: LiquifyField?
        do {
            var values = [Float](repeating: 0, count: 32), field = LiquifyField(columns: 4, rows: 4, values: values)
            oldest = field
            for step in 0..<50_000 {
                values[step % 32] += 1
                let next = LiquifyField(columns: 4, rows: 4, values: values)
                field.keepDifference(from: next)
                field = next
            }
            last = field
        }
        #expect(last != nil)
        await withCheckedContinuation { done in
            let thread = Thread { oldest = nil; done.resume() }
            thread.stackSize = 512 * 1024
            thread.start()
        }
        #expect(last == nil)
    }

    /// Saving, exporting and the canvas read at once, from their own threads.
    @Test func readAtOnceEachIsItself() async {
        let (fields, all) = Self.chain(Self.regions)
        let wrong = await withTaskGroup(of: Int.self) { group in
            for worker in 0..<8 {
                group.addTask {
                    var wrong = 0
                    for step in 0..<40 { let index = (step * 7 + worker * 3) % fields.count; if fields[index].values != all[index] { wrong += 1 } }
                    return wrong
                }
            }
            return await group.reduce(0, +)
        }
        #expect(wrong == 0)
    }

    private func brush(_ session: EditorSession, from: CGPoint, to: CGPoint, diameter: CGFloat = 50) {
        session.brushSettings.diameter = diameter
        session.beginBrush(at: from); session.continueBrush(at: to); session.finishBrushImmediately()
        #expect(session.brushError == nil)
    }
    private func settings(_ session: EditorSession) -> LiquifyLayerSettings? { session.document?.layers.first { $0.isLiquifyLayer }?.adjustment?.liquifySettings }

    /// Strokes on a layer, over the whole canvas too, with and without a face warp: all of them undone and done again, and
    /// saved from the middle, each step is what it was, while history holds little more than what they changed.
    @Test(arguments: [false, true]) func strokesUndoneAndDoneAgainAreExact(_ face: Bool) async throws {
        guard MetalWarp.pipelines != nil else { return }
        let session = try LiquifyLayerTests.photoSession()
        if face { try LiquifyLayerTests.addFaceLayer(session) } else { session.addAdjustment(.liquify) }
        session.selectTool(.blur); session.blurMode = .liquify
        session.brushSettings.liquify = .push; session.brushSettings.hardness = 0.5; session.brushSettings.opacity = 1
        var steps: [(brush: [Float]?, drawn: [Float]?, picture: CGImage)] = []
        func note() async throws { steps.append((settings(session)?.brush?.values, settings(session)?.drawn?.values, try await LiquifyLayerTests.export(session))) }
        func check(_ index: Int) async throws {
            #expect(settings(session)?.brush?.values == steps[index].brush && settings(session)?.drawn?.values == steps[index].drawn, "step \(index)")
            #expect(try LiquifyLayerTests.difference(try await LiquifyLayerTests.export(session), steps[index].picture).most == 0, "step \(index)")
        }
        try await note()
        for step in 0..<8 {
            if step == 5 { brush(session, from: CGPoint(x: 0, y: 360), to: CGPoint(x: 600, y: 360), diameter: 700) }
            else { brush(session, from: CGPoint(x: 100 + step * 50, y: 200 + step * 30), to: CGPoint(x: 130 + step * 50, y: 210 + step * 30)) }
            try await note()
        }
        let whole = 600 * 720 * 8
        #expect(session.history.retainedBytes(current: session.document) < whole * (face ? 3 : 2), "\(session.history.retainedBytes(current: session.document)) of \(whole)")
        for index in (0..<8).reversed() { session.undo(); try await check(index) }
        for index in 1...4 { session.redo(); try await check(index) }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("liquify-field-\(UUID()).comp")
        defer { try? FileManager.default.removeItem(at: folder) }
        try await ProjectStore.shared.save(try #require(session.projectSnapshot()), to: folder)
        let opened = EditorSession()
        opened.installProject(try await ProjectStore.shared.load(from: folder), from: folder)
        #expect(settings(opened)?.brush?.values == steps[4].brush && settings(opened)?.drawn?.values == steps[4].drawn)
        for index in 5...8 { session.redo(); try await check(index) }
        // Another way on from the middle.
        for _ in 0..<5 { session.undo() }
        brush(session, from: CGPoint(x: 300, y: 600), to: CGPoint(x: 340, y: 600))
        let other = settings(session)?.brush?.values
        session.undo(); try await check(3)
        session.redo()
        #expect(settings(session)?.brush?.values == other)
        for index in (0..<4).reversed() { session.undo(); try await check(index) }
    }
}
