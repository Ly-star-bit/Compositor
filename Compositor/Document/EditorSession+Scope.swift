import CoreGraphics

extension EditorSession {
    /// The whole picture as Camera Raw's scope measures it, from a copy no larger than `side` on its longest side:
    /// a 40-megapixel document costs a thumbnail's worth of drawing, and a histogram cannot tell the difference.
    func documentScope(side: CGFloat = 1024) -> CameraRawScope? {
        guard let document, document.size.width > 0, document.size.height > 0 else { return nil }
        let scale = min(1, side / max(document.size.width, document.size.height))
        let width = max(1, Int((document.size.width * scale).rounded()))
        let height = max(1, Int((document.size.height * scale).rounded()))
        guard let context = try? BrushRaster.context(width: width, height: height, mask: false) else { return nil }
        context.scaleBy(x: scale, y: scale)
        // What the canvas shows, previews included: a Levels or filter being dragged moves the histogram with it.
        drawLiveComposite(document, in: context, previews: true)
        guard let image = context.makeImage() else { return nil }
        // Every pixel of the small copy: a quarter of them leaves the histogram ragged.
        return CameraRawScope.make(image, step: 1)
    }
}
