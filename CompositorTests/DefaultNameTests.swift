import CoreGraphics
import Foundation
import Testing
@testable import Compositor

/// What new layers, folders and documents are called, and why a brush refuses: in the language the app runs in. A project
/// may have been made in the other one, so nothing may depend on such a name. Run with -AppleLanguages "(zh-Hans)" as well.
@MainActor
struct DefaultNameTests {
    private let chinese = "Layer".localized == "图层"
    private func session() -> EditorSession {
        let session = EditorSession()
        session.createDocument(width: 40, height: 30, emptyLayer: true)
        return session
    }
    private func pixels(_ gray: CGFloat = 0.5) throws -> CGImage {
        let context = try BrushRaster.context(width: 40, height: 30, mask: false)
        context.setFillColor(CGColor(srgbRed: gray, green: gray, blue: gray, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 40, height: 30))
        return try #require(context.makeImage())
    }

    /// So a run in Chinese is known to be one, and not English passing for it.
    @Test func theAppIsInTheLanguageAskedFor() {
        #expect(chinese == (Locale.preferredLanguages.first?.hasPrefix("zh-Hans") == true))
    }

    @Test func newLayersAndFoldersAreNamedInTheAppsLanguage() throws {
        let session = session()
        #expect(session.activeLayer?.name == (chinese ? "图层 1" : "Layer 1"))
        session.addBlankLayer()
        #expect(session.activeLayer?.name == (chinese ? "图层 2" : "Layer 2"))
        session.duplicateLayers([try #require(session.activeLayerID)])
        #expect(session.activeLayer?.name == (chinese ? "图层 2 拷贝" : "Layer 2 copy"))
        session.addGroup()
        #expect(session.activeLayer?.name == (chinese ? "文件夹 1" : "Folder 1"))
        #expect(session.nextShapeName(.rectangle) == (chinese ? "矩形 1" : "Rectangle 1"))
        #expect(EditorSession.layerName(for: " \n") == (chinese ? "文字" : "Text"))
        let filled = EditorSession()
        filled.createDocument(width: 8, height: 8, emptyLayer: true, background: CGColor(gray: 1, alpha: 1))
        #expect(filled.activeLayer?.name == (chinese ? "背景" : "Background"))
    }

    @Test func newDocumentsAreNumberedInTheAppsLanguage() {
        let workspace = ProjectWorkspace()
        #expect(workspace.tabs.map(\.title) == [chinese ? "未标题" : "Untitled"])
        _ = workspace.addTab(reuseEmpty: false)
        _ = workspace.addTab(reuseEmpty: false)
        #expect(workspace.tabs.map(\.title) == (chinese ? ["未标题", "未标题 2", "未标题 3"] : ["Untitled", "Untitled 2", "Untitled 3"]))
    }

    /// Names already taken are passed over, and a number past 999 has no thousands separator to miss them by.
    @Test func aFreeNameIsFoundAmongTheTaken() {
        let session = session()
        session.document!.layers = (1...1000).filter { $0 != 1000 }.map { ImageLayer(name: DefaultName.layer($0), blankSize: CGSize(width: 1, height: 1)) }
        #expect(session.nextLayerName() == (chinese ? "图层 1000" : "Layer 1000"))
        session.document!.layers.append(ImageLayer(name: DefaultName.layer(1000), blankSize: CGSize(width: 1, height: 1)))
        #expect(session.nextLayerName() == (chinese ? "图层 1001" : "Layer 1001"))
    }

    /// Every reason a brush gives, brought about one by one.
    @Test func aRefusedBrushSaysWhyInTheAppsLanguage() throws {
        let session = session()
        let first = try #require(session.activeLayerID)
        var reasons: [String] = []
        func refused(_ prepare: () -> Void) {
            prepare()
            session.selectTool(.brush)
            session.brushError = nil
            session.beginBrush(at: CGPoint(x: 5, y: 5))
            reasons.append(session.brushError ?? "nothing said")
        }
        refused { session.addBlankLayer(); session.selectLayers([first, session.activeLayerID!], primary: first) }
        refused { session.selectLayers([first], primary: first); session.addGroup() }
        refused { session.selectLayers([first], primary: first); session.document!.layers[0].isVisible = false }
        refused {
            session.document!.layers[0].isVisible = true
            session.document!.layers[0].adjustment = LayerAdjustment(kind: .levels)
        }
        session.document!.layers[0].adjustment = nil
        refused { session.document!.selection = DocumentSelection(path: CGMutablePath(), antialiased: false) }
        session.document!.selection = nil
        session.selectTool(.cloneStamp)
        session.brushError = nil
        session.addPixelLayer(try pixels(), at: .zero, name: "Photo", editName: "Add")
        session.beginBrush(at: CGPoint(x: 5, y: 5))
        reasons.append(session.brushError ?? "nothing said")
        #expect(Set(reasons).count == 6 && !reasons.contains("nothing said"), "\(reasons)")
        for reason in reasons {
            #expect(reason.contains(#/\p{Han}{4}/#) == chinese, "\(reason)")
        }
    }

    /// Split Channels names its layers in the app's language; Channel Pack takes them, and those of a project split in the
    /// other one, without being told.
    @Test func channelPackFindsLayersNamedInEitherLanguage() throws {
        func found(_ names: [String]) -> Bool {
            let layers = names.map { ProjectLayerRecord(id: UUID(), name: $0, isVisible: true,
                transform: LayerTransform(origin: .zero, size: CGSize(width: 1, height: 1)), imageFile: nil) }
            return zip(ChannelPack.Channel.allCases, layers).allSatisfy { ChannelPack.defaultSource(for: $0, in: layers) == .layer($1.id) }
        }
        #expect(found(["Red", "Green", "Blue", "Alpha"]))
        #expect(found(["红", "绿", "蓝", "Alpha"]))
        #expect(found(ChannelPack.Channel.allCases.map { $0.rawValue.localized }))
    }

    /// The marks the portrait code looks its layers up by hold no words, so they are the same in every language, and no two
    /// kinds of layer that lie side by side share one.
    @Test func portraitMarksHoldNoWords() {
        typealias Names = PortraitRetouchNames
        let marks = Names.allMarks + [Names.stampMark, Names.looksMark, Names.personLookMark, Names.backgroundLookMark, Names.backgroundBlurMark,
                                      Names.smoothingMark, Names.grayMark, Names.lightenMark, Names.darkenMark, Names.makeupMark, Names.autoMark]
        for mark in marks + AutoPortraitPart.allCases.map(\.mark) + MakeupPart.allCases.map(\.mark) {
            #expect(!mark.isEmpty && !mark.contains(where: \.isLetter), "\(mark)")
        }
        #expect(Set(AutoPortraitPart.allCases.map(\.mark)).count == AutoPortraitPart.allCases.count)
        #expect(Set(MakeupPart.allCases.map(\.mark)).count == MakeupPart.allCases.count)
        for (name, mark) in [(Names.skinFolder, Names.skinMark), (Names.lightFolder, Names.lightMark), (Names.frequencyFolder, Names.frequencyMark),
                             (Names.smoothing, Names.smoothingMark), (Names.neutralGray, Names.grayMark), (Names.lighten, Names.lightenMark),
                             (Names.darken, Names.darkenMark), (Names.blackWhiteFolder, Names.inspectionMark), (Names.colorFolder, Names.inspectionMark)] {
            #expect(name.hasPrefix(mark), "\(name)")
        }
    }

    /// The portrait layers are told by the mark their names begin with, whatever language the rest is in.
    @Test func portraitLayersAreFoundInAProjectMadeInTheOtherLanguage() throws {
        for (folder, layer) in [("🧴 Skin", "🔥✋ Skin Smoothing"), ("🧴 皮肤", "🔥✋ 磨皮")] {
            let session = EditorSession()
            session.createDocument(width: 40, height: 30)
            session.addPixelLayer(try pixels(), at: .zero, name: "a", editName: "Add")
            session.addGroup()
            session.document!.layers[1].name = folder
            let group = session.document!.layers[1].id
            var smoothing = ImageLayer(name: layer, blankSize: CGSize(width: 40, height: 30))
            smoothing.parentID = group
            session.document!.layers.append(smoothing)
            session.selectLayers([session.document!.layers[0].id], primary: session.document!.layers[0].id)
            #expect(session.retouchLayer(marked: PortraitRetouchNames.skinMark)?.id == group)
            #expect(session.retouchLayer(marked: PortraitRetouchNames.smoothingMark)?.id == smoothing.id)
            #expect(session.canCompare)
        }
    }
}
