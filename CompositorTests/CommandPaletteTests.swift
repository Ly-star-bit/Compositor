import AppKit
import Testing
@testable import Compositor

@MainActor
struct CommandPaletteTests {
    private func entry(_ id: String, enabled: Bool = true) -> CommandPaletteEntry {
        CommandPaletteEntry(id: id, shortcut: nil, isEnabled: enabled, perform: {})
    }

    @Test func lettersInOrderMatchAndWordStartsCount() {
        #expect(CommandPaletteSearch.score("gb", in: "Filter › Gaussian Blur…") != nil)
        #expect(CommandPaletteSearch.score("BLUR", in: "Filter › Gaussian Blur…") != nil, "case doesn't matter")
        #expect(CommandPaletteSearch.score("bg", in: "Filter › Gaussian Blur…") == nil, "letters must come in order")
        #expect(CommandPaletteSearch.score("", in: "Anything") == 0)
        let wordStarts = CommandPaletteSearch.score("gb", in: "Filter › Gaussian Blur…")!
        let midWord = CommandPaletteSearch.score("gb", in: "Edit › Debug Tab")!
        #expect(wordStarts > midWord)
    }

    @Test func rankingPutsTheBestAndEnabledFirst() {
        let entries = [entry("Edit › Paste"), entry("Layer › Flip Layer Horizontal"),
                       entry("Filter › Gaussian Blur…"), entry("Filter › Motion Blur…"),
                       entry("Edit › Undo", enabled: false), entry("Image › Levels…")]
        #expect(CommandPaletteSearch.rank(entries, query: "gau").first?.id == "Filter › Gaussian Blur…")
        #expect(CommandPaletteSearch.rank(entries, query: "blur").map(\.id) == ["Filter › Gaussian Blur…", "Filter › Motion Blur…"]
                || CommandPaletteSearch.rank(entries, query: "blur").map(\.id) == ["Filter › Motion Blur…", "Filter › Gaussian Blur…"])
        #expect(CommandPaletteSearch.rank(entries, query: "fl").first?.id == "Layer › Flip Layer Horizontal")
        // No query: everything, enabled first, in menu order.
        let all = CommandPaletteSearch.rank(entries, query: "")
        #expect(all.count == entries.count && all.last?.id == "Edit › Undo" && all.first?.id == "Edit › Paste")
        #expect(CommandPaletteSearch.rank(entries, query: "e u").map(\.id).last == "Edit › Undo", "disabled after enabled")
    }

    /// Typing a tool's name finds the tool first, not a long title that happens to hold its letters scattered.
    @Test func wholeWordsBeatScatteredLetters() {
        let entries = [entry("Layer › New Adjustment Layer › Hue/Saturation…"), entry("Tool › Lasso"), entry("Tool › Polygonal Lasso")]
        #expect(CommandPaletteSearch.rank(entries, query: "lasso").map(\.id) == ["Tool › Lasso", "Tool › Polygonal Lasso",
                                                                               "Layer › New Adjustment Layer › Hue/Saturation…"])
        let model = CommandPaletteModel(entries: entries)
        model.query = "lasso"
        model.move(by: 1)
        model.query = "lasso"
        #expect(model.selected?.id == "Tool › Polygonal Lasso", "Return writing the same text back keeps the choice")
    }

    /// Each typed word starting a word ranks a title high, the shortest first: "new layer" is New Blank Layer.
    @Test func typedWordsStartingWords() {
        let entries = [entry("Layer › New Adjustment Layer › Curves…"), entry("Layer › New Adjustment Layer › Exposure…"),
                       entry("Layer › Duplicate Layer"), entry("Layer › New Blank Layer")]
        #expect(CommandPaletteSearch.rank(entries, query: "new layer").first?.id == "Layer › New Blank Layer")
    }

    /// Against the app's own SwiftUI menu bar, not a hand-built one: its commands are listed, disabled ones greyed
    /// (SwiftUI takes their action away), and running one runs its SwiftUI action.
    @Test func realMenuBarRunsItsCommands() async throws {
        let bar = try #require(NSApp.mainMenu)
        let session = EditorSession()
        func entries() -> [CommandPaletteEntry] {
            CommandPaletteMenu.entries(in: bar, skipping: CommandPaletteController.skipped, for: session, filters: .shared)
        }
        func gridState() -> NSControl.StateValue? {
            bar.items.first { $0.title == "View" }?.submenu?.items.first { $0.title == "Pixel Grid (800% and above)" }?.state
        }
        let listed = entries()
        let titles = Set(listed.map(\.title))
        #expect(titles.contains("Filter › Gaussian Blur…") && !titles.contains("View › Search Commands…"))
        // The test host has no document open, so Zoom In is disabled: listed, greyed.
        let zoom = try #require(listed.first { $0.title == "View › Zoom In" })
        #expect(!zoom.isEnabled)
        let grid = try #require(listed.first { $0.title == "View › Pixel Grid (800% and above)" })
        let before = try #require(gridState())
        grid.perform()
        try await Task.sleep(for: .milliseconds(300))
        let after = entries() // Reading the menu again refreshes it, as opening the palette does.
        #expect(gridState() != before, "the toggle's SwiftUI binding flipped")
        #expect(after.first { $0.title == grid.title }?.isOn != grid.isOn, "and the palette's checkmark follows it")
        grid.perform() // Put it back.
        try await Task.sleep(for: .milliseconds(300))
    }

    private func chinese(_ titles: [String]) -> [CommandPaletteEntry] {
        let table = ["图像": ["Image"], "调整": ["Adjustments"], "曲线…": ["Curves…"], "色阶": ["Levels"], "滤镜": ["Filter"]]
        return titles.map { CommandPaletteSearch.withOtherNames(entry($0), english: table) }
    }

    @Test func aChineseTitleIsFoundByItsPinyinAndItsEnglishName() {
        let entries = chinese(["滤镜 › 高斯模糊…", "图像 › 调整 › 曲线…", "图像 › 调整 › 色阶…", "编辑 › 拷贝"])
        func found(_ query: String) -> [String] { CommandPaletteSearch.rank(entries, query: query).map(\.title) }
        for query in ["quxian", "qu xian", "qx", "curves", "Curves"] { #expect(found(query).first == "图像 › 调整 › 曲线…", "\(query)") }
        #expect(found("sejie").first == "图像 › 调整 › 色阶…")
        #expect(found("levels").first == "图像 › 调整 › 色阶…")
        for query in ["gaosi", "mohu", "gsmh"] { #expect(found(query) == ["滤镜 › 高斯模糊…"], "\(query)") }
        // 调 reads tiao here, and the menus on the way to a command find it too.
        #expect(found("tiaozheng") == ["图像 › 调整 › 曲线…", "图像 › 调整 › 色阶…"])
        // Not from the middle of a syllable.
        #expect(found("uxian").isEmpty && found("aosi").isEmpty)
    }

    @Test func theTitleShownOutranksAnotherName() {
        let entries = chinese(["图像 › 调整 › 曲线…", "窗口 › AI 面板"])
        // "a" is in the second title itself, and in the first only in its English name.
        #expect(CommandPaletteSearch.rank(entries, query: "a").map(\.title) == ["窗口 › AI 面板", "图像 › 调整 › 曲线…"])
    }

    @Test func aToolAnswersToTheNameItIsIdentifiedBy() {
        var tool = entry("Tool › Lasso")
        tool = CommandPaletteEntry(id: tool.id, title: "工具 › 套索", shortcut: nil, isEnabled: true, perform: {})
        let entries = [CommandPaletteSearch.withOtherNames(tool, english: [:])]
        for query in ["lasso", "taosuo", "ts"] { #expect(CommandPaletteSearch.rank(entries, query: query).count == 1, "\(query)") }
    }

    @Test func pinyinIsReadASyllableAtATime() {
        #expect(CommandPaletteSearch.syllables("调整") == ["tiao", "zheng"])
        #expect(CommandPaletteSearch.syllables("滤镜") == ["lv", "jing"])
        #expect(CommandPaletteSearch.syllables("可选颜色") == ["ke", "xuan", "yan", "se"])
        #expect(CommandPaletteSearch.syllables("导出为 PSD…") == ["dao", "chu", "wei", "psd"])
    }

    @Test func anEnglishTitleHasNoOtherNames() {
        let named = CommandPaletteSearch.withOtherNames(entry("Filter › Gaussian Blur…"), english: [:])
        #expect(named.english.isEmpty && named.pinyin.isEmpty)
    }
}
