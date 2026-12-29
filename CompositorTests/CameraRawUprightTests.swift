import AppKit
import simd
import Testing
@testable import Compositor

/// Guided Upright, measured on pictures with lines drawn in them; and the eyedroppers and the Color Mixer's drag on a picture
/// whose pixels Camera Raw has moved.
@MainActor struct CameraRawUprightTests {
    /// A line through `middle` (0…1 across and down), `angle` degrees clockwise from level.
    private struct Line {
        var middle: CGPoint, angle: Double
        func ends(_ size: CGSize) -> (CGPoint, CGPoint) {
            let reach = min(size.width, size.height) * 0.3, dx = cos(angle * .pi / 180) * reach, dy = sin(angle * .pi / 180) * reach
            let at = CGPoint(x: middle.x * size.width, y: middle.y * size.height)
            return (CGPoint(x: at.x - dx, y: at.y - dy), CGPoint(x: at.x + dx, y: at.y + dy))
        }
        func guide(_ size: CGSize, backward: Bool = false) -> CameraRawGeometryGuide {
            let (from, to) = backward ? (ends(size).1, ends(size).0) : ends(size)
            return CameraRawGeometryGuide(startX: from.x / size.width, startY: from.y / size.height, endX: to.x / size.width, endY: to.y / size.height)
        }
    }

    /// The first line in red and the second in blue on white.
    private static func picture(_ lines: [Line], _ size: CGSize) throws -> CGImage {
        let context = try BrushRaster.context(width: Int(size.width), height: Int(size.height), mask: false)
        context.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1))
        context.fill(CGRect(origin: .zero, size: size))
        context.setLineWidth(5)
        for (line, color) in zip(lines, [CGColor(srgbRed: 1, green: 0, blue: 0, alpha: 1), CGColor(srgbRed: 0, green: 0, blue: 1, alpha: 1)]) {
            context.setStrokeColor(color)
            context.move(to: line.ends(size).0)
            context.addLine(to: line.ends(size).1)
            context.strokePath()
        }
        return try #require(context.makeImage())
    }

    /// How many degrees the red line (or the blue one) is off level, or off upright, whichever is nearer.
    private static func lean(_ image: CGImage, blue: Bool = false) throws -> Double {
        let context = try BrushRaster.copy(image), bytes = try #require(context.data).assumingMemoryBound(to: UInt8.self)
        var sum = 0.0, x = 0.0, y = 0.0, xx = 0.0, xy = 0.0, yy = 0.0
        for row in 0..<image.height {
            for column in 0..<image.width {
                let pixel = bytes + row * context.bytesPerRow + column * 4
                // What a line of the color takes from white's other channel, where there's any picture.
                let weight = Double(Int(pixel[3]) - Int(pixel[blue ? 0 : 2]))
                guard weight > 8 else { continue }
                let (px, py) = (Double(column), Double(row))
                sum += weight; x += weight * px; y += weight * py
                xx += weight * px * px; xy += weight * px * py; yy += weight * py * py
            }
        }
        try #require(sum > 0)
        let (mx, my) = (x / sum, y / sum)
        let angle = 0.5 * atan2(2 * (xy / sum - mx * my), xx / sum - mx * mx - yy / sum + my * my) * 180 / .pi
        return abs(angle) <= 45 ? angle : angle > 0 ? angle - 90 : angle + 90
    }

    private static func guided(_ guides: [CameraRawGeometryGuide]) -> CameraRawGeometrySettings {
        var geometry = CameraRawGeometrySettings()
        geometry.upright = .guided
        geometry.guides = guides
        return geometry
    }
    private static let sizes = [CGSize(width: 900, height: 600), CGSize(width: 600, height: 900), CGSize(width: 640, height: 640)]

    @Test(arguments: [-30.0, -3, 3, 12, 40, 87, 93, 70], [false, true])
    func aLineComesOutLevelOrUpright(angle: Double, backward: Bool) throws {
        for size in Self.sizes {
            let line = Line(middle: CGPoint(x: 0.45, y: 0.55), angle: angle), image = try Self.picture([line], size)
            #expect(abs(try Self.lean(image)) > 2)
            var geometry = Self.guided([line.guide(size, backward: backward)])
            let correction = geometry.guidedCorrection(width: Int(size.width), height: Int(size.height))
            #expect(correction.vertical == 0 && correction.horizontal == 0 && correction.tilt == 0, "one line only turns the picture")
            let lean = try Self.lean(geometry.apply(image))
            #expect(abs(lean) < 0.1, "\(angle) in \(size): \(lean)")
            // The sliders that don't turn it leave it so; Rotate turns it from there, counterclockwise.
            geometry.aspect = 30; geometry.scale = -20; geometry.offsetX = 10; geometry.offsetY = 40
            #expect(abs(try Self.lean(geometry.apply(image))) < 0.15)
            geometry = Self.guided(geometry.guides)
            geometry.rotate = 5
            #expect(abs(try Self.lean(geometry.apply(image)) + 5) < 0.15)
        }
    }

    /// Two lines leaning toward each other, or all to one side besides.
    @Test(arguments: [(4.0, 4.0), (-5, -5), (6, 1), (2, 5)], [false, true])
    func linesThatConvergeComeOutStraight(leans: (Double, Double), level: Bool) throws {
        for size in Self.sizes {
            let lines = level ? [Line(middle: CGPoint(x: 0.5, y: 0.2), angle: leans.0), Line(middle: CGPoint(x: 0.5, y: 0.8), angle: -leans.1)]
                : [Line(middle: CGPoint(x: 0.2, y: 0.5), angle: 90 + leans.0), Line(middle: CGPoint(x: 0.8, y: 0.5), angle: 90 - leans.1)]
            let image = try Self.picture(lines, size), geometry = Self.guided(lines.map { $0.guide(size) })
            let made = try geometry.apply(image), left = try (Self.lean(made), Self.lean(made, blue: true))
            #expect(abs(left.0) < 0.35 && abs(left.1) < 0.35, "\(leans) in \(size): \(left)")
            // Neither the order they're drawn in nor which way matters.
            let one = geometry.guidedCorrection(width: Int(size.width), height: Int(size.height))
            for other in [[lines[1].guide(size), lines[0].guide(size)], [lines[0].guide(size, backward: true), lines[1].guide(size)]] {
                let same = Self.guided(other).guidedCorrection(width: Int(size.width), height: Int(size.height))
                #expect(abs(same.vertical - one.vertical) < 1e-3 && abs(same.horizontal - one.horizontal) < 1e-3)
                #expect(abs(same.rotate - one.rotate) < 1e-3 && abs(same.tilt - one.tilt) < 1e-3)
            }
        }
    }

    @Test func parallelLinesBringNoPerspective() {
        for size in Self.sizes {
            for angle in [90.0, 93, 0, -4] {
                let places = [CGPoint(x: 0.25, y: 0.3), CGPoint(x: 0.7, y: 0.7)]
                let correction = Self.guided(places.map { Line(middle: $0, angle: angle).guide(size) })
                    .guidedCorrection(width: Int(size.width), height: Int(size.height))
                #expect(abs(correction.vertical) < 1e-3 && abs(correction.horizontal) < 1e-3 && abs(correction.tilt) < 1e-3, "\(angle): \(correction)")
                let off = abs(angle) > 45 ? angle - 90 : angle
                #expect(abs(correction.rotate - off) < 1e-3, "\(angle): \(correction)")
            }
        }
    }

    /// Lines nobody could straighten, with the sliders at their most on top, don't fold the picture over.
    @Test func linesThatMakeNoSenseDontFoldThePicture() {
        for size in Self.sizes {
            for (one, two) in [(40.0, -40.0), (60, 120), (90, 50), (0, 0.1)] {
                for apart in [0, 0.02, 0.4] {
                    var geometry = Self.guided([Line(middle: CGPoint(x: 0.3, y: 0.3), angle: one), Line(middle: CGPoint(x: 0.3 + apart, y: 0.3 + apart), angle: two)]
                        .map { $0.guide(size) })
                    for most in [0.0, -100, 100] {
                        geometry.vertical = most
                        let corners = geometry.corners(width: Int(size.width), height: Int(size.height))
                        let turns = (0..<4).map { index -> CGFloat in
                            let a = corners[index], b = corners[(index + 1) % 4], c = corners[(index + 2) % 4]
                            return (b.x - a.x) * (c.y - b.y) - (b.y - a.y) * (c.x - b.x)
                        }
                        #expect(turns.allSatisfy { $0 < 0 }, "\(one), \(two), \(apart), \(most): \(corners)")
                    }
                }
            }
        }
    }

    // MARK: Where what shows came from

    /// Each place in it has a color of its own: red across, green down.
    private static func map(_ width: Int, _ height: Int) throws -> CGImage {
        let context = try BrushRaster.context(width: width, height: height, mask: false), bytes = try #require(context.data).assumingMemoryBound(to: UInt8.self)
        for y in 0..<height {
            for x in 0..<width {
                let pixel = bytes + y * context.bytesPerRow + x * 4
                pixel[0] = UInt8((Double(x) + 0.5) / Double(width) * 255); pixel[1] = UInt8((Double(y) + 0.5) / Double(height) * 255)
                pixel[2] = 128; pixel[3] = 255
            }
        }
        return try #require(context.makeImage())
    }

    @Test(arguments: 0..<6) func theWayBackIsWhereThePixelsCameFrom(which: Int) throws {
        let width = 510, height = 340, image = try Self.map(width, height)
        var settings = CameraRawSettings()
        switch which {
        case 0: settings.geometry.rotate = 12; settings.geometry.offsetX = 30
        case 1: settings.geometry.vertical = 70; settings.geometry.horizontal = -40; settings.geometry.offsetY = 50
        case 2: settings.geometry.rotate = 8; settings.geometry.constrainCrop = true
        case 3: settings.optics.distortion = 60
        case 4:
            settings.optics.enableLensProfile = true; settings.optics.profileVignetting = 0
            settings.optics.lens = CameraRawLensProfile(maker: "A", model: "B", name: "C", focal: 24, distortion: [0, -0.12, 0, 0])
        default:
            settings.geometry = Self.guided([Line(middle: CGPoint(x: 0.2, y: 0.5), angle: 96), Line(middle: CGPoint(x: 0.8, y: 0.5), angle: 86)]
                .map { $0.guide(CGSize(width: width, height: height)) })
            settings.geometry.rotate = 4
            settings.optics.distortion = -40
        }
        let made = try BrushRaster.copy(settings.apply(image)), bytes = try #require(made.data).assumingMemoryBound(to: UInt8.self)
        let moves = try CameraRawMoves(settings, of: image)
        var moved = 0
        for y in stride(from: 20, to: height, by: 30) {
            for x in stride(from: 20, to: width, by: 30) {
                let pixel = bytes + y * made.bytesPerRow + x * 4, point = CGPoint(x: Double(x) + 0.5, y: Double(y) + 0.5)
                guard let from = moves.origin(of: point) else { #expect(pixel[3] < 255, "\(which): \(x), \(y)"); continue }
                guard pixel[3] == 255 else { continue }
                let seen = CGPoint(x: (Double(pixel[0]) + 0.5) / 255 * Double(width), y: (Double(pixel[1]) + 0.5) / 255 * Double(height))
                #expect(hypot(from.x - seen.x, from.y - seen.y) < 4, "\(which): \(x), \(y) from \(from), seen \(seen)")
                if hypot(from.x - point.x, from.y - point.y) > 8 { moved += 1 }
            }
        }
        #expect(moved > 10, "\(which): \(moved)")
    }

    private static func session(_ picture: CGImage, selection: CGRect? = nil) throws -> (EditorSession, FilterEdit) {
        let session = EditorSession()
        session.createDocument(width: picture.width, height: picture.height)
        session.insert(ImportedImage(image: picture, thumbnail: picture, name: "Photo"))
        if let selection { session.document?.selection = DocumentSelection(path: CGPath(rect: selection, transform: nil)) }
        session.beginFilter(.cameraRaw)
        return (session, try #require(session.filterEdit))
    }
    private static func settle(_ edit: FilterEdit) async throws {
        for _ in 0..<2000 where edit.previewTask != nil || edit.pending != nil || edit.preparedIsQuick { try await Task.sleep(for: .milliseconds(5)) }
    }

    /// The second line is drawn on the picture the first one has turned, and is kept as it lies in the picture before that.
    @Test func aLineDrawnOnAStraightenedPictureIsThatOfThePicture() throws {
        let size = CGSize(width: 600, height: 400), (session, edit) = try Self.session(Self.map(600, 400))
        let first = Line(middle: CGPoint(x: 0.5, y: 0.5), angle: 8).guide(size), second = Line(middle: CGPoint(x: 0.6, y: 0.5), angle: 97).guide(size)
        func draw(_ start: CGPoint, _ end: CGPoint) {
            edit.drawingCameraRawGeometryGuide = true
            session.beginCameraRawGeometryGuide(at: start)
            session.continueCameraRawGeometryGuide(to: end)
            session.commitCameraRawGeometryGuide()
        }
        draw(CGPoint(x: first.startX * 600, y: first.startY * 400), CGPoint(x: first.endX * 600, y: first.endY * 400))
        let kept = try #require(edit.settings.cameraRaw.geometry.guides.first)
        #expect(abs(kept.startX - first.startX) < 1e-9 && abs(kept.endY - first.endY) < 1e-9, "nothing has moved yet")
        // Where the second one's ends show.
        let warp = CameraRawGeometrySettings.warp(to: edit.settings.cameraRaw.geometry.corners(width: 600, height: 400))
        func shown(_ x: Double, _ y: Double) -> CGPoint {
            let place = warp * SIMD3(x, 1 - y, 1)
            return CGPoint(x: place.x / place.z, y: 400 - place.y / place.z)
        }
        let start = shown(second.startX, second.startY), end = shown(second.endX, second.endY)
        #expect(hypot(start.x - second.startX * 600, start.y - second.startY * 400) > 8)
        draw(start, end)
        let found = try #require(edit.settings.cameraRaw.geometry.guides.last)
        #expect(edit.settings.cameraRaw.geometry.guides.count == 2)
        for (a, b) in [(found.startX, second.startX), (found.startY, second.startY), (found.endX, second.endX), (found.endY, second.endY)] {
            #expect(abs(a - b) < 1e-6, "\(found) for \(second)")
        }
        // With Preview off the picture shows as it was.
        session.updateFilter(edit.settings, preview: false)
        draw(CGPoint(x: 300, y: 100), CGPoint(x: 300, y: 300))
        #expect(edit.settings.cameraRaw.geometry.guides.last?.startX == 0.5)
        session.cancelFilter()
    }

    // MARK: Eyedroppers

    /// Upright stripes 60 pixels wide.
    private static func stripes(_ colors: [(Double, Double, Double)], width: Int = 600, height: Int = 400) throws -> CGImage {
        let context = try BrushRaster.context(width: width, height: height, mask: false)
        for index in 0...(width / 60) {
            let color = colors[index % colors.count]
            context.setFillColor(CGColor(srgbRed: color.0, green: color.1, blue: color.2, alpha: 1))
            context.fill(CGRect(x: index * 60, y: 0, width: 60, height: height))
        }
        return try #require(context.makeImage())
    }

    /// Two uprights and a level line that no one turn of the picture makes quite straight: the best there is, not the nearest.
    @Test func threeLinesFindTheBestTheyCan() throws {
        let lines = [CameraRawGeometryGuide(startX: 0.640, startY: 0.249, endX: 0.654, endY: 0.650),
                     CameraRawGeometryGuide(startX: 0.498, startY: 0.335, endX: 0.503, endY: 0.856),
                     CameraRawGeometryGuide(startX: 0.169, startY: 0.317, endX: 0.370, endY: 0.332)]
        let geometry = Self.guided(lines), warp = CameraRawGeometrySettings.warp(to: geometry.corners(width: 6000, height: 4000))
        for (index, line) in lines.enumerated() {
            let a = warp * SIMD3(line.startX, 1 - line.startY, 1), b = warp * SIMD3(line.endX, 1 - line.endY, 1)
            let across = b.x / b.z - a.x / a.z, up = b.y / b.z - a.y / a.z
            let lean = asin(abs(index == 2 ? up : across) / hypot(across, up)) * 180 / .pi
            #expect(lean < 0.6, "line \(index) leans \(lean)")
        }
    }

    /// Outside the selection the picture shows unmoved.
    @Test func outsideTheSelectionNothingWasMoved() throws {
        let (session, edit) = try Self.session(Self.stripes([(0.7, 0.6, 0.45), (0.45, 0.3, 0.75)]), selection: CGRect(x: 0, y: 0, width: 200, height: 400))
        var moved = edit.settings
        moved.cameraRaw.geometry.rotate = 25
        session.updateFilter(moved, preview: true)
        #expect(session.cameraRawMoves(at: CGPoint(x: 100, y: 150)) != nil)
        #expect(session.cameraRawOrigin(of: CGPoint(x: 400, y: 150)) == CGPoint(x: 400, y: 150))
        session.cancelFilter()
    }

    /// Both eyedroppers go by what shows where they're clicked, also once Geometry or Distortion has moved it.
    @Test(arguments: [false, true]) func theEyedroppersReadWhatShows(geometry: Bool) throws {
        let colors = [(0.7, 0.6, 0.45), (0.45, 0.3, 0.75), (0.4, 0.7, 0.35)], hues = [nil, 260.0, 111.43]
        let (session, edit) = try Self.session(Self.stripes(colors)), plain = edit.settings
        var moved = plain
        if geometry { moved.cameraRaw.geometry.rotate = 25 } else { moved.cameraRaw.optics.distortion = 100 }
        var elsewhere = 0
        for (x, y) in [(100.0, 60.0), (150, 330), (210, 300), (270, 60), (330, 320), (390, 100), (500, 330), (540, 320)] {
            // The stripe, from where the point came from, unless its edge is near.
            guard let from = try CameraRawMoves(moved.cameraRaw, of: edit.previewSource).origin(of: CGPoint(x: x, y: y)), (8...52).contains(from.x.truncatingRemainder(dividingBy: 60)) else { continue }
            let stripe = Int(from.x / 60) % 3, (red, green, blue) = colors[stripe]
            if Int(x / 60) % 3 != stripe { elsewhere += 1 }
            session.updateFilter(moved, preview: true)
            edit.samplesWhiteBalance = true
            session.sampleCameraRawWhiteBalance(at: CGPoint(x: x, y: y))
            let expected = try #require(CameraRawSettings.neutralize(straightRed: red, green: green, blue: blue))
            #expect(abs(edit.settings.cameraRaw.temperature - expected.temperature) < 1.5 && abs(edit.settings.cameraRaw.tint - expected.tint) < 1.5, "\(x), \(y)")

            session.updateFilter(moved, preview: true)
            edit.samplesDefringe = true
            session.sampleCameraRawDefringe(at: CGPoint(x: x, y: y))
            let optics = edit.settings.cameraRaw.optics
            #expect(edit.defringeMissed == (stripe == 0) && (optics.purpleAmount > 0) == (stripe == 1) && (optics.greenAmount > 0) == (stripe == 2), "\(x), \(y)")
            if let hue = hues[stripe] {
                #expect(abs((stripe == 1 ? optics.purpleHueLow : optics.greenHueLow) + 25 - hue) < 1.5, "\(x), \(y): \(optics)")
            }
        }
        #expect(elsewhere > 1, "some places show what was elsewhere")
        session.cancelFilter()
    }

    /// Gray, black, skin and lips are no fringe: nothing changes, and the panel says why until the next click that finds one.
    @Test func defringeRefusesWhatIsNoFringe() throws {
        let colors = [(0.5, 0.5, 0.5), (0.5, 0.49, 0.52), (0.02, 0.0, 0.03), (0.85, 0.65, 0.55), (0.75, 0.4, 0.45), (0.5, 0.35, 0.7)]
        let (session, edit) = try Self.session(Self.stripes(colors, width: 360)), before = edit.settings
        edit.samplesDefringe = true
        for stripe in 0..<5 {
            session.sampleCameraRawDefringe(at: CGPoint(x: stripe * 60 + 30, y: 100))
            #expect(edit.settings == before && edit.defringeMissed && edit.samplesDefringe && session.brushError == nil, "\(colors[stripe])")
        }
        session.sampleCameraRawDefringe(at: CGPoint(x: 330, y: 100))
        #expect(!edit.defringeMissed && edit.settings.cameraRaw.optics.purpleAmount == 50 && edit.settings.cameraRaw.optics.greenAmount == 0)
        session.sampleCameraRawDefringe(at: CGPoint(x: 30, y: 100))
        #expect(edit.defringeMissed)
        edit.samplesDefringe = false
        #expect(!edit.defringeMissed)
        session.cancelFilter()
    }

    /// The Color Mixer's drag moves the families of the color the mixer is given, not of what the mixer itself, Color Grading and
    /// Geometry leave at the place.
    @Test(arguments: [0.0, 25]) func theMixersDragGoesByTheColorItIsGiven(rotate: Double) async throws {
        // Orange and blue, 30° and 220°.
        let (session, edit) = try Self.session(Self.stripes([(0.8, 0.5, 0.2), (0.2, 0.4, 0.8)]))
        var settings = edit.settings
        settings.cameraRaw.geometry.rotate = rotate
        settings.cameraRaw.mixer.hue = [100, 100, 100, 0, 0, -100, -100, 0]
        settings.cameraRaw.grading.global = CameraRawGradeWheel(hue: 130, saturation: 100, luminance: 0)
        session.updateFilter(settings, preview: true)
        try await Self.settle(edit)
        edit.targetsCameraRawMixer = true
        edit.cameraRawMixerTab = .saturation
        var read = 0
        for (x, y) in [(90.0, 200.0), (150, 200), (210, 150), (270, 200), (330, 200), (390, 250), (450, 200), (510, 200)] {
            guard let from = session.cameraRawOrigin(of: CGPoint(x: x, y: y)), (14...46).contains(from.x.truncatingRemainder(dividingBy: 60)) else { continue }
            let hue = Int(from.x / 60) % 2 == 0 ? 30.0 : 220
            session.beginCameraRawDrag(at: CGPoint(x: x, y: y))
            #expect(abs(try #require(edit.cameraRawDrag).hue - hue) < 3, "\(x), \(y): \(edit.cameraRawDrag?.hue ?? -1)")
            session.dragCameraRaw(to: CGPoint(x: x, y: y - 40))
            let given = CameraRawMixerSettings.weights(forHue: hue), moved = edit.settings.cameraRaw.mixer.saturation
            let most = try #require(given.indices.max { given[$0] < given[$1] })
            #expect(moved.indices.max { moved[$0] < moved[$1] } == most, "\(x), \(y): \(moved)")
            edit.cameraRawDrag = nil
            session.updateFilter(settings, preview: true)
            try await Self.settle(edit)
            read += 1
        }
        #expect(read > 2)
        session.cancelFilter()
    }
}
