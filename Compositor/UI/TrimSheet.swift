import SwiftUI

struct TrimSheet: View {
    let finish: (TrimOptions?) -> Void
    @State private var basedOn: TrimBasedOn = .transparentPixels
    @State private var trimTop: Bool = true
    @State private var trimBottom: Bool = true
    @State private var trimLeft: Bool = true
    @State private var trimRight: Bool = true

    var body: some View { sheet.roundedControls().panelSurface().toggleStyle(.studio) }

    @ViewBuilder private var sheet: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Trim").font(PanelText.heading)
            VStack(alignment: .leading, spacing: 4) {
                Text("Based On").groupTitle(first: true)
                StudioRadios(title: "Based On", selection: $basedOn, options: TrimBasedOn.allCases) { $0.rawValue.localized }
            }

            VStack(alignment: .leading, spacing: 8) {
                Text("Trim Away").groupTitle(first: true)
                Grid(alignment: .leading, horizontalSpacing: 24, verticalSpacing: 8) {
                    GridRow {
                        Toggle("Top", isOn: $trimTop)
                        Toggle("Bottom", isOn: $trimBottom)
                    }
                    GridRow {
                        Toggle("Left", isOn: $trimLeft)
                        Toggle("Right", isOn: $trimRight)
                    }
                }
            }

            PanelFooter {
                Button { finish(nil) } label: { Text("Cancel").footerTitle() }
                    .configuredNativeShortcut(.escape)
                Button {
                    let options = TrimOptions(
                        basedOn: basedOn,
                        top: trimTop,
                        bottom: trimBottom,
                        left: trimLeft,
                        right: trimRight
                    )
                    finish(options)
                } label: { Text("OK").footerTitle() }
                .configuredNativeShortcut(.return)
                .buttonStyle(.studioPrimary)
                .disabled(!trimTop && !trimBottom && !trimLeft && !trimRight)
            }
        }
        .padding(24)
        .frame(width: 320)
    }
}
