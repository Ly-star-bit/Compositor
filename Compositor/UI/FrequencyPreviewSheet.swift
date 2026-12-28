import Combine
import SwiftUI

extension EditorSession {
    var canPreviewFrequencies: Bool { canBuildPortraitRetouch && effectsEditing == nil && retouchPhotoLayer?.asset?.image != nil }

    /// Retouch › Frequency Separation, and the portrait panel's Preview: the low and high layers seen on the photo's largest face
    /// before they are made, for the radius that parts them.
    func beginFrequencyPreview(auto: Bool = true, radius: Double = 5, chosen: @escaping (Double, Bool) -> Void = { _, _ in },
                               made: @escaping () -> Void = {}) {
        guard canPreviewFrequencies else { sayPanelIsOpen(); return }
        // Said now, rather than once a radius has been chosen.
        if retouchLayer(marked: PortraitRetouchNames.frequencyMark) != nil {
            say(String(localized: "What’s chosen here is in the project already."))
            return
        }
        if let photo = retouchPhotoLayer, photo.opacity < 1 || photo.blendMode != .normal || photo.mask?.isEnabled == true {
            brushError = String(localized: "Frequency separation needs the photo’s layer at 100% opacity in Normal, with no mask turned on. Turn its mask off or merge it first.")
            return
        }
        let model = FrequencyPreviewModel(session: self, auto: auto, radius: radius)
        model.chosen = chosen
        model.made = made
        beginPanelEdit(.frequency(model))
    }

    /// Makes only these two layers, at the radius chosen.
    func commitFrequencyPreview() async {
        guard case .frequency(let model) = panelEdit, model.low != nil, model.high != nil else { return }
        finishPanelEdit()
        // The photo in the preview, whichever layer has been clicked since.
        if let id = model.photoID, retouchPhotoLayer?.id != id, document?.layers.contains(where: { $0.id == id }) == true { selectLayer(id) }
        model.chosen(model.radius, !model.isManual)
        var options = PortraitRetouchOptions()
        options.frequencySeparation = true
        options.skinSmoothing = false
        options.neutralGray = false
        options.dualCurves = false
        options.inspection = false
        options.frequencyRadius = model.isManual ? model.radius : nil
        await buildPortraitRetouch(options)
        if brushError == nil { model.made() }
    }
}

/// Frequency Separation's radius with a live preview: the photo's low and high layers on a small crop around the largest
/// face (or the middle), worked out again as the radius moves, before the two layers are made.
@MainActor final class FrequencyPreviewModel: ObservableObject, Identifiable {
    let id = UUID()
    @Published private(set) var radius: Double
    @Published private(set) var low: CGImage?
    @Published private(set) var high: CGImage?
    @Published private(set) var autoRadius: Double?
    @Published private(set) var isManual: Bool
    @Published private(set) var isPreparing = true
    @Published private(set) var error: String?
    let range: ClosedRange<Double> = 0.5...200
    let photoID: UUID?
    private var previewSource: CGImage?
    private var renderTask: Task<Void, Never>?
    private var previewToken = 0
    /// Told the radius the layers are to be made with, and whether it's Auto's.
    var chosen: (Double, Bool) -> Void = { _, _ in }
    /// Told when they are made.
    var made: () -> Void = {}

    init(session: EditorSession, auto: Bool, radius: Double) {
        let photo = session.retouchPhotoLayer, image = photo?.asset?.image
        photoID = photo?.id
        let width = image?.width ?? 1, height = image?.height ?? 1
        let start = auto ? PortraitPixels.frequencyRadius(faceWidth: nil, width: width, height: height) : radius
        self.radius = min(200, max(0.5, start))
        self.isManual = !auto
        guard let image else {
            isPreparing = false
            error = String(localized: "Frequency separation and skin smoothing work from a layer with pixels. Select the photo’s layer and try again.")
            return
        }
        previewSource = image.cropping(to: Self.crop(width: image.width, height: image.height, around: nil))
        Task { [weak self] in await self?.prepareFace(image) }
        render()
    }

    /// Looks for the largest face so the preview can show it, and gives Auto its radius from that face.
    private func prepareFace(_ image: CGImage) async {
        let width = image.width, height = image.height
        let found: (face: CGRect?, width: CGFloat?) = await Task.detached(priority: .userInitiated) {
            let factor = min(1, 1024 / CGFloat(max(width, height)))
            let small = (factor < 1 ? (try? PortraitPixels.scaled(image, by: factor)) : image) ?? image
            let face = PortraitPixels.faces(in: small).first.map {
                CGRect(x: $0.minX / factor, y: $0.minY / factor, width: $0.width / factor, height: $0.height / factor)
            }
            return (face, face.map(\.width))
        }.value
        guard !Task.isCancelled else { return }
        let auto = PortraitPixels.frequencyRadius(faceWidth: found.width, width: width, height: height)
        autoRadius = auto
        if !isManual {
            radius = auto
            render()
        }
        if let face = found.face, let cropped = image.cropping(to: Self.crop(width: width, height: height, around: face)) {
            previewSource = cropped
            render()
        }
        isPreparing = false
    }

    func changeRadius(to value: Double) {
        let clamped = min(range.upperBound, max(range.lowerBound, value))
        // The field gives back the number it shows, to one place, once it is only clicked in: that chooses nothing.
        guard abs(clamped - radius) >= 0.05 else { return }
        isManual = true
        radius = clamped
        render()
    }

    /// Auto off, at the radius it found.
    func keepRadius() { isManual = true }

    func resetToAuto() {
        guard let autoRadius else { return }
        isManual = false
        radius = autoRadius
        render()
    }

    /// Works out the two previews off the main thread; a drag's earlier renders are dropped when newer ones arrive.
    private func render() {
        renderTask?.cancel()
        guard let image = previewSource else { return }
        let radius = self.radius
        previewToken += 1
        let token = previewToken
        renderTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(25))
            guard !Task.isCancelled else { return }
            let rendered = await Task.detached(priority: .userInitiated) {
                Result { try PortraitPixels.frequencySeparation(image, deep: nil, radius: radius) }
            }.value
            guard !Task.isCancelled, let self, self.previewToken == token else { return }
            switch rendered {
            case .success(let pair):
                low = pair.low
                high = pair.high
                error = nil
            case .failure(let failure):
                error = failure.localizedDescription
            }
        }
    }

    /// A crop about the largest face, at the photo's own pixels, no bigger than 480 by 320.
    private nonisolated static func crop(width: Int, height: Int, around face: CGRect?) -> CGRect {
        let cropWidth = min(width, 480), cropHeight = min(height, max(1, cropWidth * 2 / 3))
        let center = face.map { CGPoint(x: $0.midX, y: $0.midY) } ?? CGPoint(x: CGFloat(width) / 2, y: CGFloat(height) / 2)
        let x = min(max(0, (center.x - CGFloat(cropWidth) / 2).rounded()), CGFloat(width - cropWidth))
        let y = min(max(0, (center.y - CGFloat(cropHeight) / 2).rounded()), CGFloat(height - cropHeight))
        return CGRect(x: x, y: y, width: CGFloat(cropWidth), height: CGFloat(cropHeight))
    }
}

/// Frequency Separation's panel: the low and high layers on a crop of the photo, following the radius, and the button that
/// makes them.
struct FrequencyPreviewSheet: View {
    let session: EditorSession
    @ObservedObject var model: FrequencyPreviewModel

    var body: some View {
        let radius = Binding(get: { model.radius }, set: { model.changeRadius(to: $0) })
        PanelRows {
            HStack(alignment: .top, spacing: 8) {
                picture("Low Frequency", detail: "Tone and color", image: model.low)
                picture("High Frequency", detail: "Texture (Linear Light)", image: model.high)
            }
            HStack(spacing: 10) {
                Text("Radius").panelRowName().scrubbable(sensitivity: 0.1, value: radius, range: model.range)
                AppSlider(value: radius, in: model.range, step: 0.5, reset: model.autoRadius).accessibilityLabel("Radius")
                TextField("Radius", value: radius, format: .number.precision(.fractionLength(0...1))).sliderField("px")
                    .arrowSteps(value: { model.radius }, change: { model.changeRadius(to: $0) })
            }
            .rowGap()
            Toggle("Auto", isOn: Binding(get: { !model.isManual }, set: { $0 ? model.resetToAuto() : model.keepRadius() }))
                .disabled(model.autoRadius == nil).panelRowInset()
                .help("Use the radius for the largest face (a 200th of its width)")
            if let error = model.error {
                Text(error).font(PanelText.note).foregroundStyle(CompositorAppearance.warning).fixedSize(horizontal: false, vertical: true)
            }
            PanelFooter {
                if model.isPreparing {
                    ProgressView().controlSize(.small).help("Preparing preview…").accessibilityLabel("Preparing preview…")
                }
            } buttons: {
                Button { session.cancelPanelEdit() } label: { Text("Cancel").footerTitle() }.configuredNativeShortcut(.escape)
                Button("Create Layers") { Task { await session.commitFrequencyPreview() } }
                    .configuredNativeShortcut(.return).buttonStyle(.studioPrimary).disabled(model.low == nil || model.high == nil)
            }
            .rowGap()
        }
        .panelFrame(width: 380).fixedSize(horizontal: false, vertical: true)
    }

    private func picture(_ title: LocalizedStringKey, detail: LocalizedStringKey, image: CGImage?) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            // The crop's own shape, whatever the panel's width.
            Studio.well.aspectRatio(1.5, contentMode: .fit)
                .overlay { if let image { Image(decorative: image, scale: 1).resizable().interpolation(.medium).scaledToFill() } }
                .clipShape(RoundedRectangle(cornerRadius: PanelCorner.small, style: .continuous))
                .padding(.bottom, 3)
            Text(title).font(PanelText.row.weight(.medium))
            Text(detail).noteStyle()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}
