import CoreGraphics
import Foundation
import Testing
@testable import Compositor

/// The undo steps of all open documents fit one budget between them, given up in an order that costs the least.
@MainActor struct UndoBudgetTests {
    /// A document whose every edit leaves a whole picture behind: `side` squared, 4 bytes a pixel, and its thumbnail, 1 pixel.
    @MainActor private final class Open {
        let history = DocumentHistory()
        var document: CanvasDocument
        let side: Int
        static func bytes(_ side: Int) -> Int { side * side * 4 + 4 }

        init(_ budget: UndoBudget, side: Int) throws {
            self.side = side
            document = CanvasDocument(width: 256, height: 256)
            document.layers = [ImageLayer(asset: try Self.asset(side), origin: .zero)]
            budget.share(with: history)
        }
        private static func asset(_ side: Int) throws -> ImportedImage {
            func image(_ side: Int) throws -> CGImage { try #require(BrushRaster.context(width: side, height: side, mask: false).makeImage()) }
            return ImportedImage(image: try image(side), thumbnail: try image(1), name: "Photo")
        }
        func edit(_ times: Int = 1) throws {
            for _ in 0..<times {
                history.begin("Filter", document: document, selection: nil)
                document.layers[0].asset = try Self.asset(side)
                history.end(document: document, selection: nil)
            }
        }
        func rename(_ times: Int) {
            for n in 0..<times {
                history.begin("Rename", document: document, selection: nil)
                document.layers[0].name = "Name \(n) \(UUID())"
                history.end(document: document, selection: nil)
            }
        }
        /// Every step there is, undone and redone, leads back to the document as it is.
        func checkSteps() {
            let now = document
            var undone = 0
            while let step = history.undo() { document = step.document ?? document; undone += 1 }
            for _ in 0..<undone { document = history.redo()?.document ?? document }
            #expect(document == now && !history.canRedo)
        }
    }

    @Test func fourDocumentsKeepWhatOneDid() throws {
        let each = Open.bytes(64), budget = UndoBudget(byteLimit: 20 * each)
        let open = try (0..<4).map { _ in try Open(budget, side: 64) }
        var shown = open[0]
        budget.inUse = { shown.history }
        for document in open {
            shown = document
            try document.edit(20)
            #expect(budget.retainedBytes <= budget.byteLimit)
        }
        // What the budget has cached is what there is.
        #expect(budget.retainedBytes == open.reduce(0) { $0 + $1.history.retainedBytes(current: $1.document) })
        // Those not on screen keep an equal share of it each, the one being worked on the rest, and each says what it lost.
        #expect(open.map(\.history.undoCount) == [5, 5, 5, 5])
        #expect(open.allSatisfy { $0.history.trimmedForMemory == 15 })
        open.forEach { $0.checkSteps() }
    }

    @Test func theDocumentOnScreenGetsWhatTheOthersDontUse() throws {
        let each = Open.bytes(64), budget = UndoBudget(byteLimit: 20 * each)
        let light = try Open(budget, side: 64), quiet = try Open(budget, side: 64), busy = try Open(budget, side: 64)
        var shown = light
        budget.inUse = { shown.history }
        try light.edit(3)
        shown = quiet
        quiet.rename(30)
        shown = busy
        try busy.edit(60)
        // Steps that cost nothing, and a document within its share, lose nothing to a busy one, old as they are.
        #expect(light.history.undoCount == 3 && quiet.history.undoCount == 30 && busy.history.undoCount == 17)
        #expect(light.history.trimmedForMemory == 0 && quiet.history.trimmedForMemory == 0 && busy.history.trimmedForMemory == 43)
        // Back in the light one, the busy one gives way, down to its share.
        shown = light
        try light.edit(30)
        #expect(busy.history.undoCount == 6 && light.history.undoCount == 14 && quiet.history.undoCount == 30)
        [light, quiet, busy].forEach { $0.checkSteps() }
    }

    @Test func aLargeLastStepStaysInEveryDocument() throws {
        let budget = UndoBudget(byteLimit: Open.bytes(64)), open = try (0..<3).map { _ in try Open(budget, side: 128) }
        var shown = open[0]
        budget.inUse = { shown.history }
        for document in open { shown = document; try document.edit(4) }
        #expect(open.allSatisfy { $0.history.undoCount == 1 })
    }

    @Test func shortOfMemoryTheOneOnScreenKeepsItsLastStep() throws {
        let each = Open.bytes(64), budget = UndoBudget(byteLimit: 40 * each)
        let first = try Open(budget, side: 64), second = try Open(budget, side: 64)
        var shown = first
        budget.inUse = { shown.history }
        try first.edit(15)
        shown = second
        try second.edit(15)
        #expect(first.history.undoCount == 15 && second.history.undoCount == 15)
        budget.memoryIsShort(critical: false)
        #expect(budget.retainedBytes <= budget.byteLimit / 2 && first.history.undoCount == 10 && second.history.undoCount == 10)
        budget.memoryIsShort(critical: true)
        #expect(budget.retainedBytes <= budget.byteLimit / 4 && first.history.undoCount == 5 && second.history.undoCount == 5)
        [first, second].forEach { $0.checkSteps() }

        // Too little for even one step each: the one not on screen goes without, the other keeps one.
        let tight = UndoBudget(byteLimit: 4), hidden = try Open(tight, side: 64), used = try Open(tight, side: 64)
        tight.inUse = { used.history }
        try hidden.edit(3)
        try used.edit(3)
        #expect(hidden.history.undoCount == 1 && used.history.undoCount == 1)
        tight.memoryIsShort(critical: false)
        #expect(hidden.history.undoCount == 1 && used.history.undoCount == 1)
        tight.memoryIsShort(critical: true)
        #expect(hidden.history.undoCount == 0 && used.history.undoCount == 1)
        used.checkSteps()
        // It goes on as before.
        try hidden.edit(2)
        #expect(hidden.history.undoCount == 1 && hidden.history.isModified)
    }

    @Test func aClosedDocumentGivesItsPartBack() throws {
        let each = Open.bytes(64), budget = UndoBudget(byteLimit: 10 * each), stays = try Open(budget, side: 64)
        budget.inUse = { stays.history }
        try autoreleasepool {
            let closing = try Open(budget, side: 64)
            try closing.edit(5)
            #expect(budget.retainedBytes == 5 * each)
        }
        #expect(budget.retainedBytes == 0)
        try stays.edit(12)
        #expect(stays.history.undoCount == 10)
    }

    @Test func everyTabOfAWindowSharesOne() throws {
        let workspace = ProjectWorkspace()
        workspace.current.session.createDocument(width: 40, height: 30)
        let second = workspace.addTab()
        #expect(workspace.tabs.count == 2 && workspace.tabs.allSatisfy { $0.session.history.budget === workspace.undoBudget })
        #expect(workspace.undoBudget.byteLimit == DocumentHistory.defaultByteLimit && workspace.undoBudget.inUse() === second.session.history)
        workspace.select(workspace.tabs[0].id)
        #expect(workspace.undoBudget.inUse() === workspace.tabs[0].session.history)
    }
}
