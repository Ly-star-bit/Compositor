import AppKit
import Testing
@testable import Compositor

@MainActor
struct FontMenuFacesTests {
    @Test func listsTheReportedFacesSortedWithTheOneInUse() {
        // A face in use stays listed even when nothing installed answers to it, so the menu can still show it.
        let names = FontMenuFaces.names(available: ["Courier", "Avenir-Book"], inUse: ["", "NotInstalled-Regular"])
        #expect(names == ["Avenir-Book", "Courier", "NotInstalled-Regular"])
    }

    @Test func aFaceInUseBringsItsFamily() {
        let names = FontMenuFaces.names(available: [], inUse: ["Helvetica-Bold"])
        #expect(names.contains("Helvetica"))
        #expect(names.contains("Helvetica-Oblique"))
        #expect(names == names.sorted())
    }

    @Test func searchMatchesEveryWordInAnyCase() {
        #expect(FontMenuFaces.matches("Rockwell-Bold", "rock bold"))
        #expect(FontMenuFaces.matches("Rockwell-Bold", "BOLD"))
        #expect(!FontMenuFaces.matches("Rockwell-Regular", "rock bold"))
        #expect(FontMenuFaces.matches("Anything", "  "))
    }

    @Test func searchFindsAFamilyByItsTypedName() {
        #expect(FontMenuFaces.family(named: "helvetica").contains("Helvetica-Bold"))
        // Extra words after the family name narrow the list later; they don't stop the family being found.
        #expect(FontMenuFaces.family(named: "helvetica bold").contains("Helvetica-Bold"))
        #expect(FontMenuFaces.family(named: "no such family zz").isEmpty)
        #expect(FontMenuFaces.family(named: "").isEmpty)
    }

    /// Rockwell ships with macOS but is left out of `availableFonts`; text set in it must still offer Bold.
    @Test(.enabled(if: NSFont(name: "Rockwell-Bold", size: 12) != nil))
    func aFamilyMacOSDoesNotListStillOffersItsFaces() {
        let names = FontMenuFaces.names(available: NSFontManager.shared.availableFonts, inUse: ["Rockwell-Regular"])
        #expect(names.contains("Rockwell-Bold"))
        #expect(names.contains("Rockwell-Italic"))
        #expect(names.contains("Rockwell-BoldItalic"))
    }

    /// Whatever language the app is in, a font is found by its Chinese names too, and its own family comes first: 黑体 is a
    /// family, and what others call their black face.
    @Test(arguments: [("苹方", "PingFangSC-Regular"), ("苹方 中粗体", "PingFangSC-Semibold"), ("宋体", "STSongti-SC-Regular"),
                      ("黑体", "STHeitiSC-Medium"), ("楷体", "STKaitiSC-Regular"), ("蘋方", "PingFangSC-Regular"),
                      ("PingFang SC", "PingFangSC-Regular"), ("pingfang semi", "PingFangSC-Semibold")])
    func aChineseFontIsFoundByItsNames(query: String, face: String) throws {
        guard NSFont(name: face, size: 12) != nil else { return }
        let names = FontMenuFaces.names(inUse: [face]), found = FontMenuFaces.found(query, in: names)
        #expect(found.contains(face))
        #expect(found.count < names.count / 4)
        let words = query.split(separator: " ")
        if words.count == 1 { #expect(FontNames.of(found[0]).families.contains(FontFaceNames.folded(query)), "\(found[0]) comes first") }
    }

    @Test func aSearchByPostScriptNameFindsWhatItAlwaysDid() {
        let names = FontMenuFaces.names(inUse: [])
        for query in ["helvetica", "bold", "neue light", "-Italic", "MÉNLO"] {
            let before = names.filter { name in
                query.split(separator: " ").allSatisfy { name.range(of: $0, options: [.caseInsensitive, .diacriticInsensitive]) != nil }
            }
            #expect(Set(FontMenuFaces.found(query, in: names)).isSuperset(of: before), "\(query)")
        }
        #expect(FontMenuFaces.found("no such face zz", in: names).isEmpty)
        #expect(FontMenuFaces.found("", in: names).count == names.count)
    }

    /// The name macOS's own menus show, where there is one in the app's language; otherwise the name it has always had.
    @Test func aFaceShowsItsNameInTheAppsLanguage() {
        let names = FontMenuFaces.names(inUse: [])
        for name in names {
            var language: Unmanaged<CFString>?
            let menus = CTFontDescriptorCopyLocalizedAttribute(CTFontDescriptorCreateWithNameAndSize(name as CFString, 12),
                                                               kCTFontDisplayNameAttribute, &language) as? String
            let isOwn = (language?.takeRetainedValue() as String?).map { !$0.hasPrefix("en") } ?? false
            #expect(FontNames.of(name).shown == (isOwn ? menus : name))
        }
        #expect(FontNames.of("NotInstalled-Regular").shown == "NotInstalled-Regular")
        // Listed with those first, none left out.
        let listed = FontMenuFaces.listed(names)
        #expect(listed.sorted() == names)
        #expect(listed.filter { !FontNames.of($0).isLocalized } == names.filter { !FontNames.of($0).isLocalized })
        #expect(listed.firstIndex { !FontNames.of($0).isLocalized } == listed.count(where: { FontNames.of($0).isLocalized }))
    }
}
