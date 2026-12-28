import AppKit
import SwiftUI

enum CompositorAppearance: String, CaseIterable {
    case auto = "Auto", dark = "Dark", light = "Light"

    static let defaultsKey = "compositorAppearance"
    static var saved: Self {
        UserDefaults.standard.string(forKey: defaultsKey).flatMap(Self.init(rawValue:)) ?? .dark
    }

    func apply() {
        switch self {
        case .auto: NSApp.appearance = nil
        case .dark: NSApp.appearance = NSAppearance(named: .darkAqua)
        case .light: NSApp.appearance = NSAppearance(named: .aqua)
        }
        PanelTitleBar.refreshAppearance()
    }

    static func isLight(_ appearance: NSAppearance) -> Bool {
        appearance.bestMatch(from: [.aqua, .darkAqua]) == .aqua
    }

    /// Chrome that needs a custom fill keeps its original gray in Dark.
    static func gray(dark: CGFloat, light: CGFloat) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            let value = isLight(appearance) ? light : dark
            return NSColor(srgbRed: value, green: value, blue: value, alpha: 1)
        })
    }

    static let lightEditorWhite: CGFloat = 0.94
    static let lightSurroundWhite: CGFloat = 0.86
    static let lightRulerWhite: CGFloat = 0.90
    static let darkCheckerboard: (base: CGFloat, alternate: CGFloat) = (0.30, 0.35)
    static let lightCheckerboard: (base: CGFloat, alternate: CGFloat) = (0.85, 0.92)

    /// A color of its own in each appearance: white over the dark panels, black over the light ones, that strong.
    /// Stronger with the system's Increase Contrast.
    private static func shade(dark: CGFloat, light: CGFloat) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            let more: CGFloat = isHighContrast(appearance) ? 0.35 : 0
            return isLight(appearance) ? .black.withAlphaComponent(min(1, light + more)) : .white.withAlphaComponent(min(1, dark + more))
        })
    }

    private static func isHighContrast(_ appearance: NSAppearance) -> Bool {
        let strong: [NSAppearance.Name] = [.accessibilityHighContrastAqua, .accessibilityHighContrastDarkAqua]
        return appearance.bestMatch(from: [.aqua, .darkAqua] + strong).map(strong.contains) ?? false
    }

    static let ink = gray(dark: 1, light: 0)
    /// Explanations. In Dark, the system's secondary text; in Light that is only 4:1 on a panel and less on a card, so it's a
    /// little darker here.
    static let secondaryText = shade(dark: 0.55, light: 0.60)
    /// What is wrong, or to be careful of: orange, which on a light panel is only 2:1 as the system has it.
    static let warning = Color(nsColor: NSColor(name: nil) { isLight($0) ? NSColor(srgbRed: 0.62, green: 0.32, blue: 0, alpha: 1) : .systemOrange })
    /// The names in front of sliders and fields: quieter than their values, and still easy to read.
    static let rowText = shade(dark: 0.72, light: 0.72)
    /// The edge of a color sample: light on a dark panel, dark on a light one, so a white one has an edge too.
    static let swatchEdge = shade(dark: 0.26, light: 0.28)
    /// A box to type into: a well in Dark, white in Light; on the window's frame, a step lighter than that.
    static let fieldFill = gray(dark: 21.0 / 255, light: 1)
    static let frameFieldFill = gray(dark: 37.0 / 255, light: 1)
    static let fieldEdge = shade(dark: 0.05, light: 0.16)
    static let editorBackground = Studio.frame
    static let rulerBackground = gray(dark: 38.0 / 255, light: lightRulerWhite)
}

/// A segmented choice, its label hidden unless asked for.
struct CompositorSegmentedPicker<Value: Hashable, Option: View>: View {
    let title: LocalizedStringKey
    @Binding var selection: Value
    let options: [Value]
    let showsLabel: Bool
    @ViewBuilder let option: (Value) -> Option

    init(_ title: LocalizedStringKey, selection: Binding<Value>, options: [Value], showsLabel: Bool = false,
         @ViewBuilder option: @escaping (Value) -> Option) {
        self.title = title
        _selection = selection
        self.options = options
        self.showsLabel = showsLabel
        self.option = option
    }

    var body: some View {
        HStack(spacing: 8) {
            if showsLabel { Text(title) }
            StudioSegments(selection: $selection, options: options, option: option).accessibilityLabel(title)
        }
    }
}
