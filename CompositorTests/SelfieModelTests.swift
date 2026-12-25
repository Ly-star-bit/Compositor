import CryptoKit
import Foundation
import SwiftUI
import Testing
@testable import Compositor

/// Google's selfie model: its download, which only Settings starts, and what is made of what it finds. Nothing here goes out:
/// the address is made up and answered here, with a small model that tells six colors apart, and the real one is watched for
/// anybody who asks it.
@MainActor @Suite(.serialized) struct SelfieModelTests {
    init() { SelfieServer.start() }

    /// A model kept in a folder of the test's own.
    private func scratch() -> SelfieModel {
        var model = SelfieModel()
        model.home = FileManager.default.temporaryDirectory.appendingPathComponent("SelfieModelTests-\(UUID())", isDirectory: true)
        model.source = SelfieServer.address
        model.package = ModelPackage(files: SelfieServer.files.map { file in
            .init(name: file.name, path: file.path, sha256: SHA256.hash(data: file.data).map { String(format: "%02x", $0) }.joined())
        })
        model.size = Int64(SelfieServer.files.map(\.data.count).reduce(0, +))
        return model
    }
    private func download(_ body: (SelfieModelDownload) async throws -> Void) async throws {
        let model = scratch()
        defer { try? FileManager.default.removeItem(at: model.home) }
        try await body(SelfieModelDownload(model))
    }
    private func wait(_ what: String, until done: () -> Bool) async throws {
        let end = Date().addingTimeInterval(20)
        while !done() {
            try #require(Date() < end, "\(what)")
            try await Task.sleep(for: .milliseconds(5))
        }
    }
    private func wait(_ download: SelfieModelDownload) async throws {
        try await wait("the download ends") { if case .downloading = download.state { false } else { true } }
    }
    /// What a download makes in the temporary folder.
    private func leftovers() throws -> Set<String> {
        Set(try FileManager.default.contentsOfDirectory(atPath: FileManager.default.temporaryDirectory.path).filter { $0.hasPrefix("Model-") })
    }
    /// 60 × 40 of the small model's colors: hair, skin and clothes across the top, a bag, a face and nothing across the bottom.
    private func colors(_ width: Int = 60, _ height: Int = 40) throws -> CGImage {
        try drawn(width, height) { x, y in
            let column = x * 3 / width, isTop = y * 2 < height
            let thing: SelfieModel.Shares.Thing = isTop ? [.hair, .bodySkin, .clothes][column] : [.others, .faceSkin, .background][column]
            return SelfieServer.color(thing)
        }
    }
    private func drawn(_ width: Int, _ height: Int, _ color: (Int, Int) -> [UInt8]) throws -> CGImage {
        let context = try BrushRaster.context(width: width, height: height, mask: false)
        let pixels = try #require(context.data).assumingMemoryBound(to: UInt8.self)
        for y in 0..<height { for x in 0..<width {
            let new = color(x, y)
            for part in 0..<3 { pixels[y * context.bytesPerRow + x * 4 + part] = new[part] }
            pixels[y * context.bytesPerRow + x * 4 + 3] = 255
        } }
        return try #require(context.makeImage())
    }

    // MARK: The download

    @Test func downloadRunsOnceHoweverOftenItIsPressedAndDeleteTakesItBack() async throws {
        try await download { download in
            let before = try leftovers()
            #expect(download.state == .absent && !download.model.isReady)
            SelfieServer.hold("weight.bin")
            download.start()
            download.start()
            #expect(download.state == .downloading(0))
            // Half of the last file has come, and it goes on as it comes.
            try await wait("all of them are asked for") { SelfieServer.asked.count == 3 }
            try await wait("it says how far it is") { if case .downloading(let share) = download.state { share > 0.1 && share < 1 } else { false } }
            download.start()
            #expect(!download.model.isReady && download.problem == nil)
            SelfieServer.release()
            try await wait(download)
            #expect(download.state == .ready && download.model.isReady && download.problem == nil && SelfieServer.asked.count == 3)
            // There already, it isn't fetched again.
            download.start()
            #expect(download.state == .ready && SelfieServer.asked.count == 3)
            #expect(try leftovers() == before)
            // Another look at the same folder, as at the next launch.
            #expect(SelfieModelDownload(download.model).state == .ready)
            download.delete()
            #expect(download.state == .absent && !download.model.isReady && download.problem == nil)
            #expect(try FileManager.default.contentsOfDirectory(atPath: download.model.home.path).isEmpty)
            #expect(try download.model.shares(in: colors()) == nil && SelfieServer.asked.count == 3)
        }
    }

    @Test func cancelLeavesNothingHalfDoneAndItCanBeStartedAgain() async throws {
        try await download { download in
            let before = try leftovers()
            SelfieServer.hold("weight.bin")
            download.start()
            try await wait("all of them are asked for") { SelfieServer.asked.count == 3 }
            download.cancel()
            #expect(download.state == .absent && download.problem == nil)
            // Pressed again at once, while the first is still ending: the first neither ends the second nor says anything.
            download.start()
            try await wait("they are asked for again") { SelfieServer.asked.count == 6 }
            #expect(download.state != .absent)
            download.cancel()
            try await wait("the first ones are taken away") { (try? leftovers()) == before }
            try await Task.sleep(for: .milliseconds(50))
            #expect(download.state == .absent && download.problem == nil && !FileManager.default.fileExists(atPath: download.model.folder.path))
            SelfieServer.release()
            download.start()
            download.cancel()
            download.start()
            try await wait(download)
            #expect(download.state == .ready && download.problem == nil)
            try await wait("nothing is left of the others") { (try? leftovers()) == before }
        }
    }

    enum Trouble: CaseIterable { case otherBytes, cutShort, notThere, offline, noModel }
    @Test(arguments: Trouble.allCases) func aDownloadThatFailsSaysWhyKeepsNothingAndCanBePressedAgain(_ trouble: Trouble) async throws {
        try await download { download in
            let before = try leftovers()
            var model = download.model
            let words: String
            switch trouble {
            case .otherBytes: SelfieServer.answers["weight.bin"] = .data(Data(repeating: 7, count: 4096)); words = "isn’t the model as it was published"
            case .cutShort: SelfieServer.answers["model.mlmodel"] = .data(SelfieServer.files[1].data.dropLast(9)); words = "isn’t the model as it was published"
            case .notThere: SelfieServer.answers["Manifest.json"] = .status(404); words = "didn’t send it"
            case .offline: SelfieServer.answers["model.mlmodel"] = .fails(.notConnectedToInternet); words = "couldn’t be reached"
            // As published, by its fingerprint, and nothing Core ML can open.
            case .noModel:
                let junk = Data("not a model".utf8)
                SelfieServer.answers["model.mlmodel"] = .data(junk)
                model.package = ModelPackage(files: model.package.files.map { file in
                    file.name != "model.mlmodel" ? file : .init(name: file.name, path: file.path, sha256: SHA256.hash(data: junk).map { String(format: "%02x", $0) }.joined())
                })
                words = "couldn’t be kept on this Mac"
            }
            let failing = SelfieModelDownload(model)
            failing.start()
            try await wait(failing)
            #expect(failing.state == .absent && !model.isReady && !FileManager.default.fileExists(atPath: model.folder.path))
            #expect(failing.problem?.contains(words) == true, "\(failing.problem ?? "nothing said")")
            #expect(try leftovers() == before)
            guard trouble != .noModel else { return }
            SelfieServer.answers = [:]
            failing.start()
            #expect(failing.problem == nil)
            try await wait(failing)
            #expect(failing.state == .ready && failing.problem == nil)
        }
    }

    @Test func aCopyThatNoLongerOpensGoesWhenItIsUsed() async throws {
        try await download { download in
            let compiled = download.model.folder.appendingPathComponent("SelfieMulticlass.mlmodelc", isDirectory: true)
            try FileManager.default.createDirectory(at: compiled, withIntermediateDirectories: true)
            download.refresh()
            #expect(download.state == .ready)
            #expect(try download.model.shares(in: colors()) == nil)
            download.refresh()
            #expect(download.state == .absent && SelfieServer.asked.isEmpty)
        }
    }

    // MARK: Who else asks for it

    @Test func nothingButTheButtonFetchesIt() async throws {
        // Clothes in Camera Raw, a system whose Vision has no finder, and the Select menu, with the made-up address and the real one.
        for model in [scratch(), SelfieModel()] where !model.isReady {
            let session = try await CameraRawMaskPanelTests.panel(), masks = try #require(session.cameraRawMaskEdit)
            masks.picture.findClothes = { try PeopleClothes.find(in: $0, model: model) }
            await session.makeCameraRawMask(.clothes)
            #expect(masks.message == PeopleParts.Failure.noFinder(.clothes).localizedDescription && masks.waiting != nil && !masks.hasMask)
            session.cancelFilter()
            #expect(try PeopleSegments.find(in: colors(), vision: { _ in nil }, model: model) == nil)
            await session.selectPeople(.skin) { image in
                #expect(PeopleSegments.find(in: image, vision: { _ in nil }, model: model) == nil)
                return nil
            }
            #expect(session.brushError == PeopleParts.Failure.nobody.localizedDescription)
        }
        #expect(SelfieServer.asked.isEmpty)
        // It would have been noticed: the real address is asked for its three files by the button, and answered here.
        var real = SelfieModel()
        real.home = scratch().home
        try #require(real.package.files.allSatisfy { SelfieServer.canInit(with: URLRequest(url: real.source.appendingPathComponent($0.name))) })
        let download = SelfieModelDownload(real)
        download.start()
        try await wait(download)
        #expect(download.state == .absent && download.problem?.contains("couldn’t be reached") == true && !SelfieServer.asked.isEmpty)
    }

    @Test(.enabled(if: AppSources.canRead)) func onlyTheCardInSettingsStartsIt() throws {
        for (path, text) in try AppSources.all() where path != "IO/SelfieModel.swift" {
            #expect(!text.contains("SelfieModel().fetched") && !text.contains("SelfieModelDownload.shared.start"), "\(path)")
            #expect(path == "UI/AIProvidersSettings.swift" || !text.contains("SelfieModelDownload(") && !text.contains("download.start()"), "\(path)")
        }
    }

    // MARK: What it finds

    @Test func thingsAreFoundWhereTheyAre() async throws {
        try await download { download in
            download.start()
            try await wait(download)
            // Standing, lying, small and long pictures; a large one is laid out smaller.
            for (width, height) in [(60, 40), (300, 900), (900, 300), (33, 32), (1600, 1200)] {
                let shares = try #require(download.model.shares(in: colors(width, height)))
                #expect(max(shares.width, shares.height) == min(1280, max(width, height)) && shares.values.count == 6 * shares.width * shares.height)
                let places: [(SelfieModel.Shares.Thing, Double, Double)] = [(.hair, 1, 1), (.bodySkin, 3, 1), (.clothes, 5, 1), (.others, 1, 3), (.faceSkin, 3, 3), (.background, 5, 3)]
                for (thing, x, y) in places {
                    let at = Int(y / 4 * Double(shares.height)) * shares.width + Int(x / 6 * Double(shares.width))
                    #expect(shares.plane(thing)[at] > 0.8, "\(thing) at \(width) × \(height)")
                    let all = SelfieModel.Shares.Thing.allCases.map { shares.plane($0)[at] }.reduce(0, +)
                    #expect(abs(all - 1) < 0.02)
                }
            }
            // Nobody is in the drawing, whatever its colors say.
            let picture = try colors(400, 300)
            #expect(throws: PeopleParts.Failure.self) { try PeopleClothes.find(in: picture, model: download.model) }
            let found = try #require(PeopleSegments.find(in: picture, vision: { _ in nil }, model: download.model))
            #expect(Set(found.planes.keys) == [.skin, .hair] && found.planes.values.allSatisfy(\.isEmpty))
            // What Vision finds comes first.
            let vision = PeopleSegments(planes: [.skin: MaskPlane(width: 3, height: 2)])
            #expect(PeopleSegments.find(in: picture, vision: { _ in vision }, model: download.model)?.planes.keys.count == 1)
        }
    }

    @Test func theSquaresCoverThePictureFromEndToEnd() {
        for (width, height) in [(200, 200), (201, 200), (300, 200), (200, 300), (1280, 320), (320, 1280), (1, 1)] {
            let squares = SelfieModel.squares(width: width, height: height), side = CGFloat(min(width, height))
            #expect(squares.first?.origin == .zero && squares.last?.maxX == CGFloat(width) && squares.last?.maxY == CGFloat(height))
            #expect(squares.allSatisfy { $0.width == side && $0.height == side } && squares.count <= 7)
            for (one, next) in zip(squares, squares.dropFirst()) { #expect(one.intersection(next).width * one.intersection(next).height >= side * side * 0.35) }
        }
    }

    /// The model sees clothes in a flower and on a dog. Whether anybody is there to wear them is asked as it is for skin.
    @Test func clothesNeedSomeoneWhoWearsThem() async throws {
        try await download { download in
            download.start()
            try await wait(download)
            let picture = try colors(400, 300), face = AutoPortraitTests.face(center: CGPoint(x: 100, y: 100)).scaled(by: 0.5)
            /// What is said of clothes where the finder says `skin` of everything, and there are a face and people or not.
            func failure(skin: UInt8, hasFace: Bool, showsPeople: Bool) -> PeopleParts.Failure? {
                let finders = PeopleParts.Finders(segments: { shown in
                    var plane = MaskPlane(width: shown.width, height: shown.height)
                    plane.data = [UInt8](repeating: skin, count: plane.data.count)
                    return PeopleSegments(planes: [.skin: plane, .hair: MaskPlane(width: shown.width, height: shown.height)])
                }, faces: { _ in (hasFace ? [face] : [], Later { [] }) }, features: { _, boxes in boxes.map { _ in nil } }, showsPeople: { _ in showsPeople })
                do { _ = try PeopleClothes.find(in: picture, model: download.model, finders: finders); return nil } catch { return error as? PeopleParts.Failure }
            }
            #expect(failure(skin: 0, hasFace: false, showsPeople: false) == .nobody)
            #expect(failure(skin: 0, hasFace: true, showsPeople: false) == .nobody, "a face in the leaves")
            // Someone is there, though Vision gives a drawing no outline to dress: a face, a hand close up, a body without a head.
            #expect(failure(skin: 250, hasFace: true, showsPeople: false) == PeopleParts.Failure.none(.clothes))
            #expect(failure(skin: 250, hasFace: false, showsPeople: false) == PeopleParts.Failure.none(.clothes))
            #expect(failure(skin: 0, hasFace: false, showsPeople: true) == PeopleParts.Failure.none(.clothes))
        }
    }

    /// Clothes too small for the model to see in the whole picture are laid over, and what it did see stays.
    @Test func clothesOfSomeoneSmallAreSeenCloseUp() async throws {
        try await download { download in
            download.start()
            try await wait(download)
            let green = SelfieServer.color(.clothes), picture = try drawn(600, 400) { x, _ in x < 300 ? green : [0, 0, 0] }
            // In the whole picture it saw nothing on the left, and a coat at the far right.
            var values = [Float](repeating: 0, count: 6 * 600 * 400)
            for i in 0..<600 * 400 { values[(i % 600 < 500 ? SelfieModel.Shares.Thing.background : .clothes).rawValue * 240_000 + i] = 1 }
            let nearby = PeopleNearby(picture), part = nearby.body(under: CGRect(x: 135, y: 85, width: 30, height: 30))
            let clothes = try PeopleClothes.closer(SelfieModel.Shares(width: 600, height: 400, values: values), on: [part], of: nearby, in: picture, model: download.model).plane(.clothes)
            #expect(part.area == CGRect(x: 60, y: 58, width: 180, height: 210))
            #expect(clothes[150 * 600 + 150] > 0.8 && clothes[150 * 600 + 30] == 0 && clothes[150 * 600 + 400] == 0 && clothes[150 * 600 + 550] == 1)
            for x in 40..<150 { #expect(abs(clothes[150 * 600 + x] - clothes[150 * 600 + x - 1]) < 0.15, "a border at \(x)") }
        }
    }

    // MARK: Clothes

    /// Someone drawn 200 × 260 before a gray wall: hair to row 40, a face to row 90, a shirt to row 230 with a bag before it at
    /// the right, hands under it. The model sees all of that `off` columns too far to the right, and soft at the edges.
    private func someone(off: Int = 0) throws -> (photo: CGImage, shares: SelfieModel.Shares, person: MaskPlane, known: PeopleSegments) {
        func thing(_ x: Int, _ y: Int) -> SelfieModel.Shares.Thing {
            if (80..<120).contains(x), (10..<90).contains(y) { return y < 40 ? .hair : .faceSkin }
            guard (40..<160).contains(x), (90..<250).contains(y) else { return .background }
            return y >= 230 ? .bodySkin : x >= 120 && (150..<200).contains(y) ? .others : .clothes
        }
        let photo = try drawn(200, 260) { x, y in
            switch thing(x, y) {
            case .background: [150, 150, 150]
            case .hair: [40, 30, 25]
            case .faceSkin, .bodySkin: [225, 180, 155]
            case .clothes: [40, 70, 160]
            case .others: [120, 40, 30]
            }
        }
        var values = [Float](repeating: 0, count: 6 * 200 * 260)
        for y in 0..<260 { for x in 0..<200 {
            // Sure at most to nine tenths, and going over from one thing to the next within nine pixels, as the model is.
            for step in -4...4 { values[thing(x - off + step, y).rawValue * 52_000 + y * 200 + x] += 0.9 / 9 }
            for part in 0..<6 { values[part * 52_000 + y * 200 + x] += 0.1 / 6 }
        } }
        func plane(_ things: SelfieModel.Shares.Thing...) -> MaskPlane {
            var plane = MaskPlane(width: 200, height: 260)
            for y in 0..<260 { for x in 0..<200 where things.contains(thing(x, y)) { plane.data[y * 200 + x] = 255 } }
            return plane
        }
        return (photo, SelfieModel.Shares(width: 200, height: 260, values: values), plane(.hair, .faceSkin, .bodySkin, .clothes, .others),
                PeopleSegments(planes: [.skin: plane(.faceSkin, .bodySkin), .hair: plane(.hair)]))
    }

    @Test(arguments: [0, 3, -3]) func clothesEndWhereThePhotoAndThePersonDo(off: Int) throws {
        let (photo, shares, person, known) = try someone(off: off)
        let clothes = try PeopleClothes.clothes(shares, person: person, known: known, over: photo)
        func at(_ x: Int, _ y: Int) -> Int { Int(clothes.data[y * 200 + x]) }
        #expect(clothes.width == 200 && clothes.height == 260)
        for (x, y) in [(100, 120), (60, 170), (100, 220), (42, 170), (157, 120), (100, 93), (100, 227)] { #expect(at(x, y) > 230, "the shirt at \(x), \(y): \(at(x, y))") }
        for (x, y) in [(100, 25), (100, 60), (100, 86), (100, 240), (38, 170), (162, 120), (10, 10)] { #expect(at(x, y) < 10, "not the shirt at \(x), \(y): \(at(x, y))") }
        #expect(at(145, 175) < 10, "the bag: \(at(145, 175))")
    }

    @Test func theModelsWordStandsWhereVisionTakesASleeveForSkinOrMissesAHand() throws {
        let (photo, shares, person, known) = try someone()
        // Vision takes half of the shirt for skin; and it doesn't see the hands.
        var skin = try #require(known.planes[.skin])
        for y in 0..<260 { for x in 0..<200 { if y >= 230 { skin.data[y * 200 + x] = 0 } else if y >= 100, x < 100, person.data[y * 200 + x] > 0 { skin.data[y * 200 + x] = 255 } } }
        let clothes = try PeopleClothes.clothes(shares, person: person, known: PeopleSegments(planes: [.skin: skin, .hair: known.planes[.hair]!]), over: photo)
        #expect(clothes.data[170 * 200 + 70] > 230 && clothes.data[240 * 200 + 100] < 10)
        // Without anything known, the model and the outline have to do.
        let alone = try PeopleClothes.clothes(shares, person: person, known: nil, over: photo)
        #expect(alone.data[170 * 200 + 70] > 230 && alone.data[60 * 200 + 100] < 10 && alone.data[240 * 200 + 100] < 10 && alone.data[170 * 200 + 20] == 0)
        // Nobody in the outline has clothes on.
        #expect(try PeopleClothes.clothes(shares, person: MaskPlane(width: 200, height: 260), known: nil, over: photo).isEmpty)
    }

    @Test func skinAndHairStandInWhereVisionHasNoFinder() throws {
        let (photo, shares, person, known) = try someone()
        var near = person
        // Skin seen in the wall, away from everyone.
        var values = shares.values
        for y in 100..<140 { for x in 0..<25 { for part in 0..<6 { values[part * 52_000 + y * 200 + x] = part == 2 ? 0.9 : 0.02 } } }
        near.data = person.data
        let found = try #require(PeopleSegments(SelfieModel.Shares(width: 200, height: 260, values: values), near: near, over: photo))
        for (part, places) in [(PeopleSegments.Part.skin, [(100, 60, true), (100, 240, true), (100, 20, false), (100, 150, false), (12, 120, false)]),
                               (.hair, [(100, 25, true), (100, 70, false), (12, 25, false)])] {
            let plane = try #require(found.planes[part])
            for (x, y, isIt) in places { #expect(isIt ? plane.data[y * 200 + x] > 230 : plane.data[y * 200 + x] < 10, "\(part) at \(x), \(y)") }
            // It lies on what Vision would have found, but for a pixel or two at the edges.
            let vision = try #require(known.planes[part]), apart = zip(plane.data, vision.data).filter { abs(Int($0) - Int($1)) > 128 }.count
            #expect(apart < 200, "\(part): \(apart) pixels")
        }
        #expect(found.planes[.beard] == nil && found.planes[.glasses] == nil && found.planes[.teeth] == nil)
    }
}

/// Stands where the network would be for the model's addresses, the made-up one and the real one: it notes who asks, and
/// answers the first as it is told to.
nonisolated final class SelfieServer: URLProtocol, @unchecked Sendable {
    enum Answer { case data(Data), status(Int), fails(URLError.Code) }
    static let address = URL(string: "https://selfie-model.invalid/files/")!
    private static let lock = NSLock()
    nonisolated(unsafe) private static var known: [String: Answer] = [:], names: [String] = [], held: String?, waiting: [SelfieServer] = []
    private var isStopped = false

    static func start() {
        URLProtocol.registerClass(self)
        lock.withLock { known = [:]; names = []; held = nil; waiting = [] }
    }
    /// What it says instead of sending a file.
    static var answers: [String: Answer] {
        get { lock.withLock { known } }
        set { lock.withLock { known = newValue } }
    }
    /// The files asked for so far.
    static var asked: [String] { lock.withLock { names } }
    /// Sends no more than half of the file `name` until `release`.
    static func hold(_ name: String) { lock.withLock { held = name } }
    static func release() {
        let now = lock.withLock { defer { waiting = []; held = nil }; return waiting }
        for request in now { request.finish() }
    }

    override class func canInit(with request: URLRequest) -> Bool {
        request.url?.host() == address.host() || request.url?.path().contains("mediapipe-selfie") == true
    }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    private var data: Data {
        let name = request.url!.lastPathComponent
        if case .data(let data)? = Self.answers[name] { return data }
        return Self.files.first { $0.name == name }!.data
    }
    override func startLoading() {
        let url = request.url!, name = url.lastPathComponent
        Self.lock.withLock { Self.names.append(name) }
        guard url.host() == Self.address.host() else { client?.urlProtocol(self, didFailWithError: URLError(.cannotFindHost)); return }
        var status = 200
        switch Self.answers[name] {
        case .fails(let code)?: client?.urlProtocol(self, didFailWithError: URLError(code)); return
        case .status(let code)?: status = code
        default: break
        }
        let length = data.count
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: ["Content-Length": "\(length)"])!, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data.prefix(length / 2))
        let waits = Self.lock.withLock { if Self.held == name { Self.waiting.append(self); return true } else { return false } }
        if !waits { finish() }
    }
    private func finish() {
        guard !Self.lock.withLock({ isStopped }) else { return }
        client?.urlProtocol(self, didLoad: data.suffix(from: data.count / 2))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() { Self.lock.withLock { isStopped = true } }

    // MARK: A small model

    /// The color it takes for each thing.
    static func color(_ thing: SelfieModel.Shares.Thing) -> [UInt8] {
        switch thing {
        case .background: [0, 0, 0]
        case .hair: [0, 0, 255]
        case .bodySkin: [255, 0, 0]
        case .faceSkin: [255, 255, 0]
        case .clothes: [0, 255, 0]
        case .others: [255, 255, 255]
        }
    }
    /// A Core ML package of the selfie model's shape: `image`, 256 × 256, to `classes`, six shares for each pixel, by which of
    /// the colors above is nearest. The last file is there for its size.
    static let files: [(name: String, path: String, data: Data)] = {
        let manifest = """
        {"fileFormatVersion": "1.0.0", "rootModelIdentifier": "1", "itemInfoEntries": {
          "1": {"author": "com.apple.CoreML", "description": "Model", "name": "model.mlmodel", "path": "com.apple.CoreML/model.mlmodel"},
          "2": {"author": "com.apple.CoreML", "description": "Weights", "name": "weights", "path": "com.apple.CoreML/weights"}}}
        """
        return [("Manifest.json", "Manifest.json", Data(manifest.utf8)), ("model.mlmodel", "Data/com.apple.CoreML/model.mlmodel", model),
                ("weight.bin", "Data/com.apple.CoreML/weights/weight.bin", Data(repeating: 1, count: 40_000))]
    }()
    /// The model in the protocol buffers of Core ML's Model.proto: one convolution of a single pixel, and a softmax.
    private static let model: Data = {
        func number(_ value: Int) -> Data {
            var value = UInt64(value), data = Data()
            repeat { data.append(UInt8(value & 127) | (value > 127 ? 128 : 0)); value >>= 7 } while value > 0
            return data
        }
        func field(_ id: Int, _ value: Int) -> Data { number(id << 3) + number(value) }
        func field(_ id: Int, _ data: Data) -> Data { number(id << 3 | 2) + number(data.count) + data }
        func field(_ id: Int, _ text: String) -> Data { field(id, Data(text.utf8)) }
        func floats(_ values: [Float]) -> Data { field(1, values.reduce(into: Data()) { data, value in withUnsafeBytes(of: value) { data.append(contentsOf: $0) } }) }
        let side = SelfieModel.Shares.side, colors = SelfieModel.Shares.Thing.allCases.map { color($0).map { Float($0) / 255 } }
        let image = field(1, "image") + field(3, field(4, field(1, side) + field(2, side) + field(3, 20)))
        let classes = field(1, "classes") + field(3, field(5, field(1, number(6) + number(side) + number(side)) + field(2, 65568)))
        // The nearest of the colors is the one with the largest 2·color·pixel − color².
        let weights = floats(colors.flatMap { $0.map { 2 * 8 * $0 / 255 } }), bias = floats(colors.map { -8 * $0.map { $0 * $0 }.reduce(0, +) })
        let convolution = field(1, 6) + field(2, 3) + field(10, 1) + field(20, number(1) + number(1)) + field(30, number(1) + number(1))
            + field(50, Data()) + field(70, 1) + field(90, weights) + field(91, bias)
        let layers = field(1, field(1, "nearest") + field(2, "image") + field(3, "scores") + field(100, convolution))
            + field(1, field(1, "shares") + field(2, "scores") + field(3, "classes") + field(175, Data()))
        return field(1, 1) + field(2, field(1, image) + field(10, classes)) + field(500, layers)
    }()
}
