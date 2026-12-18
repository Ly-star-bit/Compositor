import CoreGraphics
import Foundation
import Testing
@testable import Compositor

/// Recipes: written down and read back, read from hand-written JSON, kept in a folder, and the names a batch gives its files.
@MainActor struct PortraitRecipeTests {
    private func decode(_ json: String) throws -> PortraitRecipe {
        try JSONDecoder().decode(PortraitRecipe.self, from: Data(json.utf8))
    }

    @Test func autoOptionsSurviveAWriteAndRead() {
        var options = AutoPortraitOptions()
        options.strength = 73; options.style = .glam; options.dimension = true; options.teeth = false
        options.amounts[.lips] = 40
        options.teethLift = 31; options.contourDepth = 9
        #expect(AutoRecipe(options).options() == options)
    }

    @Test func aHandWrittenRecipeKeepsTheDefaultsItLeavesOut() throws {
        let recipe = try decode(#"{"name":"x","auto":{"strength":70,"style":"Refined","parts":{"dimension":true}}}"#)
        let options = try #require(recipe.auto).options()
        #expect(options.strength == 70 && options.style == .refined && options.dimension)
        #expect(options.smoothing && options.eyes && !options.brows)
        #expect(options.eyeWhitesLift == AutoPortraitOptions().eyeWhitesLift)
        #expect(recipe.version == 1)
    }

    @Test func outOfRangeAndUnknownValuesAreKeptInRangeOrIgnored() throws {
        let recipe = try decode(#"{"name":"x","auto":{"strength":900,"style":"Wild","amounts":{"lips":-5,"nonsense":50},"tuning":{"teethLift":500}}}"#)
        let options = try #require(recipe.auto).options()
        #expect(options.strength == 100 && options.style == .natural)
        #expect(options.amounts[.lips] == 0 && options.amounts.count == 1)
        #expect(options.teethLift == 60)
    }

    @Test func makeupOptionsSurviveAWriteAndRead() {
        var options = MakeupLook.smoky.options
        options.hair = MakeupItem(isOn: true, color: MakeupColor(0.4, 0.2, 0.1), amount: 55)
        options.hairLift = 30
        let back = MakeupRecipe(options).options()
        #expect(back.finish == options.finish && back.hairLift == 30 && back.hair.isOn)
        // Colors go through "#RRGGBB", so they're kept to a byte.
        #expect(abs(back.hair.color.red - 0.4) < 0.004 && abs(back.lipstick.color.green - options.lipstick.color.green) < 0.004)
        #expect(back.liner.isOn == options.liner.isOn && back.shadow.amount == options.shadow.amount)
    }

    @Test func aLookIsTheStartAndItemsChangeIt() throws {
        let recipe = try decode(##"{"name":"x","makeup":{"look":"Retro Red","items":{"lipstick":{"color":"#00FF00"},"blush":{"on":false}}}}"##)
        let options = try #require(recipe.makeup).options()
        #expect(options.lipstick.color == MakeupColor(0, 1, 0))
        #expect(options.lipstick.amount == MakeupLook.retroRed.options.lipstick.amount)
        #expect(!options.blush.isOn && options.finish == .matte)
    }

    @Test func hexColorsParseAndRejectJunk() {
        #expect(MakeupColor(hex: "#FF8000") == MakeupColor(1, Double(0x80) / 255, 0))
        #expect(MakeupColor(hex: "ff8000") != nil)
        #expect(MakeupColor(hex: "#FFF") == nil && MakeupColor(hex: "zzzzzz") == nil && MakeupColor(hex: "") == nil)
        #expect(MakeupColor(0.5, 0.5, 0.5).hex == "#808080")
    }

    @Test func bodyValuesAreClamped() {
        let adjustments = BodyRecipe(waist: 500, legs: -500, headSize: .nan).adjustments
        #expect(adjustments.waist == 100 && adjustments.legs == -100 && adjustments.headSize == 0 && adjustments.arms == 0)
        #expect(BodyRecipe().adjustments.isNeutral)
    }

    @Test func aRecipeWithNothingInItIsEmpty() throws {
        #expect(PortraitRecipe(name: "x").isEmpty)
        #expect(PortraitRecipe(name: "x", body: BodyRecipe(waist: 0)).isEmpty)
        #expect(!PortraitRecipe(name: "x", auto: AutoRecipe()).isEmpty)
        #expect(BuiltInRecipes.all.allSatisfy { !$0.isEmpty && !$0.name.isEmpty })
        #expect(Set(BuiltInRecipes.all.map(\.name)).count == BuiltInRecipes.all.count)
    }

    @Test func aRecipeSurvivesJSON() throws {
        let recipe = PortraitRecipe(name: "Round trip", auto: AutoRecipe(AutoPortraitOptions()), makeup: MakeupRecipe(MakeupLook.rose.options),
                                    body: BodyRecipe(waist: 12, legLength: 30))
        let data = try JSONEncoder().encode(recipe)
        #expect(try JSONDecoder().decode(PortraitRecipe.self, from: data) == recipe)
    }

    @Test func theStoreKeepsReloadsAndDeletes() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("recipes-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = PortraitRecipeStore(folder: folder)
        #expect(store.saved.isEmpty)
        let mine = PortraitRecipe(name: "My / Look: 1", auto: AutoRecipe(strength: 50))
        try store.save(mine)
        #expect(store.saved == [mine] && store.recipe(named: "  my / look: 1 ") == mine)
        // A new store over the same folder finds it again.
        #expect(PortraitRecipeStore(folder: folder).saved == [mine])
        store.delete(mine)
        #expect(store.saved.isEmpty && PortraitRecipeStore(folder: folder).saved.isEmpty)
    }

    @Test func theStoreRefusesWhatItShouldNot() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("recipes-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = PortraitRecipeStore(folder: folder)
        #expect(throws: PortraitRecipeStore.StoreError.self) { try store.save(PortraitRecipe(name: "  ", auto: AutoRecipe())) }
        #expect(throws: PortraitRecipeStore.StoreError.self) { try store.save(PortraitRecipe(name: "x")) }
        let builtIn = try #require(BuiltInRecipes.all.first)
        #expect(throws: PortraitRecipeStore.StoreError.self) { try store.save(builtIn) }
        let junk = folder.appendingPathComponent("junk.json")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data("not a recipe".utf8).write(to: junk)
        #expect(throws: PortraitRecipeStore.StoreError.self) { try store.importRecipe(from: junk) }
    }

    @Test func namesThatSpellTheSameFileEachKeepTheirOwnRecipe() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("recipes-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = PortraitRecipeStore(folder: folder)
        let a = PortraitRecipe(name: "Look (A)", auto: AutoRecipe(strength: 10)), b = PortraitRecipe(name: "Look [A]", auto: AutoRecipe(strength: 90))
        #expect(PortraitRecipeStore.fileName(a.name) == PortraitRecipeStore.fileName(b.name))
        try store.save(a)
        try store.save(b)
        #expect(Set(store.saved.map(\.name)) == ["Look (A)", "Look [A]"])
        #expect(store.recipe(named: "Look (A)")?.auto?.strength == 10 && store.recipe(named: "look [a]")?.auto?.strength == 90)
        // Saved again, a name keeps its own file; deleted, only it goes; and another store over the folder agrees.
        try store.save(PortraitRecipe(name: "Look (A)", auto: AutoRecipe(strength: 20)))
        #expect(store.saved.count == 2 && store.recipe(named: "Look (A)")?.auto?.strength == 20)
        store.delete(a)
        #expect(store.saved.map(\.name) == ["Look [A]"] && PortraitRecipeStore(folder: folder).saved.map(\.name) == ["Look [A]"])
    }

    @Test func namesAreOneWhateverTheirCaseOrTheSpaceRoundThem() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("recipes-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = PortraitRecipeStore(folder: folder)
        // A built-in's name is refused in any case: a recipe saved under it could never be reached by name.
        let builtIn = try #require(BuiltInRecipes.all.first)
        #expect(throws: PortraitRecipeStore.StoreError.self) {
            try store.save(PortraitRecipe(name: " " + builtIn.name.uppercased() + " ", auto: AutoRecipe()))
        }
        try store.save(PortraitRecipe(name: "Wedding", auto: AutoRecipe(strength: 10)))
        try store.save(PortraitRecipe(name: " wedding ", auto: AutoRecipe(strength: 30)))
        #expect(store.saved.count == 1 && store.recipe(named: "WEDDING")?.auto?.strength == 30 && store.saved.first?.name == "wedding")
        #expect(PortraitRecipeStore.key("  Wedding\n") == "wedding")
    }

    @Test func fileNamesAreSafe() {
        #expect(PortraitRecipeStore.fileName("a/b:c") == "a-b-c.json")
        #expect(PortraitRecipeStore.fileName("///") == "recipe.json")
        #expect(PortraitRecipeStore.fileName(String(repeating: "x", count: 300)).count == 85)
    }

    @Test func batchNamesNeverOverwrite() {
        let folder = URL(fileURLWithPath: "/out", isDirectory: true)
        let taken: Set<String> = ["/out/IMG-retouched.jpg", "/out/IMG-retouched-2.jpg"]
        let url = PortraitBatch.destination(for: "IMG", in: folder, format: .jpeg) { taken.contains($0.path) }
        #expect(url.lastPathComponent == "IMG-retouched-3.jpg")
        #expect(PortraitBatch.destination(for: "IMG", in: folder, format: .png) { taken.contains($0.path) }.lastPathComponent == "IMG-retouched.png")
    }
}
