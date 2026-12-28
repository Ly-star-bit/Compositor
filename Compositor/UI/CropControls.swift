import SwiftUI

/// The Crop tool's header. A view of its own because dragging the crop frame changes `cropRect` on
/// every mouse move: read here, only this bar re-renders, not the whole editor and its Layers panel.
struct CropControls: View {
    @Bindable var session: EditorSession
    @State private var showsCustomRatio = false
    @State private var customRatio = "4:5"
    private let ratioGroups = [["Free", "Canvas", "Output Size", "Perspective"], ["1:1"], ["5:4", "4:3", "3:2", "16:9", "2.39:1"], ["4:5", "3:4", "2:3", "9:16"]]
    private var ratios: [String] { ratioGroups.flatMap { $0 } }

    var body: some View {
        StudioOptionsBar("Crop", session: session) { options } buttons: {
            HStack(spacing: 8) {
                Button("Cancel") { session.cancelCrop() }
                Button("Apply Crop") { Task { await session.commitCrop() } }.buttonStyle(.studioPrimary)
            }.padding(.leading, StudioOption.gap).disabled(session.cropRect == nil)
        }.toolHeaderBar().releasesFocusOnCommit(session).disabled(session.showsBusy || !session.hasDocument)
    }

    @StudioOptions var options: [StudioOption] {
        StudioOption("ratio", rank: FittingRow.always, naming: .before, flexes: false) { Text("Ratio") } content: { ratioPicker }
        if session.cropPerspective {
            StudioOption("perspectiveSize", "Size", rank: 90) {
                if let corners = session.cropCorners, let size = PerspectiveCrop.size(of: corners) {
                    Text(verbatim: "\(Int(size.width)) × \(Int(size.height)) px").monospacedDigit()
                } else if let rect = session.cropRect {
                    Text(verbatim: "\(Int(rect.width)) × \(Int(rect.height)) px").monospacedDigit()
                }
            }
        } else {
            StudioOption("size", "Size", rank: 90, flexes: true) { if sizesOutput { outputSize } else { frameSize } }
            StudioOption("straighten", "Angle", rank: 80, flexes: true) { straighten }
            if sizesOutput {
                StudioOption("frame", rank: 70) {
                    if let rect = session.visibleCropRect {
                        Text("Frame \(String(Int(rect.width))) × \(String(Int(rect.height))) px").foregroundStyle(CompositorAppearance.secondaryText).monospacedDigit()
                    }
                }
            }
        }
    }

    private var sizesOutput: Bool { session.cropRatioChoice == "Output Size" }

    /// The frame in pixels, following a drag and typed into.
    private var frameSize: some View {
        let size = session.visibleCropRect?.size ?? .zero
        return HStack(spacing: 4) {
            field("W", value: size.width) { session.resizeCrop(width: $0) }
                .help("The frame’s width. It changes about its middle, and the height follows while a ratio is chosen.")
            field("H", value: size.height) { session.resizeCrop(height: $0) }
                .help("The frame’s height. It changes about its middle, and the width follows while a ratio is chosen.")
        }
    }
    /// The pixels the crop comes out at, whatever the frame takes in.
    private var outputSize: some View {
        let size = session.cropOutput ?? .zero
        return HStack(spacing: 4) {
            field("W", value: size.width) { session.setCropOutput(width: $0) }
            field("H", value: size.height) { session.setCropOutput(height: $0) }
        }
        .help("The size the picture comes out at: it’s cropped to this ratio, then resampled to exactly these pixels")
    }
    private var straighten: some View {
        HStack(spacing: 8) {
            Button("Straighten") { session.cropStraightens.toggle() }.buttonStyle(StudioButtonStyle(on: session.cropStraightens)).fixedSize()
                .accessibilityAddTraits(session.cropStraightens ? .isSelected : [])
                .help("Drag along something in the picture that should be level or upright, such as the horizon or a wall, and the picture is turned to make it so")
            TransformValueField(label: "°", symbol: "angle", suffix: "°", width: TransformInspector.angleField, value: session.cropAngle, range: CGFloat(CropTurn.range.lowerBound)...CGFloat(CropTurn.range.upperBound), step: 0.1,
                                finish: {}, returned: releaseFocus) { session.turnCrop(to: $0) }
                .help("How far the picture is turned, clockwise. The frame is kept free of empty corners.")
        }
    }
    private func field(_ label: String, value: CGFloat, change: @escaping (CGFloat) -> Void) -> some View {
        TransformValueField(label: label, suffix: "px", width: 48, ideal: 56, value: value, range: 1...DocumentLimits.maxSideExtent,
                            finish: {}, returned: releaseFocus, change: change)
    }
    private func releaseFocus() { session.canvasFocusRequest += 1 }

    private var ratioPicker: some View {
        StudioBarMenu(title: "Ratio", shows: session.cropRatioChoice.localized, selection: ratioSelection) {
            // Grouped by shape: general choices, square, wide, tall.
            ForEach(ratioGroups.indices, id: \.self) { index in
                if index > 0 { Divider() }
                ForEach(ratioGroups[index], id: \.self) { Text($0.localized) }
            }
            if !ratios.contains(session.cropRatioChoice) {
                Text(session.cropRatioChoice).tag(session.cropRatioChoice)
            }
            Divider()
            Text("Custom…").tag("Custom")
        }
            .popover(isPresented: $showsCustomRatio) {
                VStack(alignment: .leading, spacing: 12) {
                    Text("Custom ratio").font(PanelText.heading)
                    TextField("Width:Height", text: $customRatio)
                        .textFieldStyle(.compositor)
                        .onSubmit { applyCustomRatio() }
                    Text("Width:height, such as 4:5 or 3:2")
                        .noteStyle()
                    if CropGeometry.ratio(customRatio) == nil {
                        Text("Enter a positive ratio within the document size limits.")
                            .font(PanelText.note).foregroundStyle(CompositorAppearance.warning)
                    }
                    HStack(spacing: 8) {
                        Spacer()
                        Button("Cancel") { showsCustomRatio = false }
                        Button("Apply") { applyCustomRatio() }.buttonStyle(.studioPrimary)
                            .disabled(CropGeometry.ratio(customRatio) == nil)
                    }
                }.padding(16).frame(width: 280)
            }
    }

    private var ratioSelection: Binding<String> {
        Binding(get: { session.cropRatioChoice }, set: { choice in
            if choice == "Custom" {
                if CropGeometry.ratio(session.cropRatioChoice) != nil { customRatio = session.cropRatioChoice }
                showsCustomRatio = true
            } else {
                session.cropRatioChoice = choice
                session.changeCropRatio()
            }
        })
    }

    private func applyCustomRatio() {
        guard CropGeometry.ratio(customRatio) != nil else { return }
        session.cropRatioChoice = customRatio.split(separator: ":").map {
            $0.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ",", with: ".")
        }.joined(separator: ":")
        session.changeCropRatio()
        showsCustomRatio = false
    }
}
