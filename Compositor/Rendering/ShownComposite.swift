import CoreGraphics
import Foundation

/// The whole picture as the canvas shows it, kept for what reads it again and again while the document stays as it is:
/// Clone Stamp's strokes, and its preview under the pointer, sampling all layers, and Spot Healing's what lies under the
/// layer it heals on. It is made off the main thread as soon as the document has changed and the tool is over the canvas,
/// so a press or a move of the pointer finds it there. Asked for with what the document shows now, it never hands out a
/// picture of anything else.
@MainActor final class ShownComposite {
    /// One picture: what it is of, and who makes it. The thread that claims it first does, and nobody makes it twice.
    nonisolated final class Work: @unchecked Sendable {
        let snapshot: ProjectSnapshot
        /// Made at 16 bits a channel as well.
        let sixteenBit: Bool
        private let lock = NSCondition()
        private var claimed = false
        private var dropped = false
        private var made: (image: CGImage?, deep: CGImage?) = (nil, nil)
        private var isDone = false
        fileprivate init(_ snapshot: ProjectSnapshot, sixteenBit: Bool) { self.snapshot = snapshot; self.sixteenBit = sixteenBit }

        /// `inTurn`: for the picture nobody waits for yet, which isn't made once it is dropped.
        fileprivate func claim(inTurn: Bool = false) -> Bool {
            lock.withLock { if claimed || (inTurn && dropped) { return false }; claimed = true; return true }
        }
        fileprivate func drop() { lock.withLock { dropped = true } }
        /// The picture, nil until it is made or when it couldn't be.
        var image: CGImage? { lock.withLock { made.image } }
        /// The same at 16 bits.
        var deep: CGImage? { lock.withLock { made.deep } }
        fileprivate var failed: Bool { lock.withLock { isDone && made.image == nil } }
        fileprivate func run() {
            let image = try? SnapshotCompositor.composite(snapshot)
            let deep = sixteenBit && image != nil ? try? SnapshotCompositor.composite(snapshot, sixteenBit: true) : nil
            lock.withLock { made = (sixteenBit && deep == nil ? nil : image, deep); isDone = true; lock.broadcast() }
        }
        /// Makes the picture, or waits while it is being made. Not for the main thread.
        func finish() {
            if claim() { run() } else { lock.withLock { while !isDone { lock.wait() } } }
        }
    }

    private var work: Work?
    private var item: DispatchWorkItem?
    private let queue = DispatchQueue(label: "Compositor.ShownComposite", qos: .userInitiated)
    /// How many documents' states it has been asked for: another number, another picture.
    private(set) var state = 0
    /// Whether there is one, or one on its way.
    var isKept: Bool { work != nil }
    /// Told on the main thread when the picture last asked for is there.
    var whenReady: (() -> Void)?

    /// The picture of `snapshot` when it is there. When it isn't, it is on its way after this.
    func picture(of snapshot: ProjectSnapshot) -> CGImage? { work(of: snapshot).image }

    /// The picture of `snapshot`, there already or on its way, for a thread that can wait for it. `retrying`: once more if
    /// it couldn't be made.
    func work(of snapshot: ProjectSnapshot, sixteenBit: Bool = false, retrying: Bool = false) -> Work {
        if let work, work.sixteenBit == sixteenBit, work.snapshot.shows(theSameAs: snapshot), !(retrying && work.failed) { return work }
        let work = begin(snapshot, sixteenBit: sixteenBit), item = DispatchWorkItem { [weak self] in
            guard work.claim(inTurn: true) else { return }
            work.run()
            DispatchQueue.main.async { MainActor.assumeIsolated {
                if let self, self.work === work { self.whenReady?() }
            } }
        }
        self.item = item
        queue.async(execute: item)
        return work
    }

    /// The picture of `snapshot`, made here and now when it isn't there yet; nil when it can't be.
    func pictureNow(of snapshot: ProjectSnapshot) -> CGImage? {
        var work = self.work
        if work?.snapshot.shows(theSameAs: snapshot) != true || work?.failed == true { work = begin(snapshot) }
        guard let work else { return nil }
        if let image = work.image { return image }
        if work.claim() { work.run() } else { item?.wait() }
        return work.image
    }

    /// Lets go of the picture, and of the layers' pixels it was made from.
    func forget() {
        work?.drop()
        work = nil
        item = nil
    }

    /// One that has not been begun for what the document was before won't be.
    private func begin(_ snapshot: ProjectSnapshot, sixteenBit: Bool = false) -> Work {
        forget()
        let work = Work(snapshot, sixteenBit: sixteenBit)
        self.work = work
        state += 1
        return work
    }
}

nonisolated extension ProjectSnapshot {
    /// Whether the two draw the same picture for certain: the same layers in the same places, with the very same pixels.
    func shows(theSameAs other: ProjectSnapshot) -> Bool {
        let (a, b) = (manifest, other.manifest)
        guard a.width == b.width, a.height == b.height, a.layers.count == b.layers.count else { return false }
        return zip(a.layers, b.layers).allSatisfy { x, y in
            x.id == y.id && x.isVisible == y.isVisible && x.transform == y.transform && x.parentID == y.parentID && x.isGroup == y.isGroup
                && x.opacity == y.opacity && x.blendMode == y.blendMode && x.maskSourceID == y.maskSourceID && x.effects == y.effects
                && x.maskEnabled == y.maskEnabled && x.maskPlacement == y.maskPlacement && x.adjustment == y.adjustment
                && images[x.id]?.image === other.images[y.id]?.image && images[x.id]?.deep === other.images[y.id]?.deep
                && masks[x.id]?.image === other.masks[y.id]?.image
        }
    }
}
