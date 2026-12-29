import Foundation

/// The menu bar's commands as Keyboard Shortcuts lists them, menu by menu.
///
/// To add a command, give it a line in its menu below and its menu item `.assignableShortcut` with the same title: it is
/// listed, ships without a key, and takes the one the person gives it. Filters, adjustments and the other commands made from
/// a list of kinds are listed by themselves. A person's keys are stored by title, so a title stays as it is here when its
/// menu item is renamed; `shown` takes the new name.
enum ShortcutMenu: String, CaseIterable {
    case app = "Compositor", file = "File", edit = "Edit", view = "View", select = "Select", image = "Image"
    case filter = "Filter", liquify = "Liquify", layer = "Layer", adjustment = "New Adjustment Layer", retouch = "Retouch"

    /// The menu's name as the menu bar has it, a submenu's after the menu it's in.
    var title: String {
        switch self {
        case .liquify: return "Filter".localized + " › " + rawValue.localized
        case .adjustment: return "Layer".localized + " › " + rawValue.localized
        default: return rawValue.localized
        }
    }

    /// A command, with the key it ships with, if any. `shown` names it when `title`, or `title` with "…", isn't what the
    /// menu calls it.
    private func command(_ title: String, _ key: String = "", _ modifiers: Int = 0, shown: String? = nil,
                         filter: FilterKind? = nil) -> ShortcutDefinition {
        ShortcutDefinition(title: title, group: "Menus", original: ShortcutChord(key, modifiers), menu: self, shown: shown, filter: filter)
    }

    var commands: [ShortcutDefinition] {
        switch self {
        case .app: return [
            command("Check for Updates"),
            // ⌘H belongs to Show Transform Controls, so Hide ships without a key.
            command("Hide Compositor"),
            command("Hide Others", "h", 3),
            command("Show All"),
        ]
        case .file: return [
            command("New Canvas", "n", 1),
            command("Open Project", "o", 1, shown: "Open"),
            command("Browse Recent Files"),
            command("Clear Open Recent"),
            command("Import"),
            command("Save", "s", 1),
            command("Save As", "s", 9),
            command("Export PNG", "e", 9),
            command("Export As", "s", 11),
            command("Export Again"),
            command("Export All Open Photos"),
            command("Close Project", "w", 1),
        ]
        case .edit: return [
            command("Undo", "z", 1),
            command("Redo", "z", 9),
            command("Cut", "x", 1),
            command("Copy", "c", 1),
            command("Copy Merged", "c", 9),
            command("Paste", "v", 1),
            command("Fill with Foreground", "\u{7f}", 2),
            command("Fill with Background", "\u{7f}", 1),
            command("Clear Selection Pixels"),
            command("Content-Aware Fill", "\u{7f}", 8),
            command("Keyboard Shortcuts"),
        ]
        case .view: return [
            command("Search Commands", "f", 1),
            command("Fit Canvas", "0", 1),
            command("Actual Pixels", "1", 1),
            command("Zoom In", "=", 1),
            command("Zoom Out", "-", 1),
            command("Navigator", shown: "Navigator (300% and above)"),
            command("Pixel Grid", shown: "Pixel Grid (800% and above)"),
            // These panels are views to leave on; they ship without a key so nothing is hit by mistake.
            command("Histogram", shown: "Histogram and Scopes"),
            command("History"),
            command("Show Transform Controls", "h", 1),
            // No key by default, so they aren't hit by mistake; Photoshop's are ⌘Y and ⇧⌘Y.
            command("CMYK Proof Colors"),
            command("CMYK Gamut Warning"),
            command("Load CMYK Profile"),
            command("Show Grid", "'", 1),
            command("Show Guides", ";", 1),
            command("Show Distances"),
            command("Grid Settings"),
            command("Show Rulers", "r", 1),
            command("Snap", ";", 9),
            command("Snap to Guides"),
            command("Snap to Grid"),
            command("Snap to Layers"),
            command("Snap to Document Bounds"),
            command("Lock Guides", ";", 3),
            command("Clear Guides"),
        ]
        case .select: return [
            command("Select All", "a", 1),
            command("Deselect", "d", 1),
            command("Inverse Selection", "i", 9),
            command("Layer's Pixels"),
            command("Select Subject", "a", 3),
            command("Select Skin"),
            command("Select Hair"),
            command("Select Lips"),
            command("Color Range"),
            command("Mask's Black Areas"),
            command("Expand"),
            command("Contract"),
            command("Feather"),
            // Photoshop's key.
            command("Select and Mask", "r", 3),
        ]
        case .image: return [
            command("Curves", "m", 1),
            command("Levels", "l", 1),
            command("Hue/Saturation", "u", 1),
        ] + FilterKind.imageMenu.map { command($0.rawValue) } + [
            command("Match Color"),
            command("Invert Pixels / Mask", "i", 1),
            command("Canvas Size", "c", 3),
            command("Image Size", "i", 3),
            command("Trim"),
            command("Rotate Canvas 90° Clockwise"),
            command("Rotate Canvas 90° Counterclockwise"),
            command("Flip Canvas Horizontal"),
            command("Flip Canvas Vertical"),
        ]
        case .filter: return [
            command("Last Filter", "f", 5),
            command("Film Simulation"),
        ] + (FilterMenuSettings.layerFilters + FilterMenuSettings.otherFilters).map { command($0.rawValue, filter: $0) } + [
            command("Background Blur"),
            command("Remove Stray Hairs"),
        ]
        case .liquify: return [command("Liquify Window", shown: "Liquify")] + LiquifyMode.allCases.map { command($0.shortcutTitle, shown: $0.rawValue) } + [
            command("Liquify Restore All", shown: "Restore All"),
            command("Liquify Thaw All", shown: "Thaw All"),
            command("Liquify Show Mesh", shown: "Show Mesh"),
        ]
        case .layer: return [
            command("Edit Adjustment"),
            command("Apply to All Open Photos"),
            command("Transform Layer / Selection", "t", 1),
            command("Warp Layer / Selection"),
            command("Puppet Warp"),
            command("Duplicate / Layer via Copy", "j", 1),
            command("Toggle Clipping Mask", "g", 3),
            command("Group Layers", "g", 1),
            command("Ungroup Layers", "g", 9),
            command("Move Out of Folder"),
            command("New Blank Layer", "n", 9),
            command("Rename Layer"),
            command("Show / Hide Layers"),
            command("Move Layer Up", "]", 1),
            command("Move Layer Down", "[", 1),
            command("Merge Layers", "e", 1),
            command("Stamp Visible", "e", 11),
            command("Convert to 16-Bit"),
            command("Convert to 8-Bit"),
            command("Flip Layer Horizontal"),
            command("Flip Layer Vertical"),
        ] + LayerAlignment.allCases.map { command($0.shortcutTitle) } + LayerDistribution.allCases.map { command($0.shortcutTitle) } + [
            command("Delete Layer / Mask / Effect"),
        ]
        case .adjustment: return (AdjustmentKind.imageAdjustments + AdjustmentKind.filters + [.liquify]).map {
            command($0.shortcutTitle, shown: $0.rawValue, filter: AdjustmentKind.filters.contains($0) ? $0.filterKind : nil)
        }
        case .retouch: return [
            command("Portrait Retouch Panel"),
            command("AI Panel"),
            command("Frequency Separation"),
            command("Skin Smoothing"),
            command("Neutral Gray Layer"),
            command("Dual Curves"),
            command("Inspection Layers"),
        ]
        }
    }
}

extension FilterKind {
    /// The Image menu's adjustments that ship without a key, in its order.
    static let imageMenu: [Self] = [.blackWhite, .colorBalance, .exposure, .gradientMap, .colorLookup, .grain]
}
extension AdjustmentKind {
    var shortcutTitle: String { rawValue + " Adjustment Layer" }
}
extension LiquifyMode {
    var shortcutTitle: String { "Liquify " + rawValue }
}
extension LayerAlignment {
    var shortcutTitle: String { "Align " + rawValue }
}
extension LayerDistribution {
    var shortcutTitle: String { "Distribute " + rawValue }
}
