import AppKit
import SwiftUI
import Testing
@testable import Compositor

/// What a row of the Layers list says beside the layer's name, and the room it takes.
@MainActor struct LayerRowTests {
    private func descendants(_ view: NSView) -> [NSView] { view.subviews + view.subviews.flatMap { descendants($0) } }

    /// The panel as narrow as the column gets, with its list laid out.
    private func panel(_ session: EditorSession, height: CGFloat = 400) throws -> (host: NSView, window: NSWindow, table: LayerTableView) {
        let host = NSHostingView(rootView: LayersPanel(session: session, width: 340))
        host.frame = CGRect(x: 0, y: 0, width: 340, height: height)
        let window = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        settle(host)
        return (host, window, try #require(descendants(host).compactMap { $0 as? LayerTableView }.first))
    }
    private func settle(_ host: NSView) {
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.05))
        host.layoutSubtreeIfNeeded()
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.05))
    }
    /// The texts a row shows, its name first.
    private func texts(_ row: Int, _ table: NSTableView) throws -> [String] {
        let cell = try #require(table.view(atColumn: 0, row: row, makeIfNecessary: true))
        return cell.subviews.compactMap { $0 as? NSTextField }.filter { !$0.isHidden && !$0.stringValue.isEmpty }
            .sorted { $0.frame.minX < $1.frame.minX }.map(\.stringValue)
    }

    @Test(arguments: [CGSize(width: 3000, height: 2000), CGSize(width: 2000, height: 3000), CGSize(width: 1000, height: 1000),
                      CGSize(width: 4000, height: 500), CGSize(width: 500, height: 4000)])
    func aCanvasOfAnyShapeFitsTheThumbnail(canvas: CGSize) {
        let size = CanvasThumbnail.fittedSize(canvas: canvas, box: LayerRow.box(canvas: canvas))
        #expect(size.width <= 48.01 && size.height <= 32.01)
        #expect(size.width >= 47.9 || size.height >= 31.9, "it should fill the thumbnail one way: \(size)")
    }

    @Test func theModeAndTheOpacityAreShownWhereTheyMatterAndFollowTheControls() throws {
        let session = EditorSession()
        session.createDocument(width: 300, height: 200)
        session.addBlankLayer()
        let id = try #require(session.activeLayerID)
        session.renameLayer(id, to: "Dodge")
        let (host, window, table) = try panel(session)
        defer { window.contentView = nil }
        #expect(try texts(0, table) == ["Dodge"], "nothing to say of a Normal layer at 100%")
        let row = try #require(table.view(atColumn: 0, row: 0, makeIfNecessary: false))

        session.setLayerBlendMode(.softLight)
        session.setLayerOpacity(0.3)
        settle(host)
        #expect(try texts(0, table) == ["Dodge", "\(LayerBlendMode.softLight.title) · 30%"])
        #expect(table.view(atColumn: 0, row: 0, makeIfNecessary: false) === row)

        // A long name keeps its room: the opacity goes first, and never the mode.
        session.renameLayer(id, to: "Background replacement, second try, a little warmer")
        settle(host)
        #expect(try texts(0, table).last == LayerBlendMode.softLight.title)
    }

    @Test func aClippedLayersRowSaysWhatItIsClippedToWhenPointedAt() throws {
        let session = EditorSession()
        session.createDocument(width: 300, height: 200)
        session.addBlankLayer()
        session.renameLayer(try #require(session.activeLayerID), to: "Below")
        session.addBlankLayer()
        let clipped = try #require(session.activeLayerID)
        session.renameLayer(clipped, to: "Above")
        session.toggleClippingMask(clipped)
        let (host, window, table) = try panel(session)
        defer { window.contentView = nil }
        func tip() throws -> [Substring] { try #require(table.view(atColumn: 0, row: 0, makeIfNecessary: true)?.toolTip).split(separator: "\n") }
        #expect(try tip().count == 3)
        #expect(try tip().first == "Above" && tip().last?.contains("Below") == true)
        // Renamed, the layer it's clipped to is called by its new name.
        session.renameLayer(try #require(session.document?.layers.first { $0.name == "Below" }?.id), to: "Portrait")
        settle(host)
        #expect(try tip().last?.contains("Portrait") == true)
    }

    @Test func aLayersEffectsFitInItsRow() throws {
        let session = EditorSession()
        session.createDocument(width: 300, height: 200)
        let context = try #require(CGContext(data: nil, width: 60, height: 40, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                             bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.fill(CGRect(x: 10, y: 10, width: 40, height: 20))
        let image = try #require(context.makeImage())
        session.insert(ImportedImage(image: image, thumbnail: image, name: "Title"))
        for kind in LayerEffectKind.allCases.prefix(3) { session.addEffect(kind); session.finishEffectsEditing(commit: true) }
        let (_, window, table) = try panel(session)
        defer { window.contentView = nil }
        let cell = try #require(table.view(atColumn: 0, row: 0, makeIfNecessary: true))
        let effects = try #require(cell.subviews.compactMap { $0 as? NSStackView }.first)
        #expect(effects.arrangedSubviews.count == 3)
        #expect(table.rect(ofRow: 0).height == LayerRow.height(effects: 3))
        #expect(effects.fittingSize.height + LayerRow.height <= table.rect(ofRow: 0).height - LayerRow.gap)
    }

    @Test func aLineIsDrawnOnlyWhereRowsRunPastTheListsEdge() throws {
        let session = EditorSession()
        session.createDocument(width: 300, height: 200)
        session.addBlankLayer()
        let (host, window, table) = try panel(session, height: 260)
        defer { window.contentView = nil }
        let edges = descendants(host).compactMap { $0 as? LayerListEdge }
        #expect(edges.count == 2 && edges.allSatisfy(\.isHidden), "one layer fits")
        for _ in 0..<12 { session.addBlankLayer() }
        settle(host)
        table.scrollRowToVisible(0)
        settle(host)
        #expect(edges.map(\.isHidden) == [true, false], "more rows below")
        table.scrollRowToVisible(5)
        settle(host)
        #expect(edges.map(\.isHidden) == [false, false], "more rows both ways")
        table.scrollRowToVisible(12)
        settle(host)
        #expect(edges.map(\.isHidden) == [false, true], "more rows above")
        #expect(edges.allSatisfy { $0.frame.width == table.enclosingScrollView?.bounds.width && $0.frame.height == 1 })
    }
}
