import Foundation

/// What the undo steps of all open documents may keep between them. Each had the whole of it to itself: four tabs of large
/// strokes kept four times as much.
final class UndoBudget {
    private struct Member { weak var history: DocumentHistory? }
    private var members: [Member] = []
    let byteLimit: Int
    /// The history of the document on screen, the last to give anything up.
    var inUse: () -> DocumentHistory? = { nil }
    private let pressure = DispatchSource.makeMemoryPressureSource(eventMask: [.warning, .critical], queue: .main)

    init(byteLimit: Int = DocumentHistory.defaultByteLimit) {
        self.byteLimit = byteLimit
        pressure.setEventHandler { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.memoryIsShort(critical: self.pressure.data.contains(.critical))
            }
        }
        pressure.resume()
    }

    func share(with history: DocumentHistory) {
        history.budget = self
        members.append(Member(history: history))
    }

    /// What all the steps and snapshots come to, and the snapshots alone.
    var retainedBytes: Int { members.reduce(0) { $0 + ($1.history?.retained ?? 0) } }
    var retainedBySnapshots: Int { members.reduce(0) { $0 + ($1.history?.retainedBySnapshots ?? 0) } }

    /// The system says memory is short: half the budget, and once it's critical a quarter, for which documents not on
    /// screen give up even their last step.
    func memoryIsShort(critical: Bool) { settle(within: byteLimit / (critical ? 4 : 2), emptiesOthers: critical) }

    func settle() { settle(within: byteLimit, emptiesOthers: false) }

    /// Drops steps, oldest first in each document, until they all fit. The documents not on screen give way first, the one
    /// that keeps the most before the others, but none below an equal share for the sake of the one on screen; that one
    /// is next. Steps that keep nothing of their own don't go: it would free nothing. Snapshots never do: they are counted,
    /// and the steps make room for them.
    private func settle(within limit: Int, emptiesOthers: Bool) {
        members.removeAll { $0.history == nil }
        let histories = members.compactMap(\.history), current = inUse(), others = histories.filter { $0 !== current }
        let room = DocumentHistory.room(of: limit, besideSnapshots: retainedBySnapshots), share = room / max(1, histories.count)
        func most(_ histories: [DocumentHistory]) -> DocumentHistory? { histories.max { $0.retainedBySteps < $1.retainedBySteps } }
        while histories.reduce(0, { $0 + $1.retainedBySteps }) > room {
            let able = others.filter { $0.retainedBySteps > 0 && $0.canDropStep }
            let next = most(able.filter { $0.retainedBySteps > share })
                ?? current.flatMap { $0.retainedBySteps > 0 && $0.canDropStep ? $0 : nil }
                ?? most(able)
                ?? (emptiesOthers ? most(others.filter { $0.retainedBySteps > 0 && $0.hasSteps }) : nil)
            guard let next else { return }
            next.dropOldestStep()
        }
    }
}
