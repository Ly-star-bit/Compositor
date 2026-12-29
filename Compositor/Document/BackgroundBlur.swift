import Combine
import CoreGraphics
import CoreImage
import Foundation

/// Portrait background blur: what's behind the person out of focus, as a wide lens leaves it. A copy of the photo
/// blurred with nothing of the person in the blur, behind a mask that shows it on the background — more of it the
/// farther a thing lies from the person, when its depth is known.
nonisolated enum BackgroundBlur {
    /// The blur's sigma in pixels for `amount` (0–100) on a photo `width` × `height`: at 100, a fiftieth of its long side.
    static func sigma(amount: Double, width: Int, height: Int) -> Double {
        max(0.5, min(100, max(0, amount)) / 100 * Double(max(width, height)) * 0.02)
    }

    /// `image` blurred by `sigma`, each pixel the average of the background round it alone: `background` (a gray mask,
    /// white where the background is, any size) weighs every pixel going into the blur, so the person's colors don't
    /// spread out over what is behind them as a halo. Deep inside the person, where no background is in reach, it is
    /// the plain blur. `sixteenBit` renders 16 bits a channel.
    static func blurred(_ image: CGImage, background: CGImage, sigma: Double, sixteenBit: Bool) throws -> CGImage {
        let photo = CIImage(cgImage: image)
        let extent = photo.extent
        var mask = CIImage(cgImage: background)
        if mask.extent.size != extent.size {
            mask = mask.samplingLinear().transformed(by: CGAffineTransform(scaleX: extent.width / mask.extent.width,
                                                                           y: extent.height / mask.extent.height))
        }
        // The photo with the background's weight as its alpha: blurring that (colors premultiplied) sums color × weight
        // and weight alike, and dividing one by the other is the weighted average.
        let weighted = photo.applyingFilter("CIBlendWithMask", parameters: [
            kCIInputBackgroundImageKey: CIImage(color: .clear).cropped(to: extent), kCIInputMaskImageKey: mask])
        let spread = weighted.clampedToExtent().applyingGaussianBlur(sigma: sigma).cropped(to: extent)
        let average = spread.unpremultiplyingAlpha().settingAlphaOne(in: extent)
        // How much background was in reach, as a mask: under a tenth, the average is of too little to trust.
        let reach = spread.applyingFilter("CIColorMatrix", parameters: [
            "inputRVector": CIVector(x: 0, y: 0, z: 0, w: 10), "inputGVector": CIVector(x: 0, y: 0, z: 0, w: 10),
            "inputBVector": CIVector(x: 0, y: 0, z: 0, w: 10), "inputAVector": CIVector(x: 0, y: 0, z: 0, w: 0),
            "inputBiasVector": CIVector(x: 0, y: 0, z: 0, w: 1)]).applyingFilter("CIColorClamp")
        let plain = photo.clampedToExtent().applyingGaussianBlur(sigma: sigma).cropped(to: extent)
        let result = average.applyingFilter("CIBlendWithMask", parameters: [kCIInputBackgroundImageKey: plain, kCIInputMaskImageKey: reach])
        return sixteenBit ? try DeepLayer.render(result, width: image.width, height: image.height)
                          : try PixelAdjust.render(result, width: image.width, height: image.height, isMask: false)
    }

    /// Where the blur shows, and how much: everything but `person`, and with `depth` (1 near, 0 far) less of it the nearer
    /// a thing lies to the person's own distance — the ground at their feet stays sharp, the far wall goes soft — rising
    /// to all of it a quarter of the scene's depth away. Without depth, all of the background alike.
    static func mask(person: MaskPlane, depth: DepthMap?) -> MaskPlane {
        var result = MaskPlane(width: person.width, height: person.height)
        var grade: [Float]?
        if let depth, depth.width > 1, depth.height > 1, let low = depth.values.min(), let high = depth.values.max(), high - low > 1e-4 {
            // The person's distance: the middle of the depths under their mask.
            var own: [Float] = []
            for y in stride(from: 0, to: depth.height, by: 2) {
                for x in stride(from: 0, to: depth.width, by: 2) {
                    let px = min(person.width - 1, x * person.width / depth.width), py = min(person.height - 1, y * person.height / depth.height)
                    if person.data[py * person.width + px] > 200 { own.append(depth.values[y * depth.width + x]) }
                }
            }
            if own.count >= 8 {
                own.sort()
                let subject = (own[(own.count - 1) / 2] + own[own.count / 2]) / 2, range = high - low
                grade = depth.values.map { value in
                    let apart = abs(value - subject) / range
                    let t = min(1, max(0, (apart - 0.04) / 0.21))
                    return t * t * (3 - 2 * t)
                }
            }
        }
        for y in 0..<person.height {
            for x in 0..<person.width {
                let i = y * person.width + x
                var amount = Float(255 - person.data[i])
                if let grade, let depth {
                    // Read between the depth map's samples: it is far smaller than the mask.
                    let stepX: Float = Float(depth.width) / Float(person.width), stepY: Float = Float(depth.height) / Float(person.height)
                    let fx: Float = (Float(x) + 0.5) * stepX - 0.5
                    let fy: Float = (Float(y) + 0.5) * stepY - 0.5
                    let x0: Int = min(depth.width - 1, max(0, Int(floor(fx))))
                    let y0: Int = min(depth.height - 1, max(0, Int(floor(fy))))
                    let x1: Int = min(depth.width - 1, x0 + 1), y1: Int = min(depth.height - 1, y0 + 1)
                    let tx: Float = min(1, max(0, fx - Float(x0))), ty: Float = min(1, max(0, fy - Float(y0)))
                    let top: Float = grade[y0 * depth.width + x0] * (1 - tx) + grade[y0 * depth.width + x1] * tx
                    let bottom: Float = grade[y1 * depth.width + x0] * (1 - tx) + grade[y1 * depth.width + x1] * tx
                    amount *= top * (1 - ty) + bottom * ty
                }
                result.data[i] = UInt8(min(255, max(0, amount.rounded())))
            }
        }
        return result
    }
}

extension EditorSession {
    /// The layer Background Blur made for the photo, if the project has one.
    var backgroundBlurLayer: ImageLayer? {
        retouchLayer(marked: PortraitRetouchNames.backgroundBlurMark) { !$0.isGroup }
    }

    var hasBackgroundBlur: Bool { backgroundBlurLayer != nil }

    /// Blurs what's behind the person: a blurred copy of the photo above it and its retouch, behind a mask of the
    /// background, one undo step. `amount` is 0–100. `usesDepth` grades the mask by distance when the depth model is on
    /// hand or can be fetched; without it the whole background blurs alike. Run again, it replaces the blur — or, with
    /// `rebuild` false, only its pixels, leaving its mask as it was painted. `findPerson` finds the people's mask in the
    /// photo's pixels, once for as long as they are the same.
    @discardableResult
    func buildBackgroundBlur(amount: Double, usesDepth: Bool = true, rebuild: Bool = true,
                             findPerson: @escaping @Sendable (CGImage) throws -> CGImage? = { try PortraitLookMasks.person(in: $0) }) async -> Bool {
        guard canBuildPortraitRetouch, let document else {
            brushError = String(localized: "Finish what’s in progress, and open a photo, then try again.")
            return false
        }
        commitTransform()
        guard let photo = retouchPhotoLayer.map(pixelEditingLayer(for:)), let image = photo.asset?.image, let source = healedPhoto(photo) else {
            brushError = String(localized: "Background Blur works from the photo’s layer. Select it and try again.")
            return false
        }
        isProjectBusy = true
        brushError = nil
        let hasDepth = usesDepth ? await DepthModel.prepare() : false
        // With only its pixels to renew, the mask it has stays, and none is worked out.
        let known = BackgroundPersonMemory.shared.person(in: source), wantsMask = rebuild || backgroundBlurLayer == nil
        let sigma = BackgroundBlur.sigma(amount: amount, width: image.width, height: image.height)
        let made: Result<(pixels: CGImage, mask: MaskPlane?, person: MaskPlane)?, Error> = await Task.detached(priority: .userInitiated) {
            Result {
                let (image, deep) = try source.pixels()
                // The mask at a working size: it is soft, and stretched over the photo loses nothing.
                let factor = min(1, 2048 / CGFloat(max(image.width, image.height)))
                let width = max(1, Int((CGFloat(image.width) * factor).rounded())), height = max(1, Int((CGFloat(image.height) * factor).rounded()))
                guard let plane = try known ?? findPerson(image).map({ try FaceMasks.plane(of: $0, width: width, height: height) }) else { return nil }
                let mask = !wantsMask ? nil : BackgroundBlur.mask(person: plane, depth: hasDepth ? DepthModel.depth(for: image) : nil)
                // Only what's wholly background weighs in the blur: the person's soft edge would tint it.
                let background = try plane.scaled(by: 1.6).inverted().image(width: width, height: height)
                return (try BackgroundBlur.blurred(deep ?? image, background: background, sigma: sigma, sixteenBit: deep != nil), mask, plane)
            }
        }.value
        isProjectBusy = false
        let result: (pixels: CGImage, mask: MaskPlane?, person: MaskPlane)
        switch made {
        case .failure(let error): brushError = error.localizedDescription; return false
        case .success(nil):
            brushError = String(localized: "No person found in the photo. Background Blur needs someone to keep sharp.")
            return false
        case .success(let value?): result = value
        }
        BackgroundPersonMemory.shared.remember(result.person, in: source)
        guard canEditLayers, let current = self.document, current.id == document.id, isStill(source, photo), result.mask != nil || backgroundBlurLayer != nil else {
            brushError = String(localized: "The photo changed while the background was being blurred. Try again.")
            return false
        }
        do {
            let names = PortraitRetouchNames.self
            // Its settings are in its name, for the panel to show when the project is opened again.
            let name = names.backgroundBlur(BackgroundBlurSettings(amount: amount, usesDepth: hasDepth)), made: UUID
            let asset = result.pixels.bitsPerComponent > 8 ? try DeepLayer.asset(result.pixels, name: name)
                : ImportedImage(image: result.pixels, thumbnail: try PixelAdjust.thumbnail(of: result.pixels), name: name)
            var layers = current.layers
            if !rebuild, let existing = backgroundBlurLayer, let index = layers.firstIndex(where: { $0.id == existing.id }) {
                layers[index] = Self.settled(existing, on: photo, madeUnlinked: true)
                layers[index].asset = asset
                // One the person named keeps their name. The mask is the one it had, and so is how it goes by distance.
                if let said = names.blurSettings(of: existing.name) {
                    layers[index].name = names.backgroundBlur(BackgroundBlurSettings(amount: amount, usesDepth: said.usesDepth))
                } else if existing.name == names.backgroundBlur { layers[index].name = name }
                made = existing.id
            } else if let mask = result.mask {
                // The photo's last blur goes; one on the other side of a stamp is another photo's, and stays.
                let old = layers.filter { !$0.isGroup && $0.name.hasPrefix(names.backgroundBlurMark) && $0.parentID == photo.parentID
                    && Self.retouch($0, isOf: photo, in: layers) }.map(\.id)
                layers = Self.taking(Set(old), outOf: layers)
                let maskImage = try mask.image(width: mask.width, height: mask.height)
                var layer = ImageLayer(id: UUID(), asset: asset, name: name, isVisible: true, transform: photo.transform,
                                       opacity: 1, blendMode: .normal,
                                       mask: LayerMask(asset: try LayerMask.asset(from: maskImage)))
                layer.parentID = photo.parentID
                // Over the photo and over what retouches it (the blur is of the photo, and only shows on the background),
                // under the looks, which color the whole picture.
                let index = Self.retouchInsertionIndex(in: layers, photo: photo, above: [names.frequencyMark, names.autoMark, names.makeupMark], on: source)
                layers.insert(layer, at: index)
                made = layer.id
            } else { throw ProjectError.invalid }
            guard (try? LayerHierarchy.validate(layers.map(\.hierarchyRecord))) != nil, layers.count <= 10_000 else { throw ProjectError.invalid }
            finishOpacityEdit()
            beginEdit(String(localized: "Background Blur"))
            installRetouch(layers, selecting: photo.id)
            endEdit()
            BackgroundBlurReport.shared.usedDepth = hasDepth
            RetouchSettingsMemory.shared.remember(BackgroundBlurSettings(amount: amount, usesDepth: usesDepth), for: made)
            return true
        } catch { brushError = error.localizedDescription; return false }
    }

    /// The Brush on the blur's mask, to paint where it shows: white adds blur, black (X) keeps sharp.
    func paintBackgroundBlur() {
        guard canEditLayers, let layer = backgroundBlurLayer else { return }
        setUpRetouchBrush(on: layer.id, mask: true)
    }

    /// Takes the background blur away.
    func removeBackgroundBlur() {
        guard canEditLayers, let layer = backgroundBlurLayer, let document else { return }
        BackgroundPersonMemory.shared.forget()
        let photo = retouchPhotoLayer?.id
        beginEdit(String(localized: "Remove Background Blur"))
        installRetouch(Self.taking([layer.id], outOf: document.layers), selecting: photo)
        endEdit()
    }
}

/// Where the people are in the photo last blurred, so another strength doesn't look for them again: one photo's, small (at the
/// mask's working size), until another's takes its place or the blur is taken away.
@MainActor final class BackgroundPersonMemory {
    static let shared = BackgroundPersonMemory()
    private var last: (source: RetouchSource, person: MaskPlane)?

    func person(in photo: HealedPhoto) -> MaskPlane? {
        guard let last, last.source.isSame(as: RetouchSource(photo)) else { return nil }
        return last.person
    }
    func remember(_ person: MaskPlane, in photo: HealedPhoto) { last = (RetouchSource(photo), person) }
    func forget() { last = nil }
}

/// What the last Background Blur went by, for the panel to say.
@MainActor final class BackgroundBlurReport: ObservableObject {
    static let shared = BackgroundBlurReport()
    /// Whether the last blur was graded by depth; nil before any.
    @Published var usedDepth: Bool?
}
