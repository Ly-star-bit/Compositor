import SwiftUI

struct ImageSizeSheet: View {
    let document: CanvasDocument
    let finish: (ImageSizeOptions?) -> Void
    @State private var width: Double
    @State private var height: Double
    @State private var resolution: Double
    /// The last usable resolution. Print sizes scale from it, so passing through a zero or negative entry
    /// doesn't lose them.
    @State private var lastResolution: Double
    @State private var locked = true
    @State private var resample = true
    @State private var unit = "Pixels"
    @State private var sampling: LayerSampling = .high
    private let units = ["Pixels", "Percent", "Inches", "Centimeters"]

    init(document: CanvasDocument, finish: @escaping (ImageSizeOptions?) -> Void) {
        self.document = document
        self.finish = finish
        _width = State(initialValue: Double(document.width))
        _height = State(initialValue: Double(document.height))
        _resolution = State(initialValue: document.resolution)
        _lastResolution = State(initialValue: document.resolution)
    }

    private var valid: Bool {
        width.isFinite && height.isFinite && resolution.isFinite && (1...9600).contains(resolution)
            && (1...DocumentLimits.maxSideExtent).contains(width.rounded()) && (1...DocumentLimits.maxSideExtent).contains(height.rounded())
            && (!resample || width.rounded() * height.rounded() <= DocumentLimits.maxSurfaceExtent)
    }
    private func display(_ pixels: Double, original: Int) -> Double {
        switch unit {
        case "Percent": return pixels / Double(original) * 100
        case "Inches": return pixels / resolution
        case "Centimeters": return pixels / resolution * 2.54
        default: return pixels
        }
    }
    private func dimension(isWidth: Bool) -> Binding<Double> {
        Binding(get: { display(isWidth ? width : height, original: isWidth ? document.width : document.height) }, set: { value in
            guard value.isFinite, value > 0 else { return }
            if unit == "Inches" || unit == "Centimeters", !(resolution.isFinite && resolution > 0) { return }
            if !resample {
                resolution = (isWidth ? width : height) / value * (unit == "Centimeters" ? 2.54 : 1)
                return
            }
            let pixels: Double
            switch unit {
            case "Percent": pixels = value / 100 * Double(isWidth ? document.width : document.height)
            case "Inches": pixels = value * resolution
            case "Centimeters": pixels = value / 2.54 * resolution
            default: pixels = value
            }
            if isWidth {
                if locked { height = pixels * height / width }
                width = pixels
            } else {
                if locked { width = pixels * width / height }
                height = pixels
            }
        })
    }

    private var canScrubDimensions: Bool {
        (unit != "Inches" && unit != "Centimeters") || (resolution.isFinite && resolution > 0)
    }

    /// Up or Down in a side's field, kept within what dragging its label reaches.
    private func stepDimension(isWidth: Bool, to value: Double) {
        guard canScrubDimensions else { return }
        let range = scrubRange(isWidth: isWidth)
        dimension(isWidth: isWidth).wrappedValue = min(range.upperBound, max(range.lowerBound, value))
    }

    private func scrubRange(isWidth: Bool) -> ClosedRange<Double> {
        guard canScrubDimensions else { return 0...0 }
        let pixels = isWidth ? width : height
        let other = isWidth ? height : width
        let original = Double(isWidth ? document.width : document.height)
        if !resample {
            let multiplier = unit == "Centimeters" ? 2.54 : 1.0
            return pixels * multiplier / 9600...pixels * multiplier
        }
        let pixelRange = Self.scrubPixelRange(pixels: pixels, other: other, locked: locked)
        func displayed(_ count: Double) -> Double {
            switch unit {
            case "Percent": return count / original * 100
            case "Inches": return count / resolution
            case "Centimeters": return count / resolution * 2.54
            default: return count
            }
        }
        return displayed(pixelRange.lowerBound)...displayed(pixelRange.upperBound)
    }

    static func scrubPixelRange(pixels: Double, other: Double, locked: Bool) -> ClosedRange<Double> {
        let minimum = locked ? max(1, pixels / other) : 1.0
        let sideLimit = Double(DocumentLimits.maxSide)
        let surfaceLimit = Double(DocumentLimits.maxSurfacePixels)
        let dimensionLimit = locked ? min(sideLimit, sideLimit * pixels / other) : sideLimit
        let areaLimit = locked ? sqrt(surfaceLimit * pixels / other) : surfaceLimit / other
        return minimum...max(minimum, min(dimensionLimit, areaLimit))
    }

    private func scrubSensitivity(isWidth: Bool) -> Double {
        guard canScrubDimensions else { return 0 }
        if !resample { return unit == "Centimeters" ? 0.0254 : 0.01 }
        switch unit {
        case "Percent": return 100 / Double(isWidth ? document.width : document.height)
        case "Inches": return 1 / resolution
        case "Centimeters": return 2.54 / resolution
        default: return 1
        }
    }

    var body: some View { sheet.roundedControls().panelSurface().toggleStyle(.checkbox) }
    @ViewBuilder private var sheet: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Image Size").font(PanelText.heading)
                Text("Current: \(document.width) × \(document.height) pixels").noteStyle()
            }
            HStack(spacing: 10) {
                Text("Units").rowLabel(.body).frame(width: 75, alignment: .leading)
                Picker("Units", selection: $unit) {
                    ForEach(units.filter { resample || ($0 != "Pixels" && $0 != "Percent") }, id: \.self) { Text($0.localized) }
                }.labelsHidden().fixedSize()
            }
            HStack(spacing: 10) {
                Text("Width").rowLabel(.body).frame(width: 75, alignment: .leading)
                    .scrubbable(sensitivity: scrubSensitivity(isWidth: true),
                                value: dimension(isWidth: true), range: scrubRange(isWidth: true), step: 1)
                    .disabled(!canScrubDimensions)
                TextField("Width", value: dimension(isWidth: true), format: SizeFormat())
                    .frame(width: 140).unitSuffix(CanvasUnit(rawValue: unit)?.short ?? "")
                    .arrowSteps(value: { dimension(isWidth: true).wrappedValue }, change: { stepDimension(isWidth: true, to: $0) })
            }
            HStack(spacing: 10) {
                Text("Height").rowLabel(.body).frame(width: 75, alignment: .leading)
                    .scrubbable(sensitivity: scrubSensitivity(isWidth: false),
                                value: dimension(isWidth: false), range: scrubRange(isWidth: false), step: 1)
                    .disabled(!canScrubDimensions)
                TextField("Height", value: dimension(isWidth: false), format: SizeFormat())
                    .frame(width: 140).unitSuffix(CanvasUnit(rawValue: unit)?.short ?? "")
                    .arrowSteps(value: { dimension(isWidth: false).wrappedValue }, change: { stepDimension(isWidth: false, to: $0) })
            }
            Toggle("Lock aspect ratio", isOn: $locked).disabled(!resample).padding(.leading, 85)
            HStack(spacing: 10) {
                Text("Resolution").rowLabel(.body).frame(width: 75, alignment: .leading)
                    .scrubbable(sensitivity: 1, value: $resolution, range: 1...9600, step: 1)
                TextField("Resolution", value: $resolution, format: SizeFormat())
                    .frame(width: 140).unitSuffix("pixels/inch".localized)
                    .arrowSteps(value: { resolution }, change: { resolution = min(9600, max(1, $0)) })
                    .onChange(of: resolution) { _, new in
                        guard new.isFinite, new > 0 else { return }
                        if resample, unit == "Inches" || unit == "Centimeters" {
                            width *= new / lastResolution
                            height *= new / lastResolution
                        }
                        lastResolution = new
                    }
            }
            Toggle("Resample", isOn: $resample).padding(.leading, 85).onChange(of: resample) { _, enabled in
                if !enabled {
                    width = Double(document.width)
                    height = Double(document.height)
                    locked = true
                    if unit == "Pixels" || unit == "Percent" { unit = "Inches" }
                }
            }
            if resample {
                HStack(spacing: 10) {
                    Text("Sampling").rowLabel(.body).frame(width: 75, alignment: .leading)
                    Picker("Sampling", selection: $sampling) {
                        ForEach(LayerSampling.allCases, id: \.self) { Text($0.rawValue.localized).tag($0) }
                    }.labelsHidden().fixedSize()
                }
                Text("Resizes layer pixels and applies existing transforms. Undo restores the originals.").noteStyle()
            } else {
                Text("Only print dimensions and resolution change. Pixels stay unchanged.").noteStyle()
            }
            Text(valid ? "Result: \(Int(width.rounded())) × \(Int(height.rounded())) pixels" : "Use 1–\(DocumentLimits.maxSide.formatted()) pixels per side, up to \(DocumentLimits.maxSurfaceMegapixels) megapixels, and 1–9,600 pixels/inch.")
                .font(PanelText.note).foregroundStyle(valid ? CompositorAppearance.secondaryText : .orange).fixedSize(horizontal: false, vertical: true)
            PanelFooter {
                Button { finish(nil) } label: { Text("Cancel").footerTitle() }.configuredNativeShortcut(.escape)
                Button {
                    guard valid else { return }
                    finish(ImageSizeOptions(width: Int(width.rounded()), height: Int(height.rounded()),
                        resolution: resolution, sampling: sampling))
                } label: { Text("Resize").footerTitle() }.configuredNativeShortcut(.return).buttonStyle(.borderedProminent)
                    .disabled(!valid)
            }
        }.textFieldStyle(.compositor).padding(24).frame(width: 380)
    }
}
