import SwiftUI

/// How the tool rail lays out its tools: one column as it always has, or two for a rail about half as tall when one
/// doesn't fit.
enum ToolRailLayout {
    static let buttonSize: CGFloat = 36
    static let columnSpacing: CGFloat = 8
    static let rowSpacing: CGFloat = 10

    /// 56 pt in one column; 92 in two (two buttons, the gap between them and 6 pt margins each side).
    static func width(columns: Int) -> CGFloat {
        columns >= 2 ? buttonSize * 2 + columnSpacing + 12 : 56
    }

    /// The tools in rows of `columns`, in the rail's order read left to right.
    static func rows<Item>(_ tools: [Item], columns: Int) -> [[Item]] {
        let count = min(2, max(1, columns))
        return stride(from: 0, to: tools.count, by: count).map { Array(tools[$0..<min($0 + count, tools.count)]) }
    }
}

/// What the rail shows: the tools, and Liquify beside Smear, the tool it's a mode of, with a button of its own.
enum ToolRailItem: Hashable {
    case tool(NavigationTool)
    case liquify

    static let all: [ToolRailItem] = NavigationTool.allCases.filter { $0 != .idle }
        .flatMap { $0 == .blur ? [ToolRailItem.tool($0), .liquify] : [.tool($0)] }
}

/// The tools down the left of the window, with the color swatches under them: in one column while it fits the
/// window's height, otherwise in two, which scroll if the window is shorter still.
struct ToolRail: View {
    @Bindable var session: EditorSession

    var body: some View {
        ViewThatFits(in: .vertical) {
            ToolRailStack(session: session, columns: 1)
            // Scrolls when the window is too short for every tool, rather than pushing the bars above and below away.
            IndicatorlessScrollView { ToolRailStack(session: session, columns: 2) }
                .frame(width: ToolRailLayout.width(columns: 2))
        }
        .frame(maxHeight: .infinity, alignment: .top)
    }
}

/// The rail's contents: the tools in rows, and the color swatches.
struct ToolRailStack: View {
    @Bindable var session: EditorSession
    let columns: Int

    private var liquifying: Bool { session.tool == .blur && session.blurMode == .liquify }

    var body: some View {
        let width = ToolRailLayout.width(columns: columns)
        let twoColumns = columns >= 2
        let inner = twoColumns ? ToolRailLayout.buttonSize * 2 + ToolRailLayout.columnSpacing : ToolRailLayout.buttonSize
        VStack(spacing: ToolRailLayout.rowSpacing) {
            ForEach(Array(ToolRailLayout.rows(ToolRailItem.all, columns: columns).enumerated()), id: \.offset) { _, row in
                HStack(spacing: ToolRailLayout.columnSpacing) {
                    ForEach(row, id: \.self) { item in
                        switch item {
                        case .tool(let tool): toolButton(tool)
                        case .liquify: liquifyButton
                        }
                    }
                }
                // A lone last tool stays in the left column.
                .frame(width: inner, alignment: .leading)
                // Liquify's own tools, open under it while it's in use.
                if liquifying, row.contains(.liquify) {
                    LiquifyRailGroup(session: session, columns: twoColumns ? 3 : 2).frame(width: inner + 8)
                }
            }
            ColorPaletteControls(session: session)
        }
        .padding(.top, 16).padding(.bottom, 12)
        .frame(width: width)
    }

    /// Smear's button is Blur or Smudge, Liquify having its own.
    private func isSelected(_ tool: NavigationTool) -> Bool { session.tool == tool && !(tool == .blur && liquifying) }

    private var liquifyButton: some View {
        Button { session.selectLiquify(session.brushSettings.liquify) } label: {
            Image(systemName: "hand.draw").font(.system(size: 17))
                .frame(width: ToolRailLayout.buttonSize, height: ToolRailLayout.buttonSize)
                .background(liquifying ? CompositorAppearance.ink.opacity(0.12) : .clear, in: RoundedRectangle(cornerRadius: 7))
                .overlay { RoundedRectangle(cornerRadius: 7).strokeBorder(liquifying ? CompositorAppearance.ink.opacity(0.14) : .clear) }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain).help("Liquify".localized).accessibilityLabel("Liquify".localized)
        .foregroundStyle(.primary)
        .accessibilityAddTraits(liquifying ? .isSelected : [])
    }

    private func toolButton(_ tool: NavigationTool) -> some View {
        Button {
            session.selectTool(tool)
            if tool == .blur, session.tool == .blur, session.blurMode == .liquify { session.blurMode = session.smearMode }
        } label: {
            Group {
                if tool == .gradient { GradientToolIcon().frame(width: 18, height: 18) }
                else if tool == .cloneStamp { CloneStampToolIcon().frame(width: 18, height: 18) }
                else if tool == .lasso, session.lassoKind == .polygonal { PolygonalLassoToolIcon().frame(width: 18, height: 18) }
                else if tool == .wand, session.wandMode == .object { ObjectSelectionToolIcon().frame(width: 18, height: 18) }
                // The Marquee's icon follows its shape: a dashed circle in Ellipse mode.
                else {
                    Image(systemName: tool == .marquee && session.marqueeKind == .ellipse ? "circle.dashed" : session.symbol(for: tool))
                        .font(.system(size: 17))
                        // The hand turned so its thumb is on the left, as a left hand grabbing the canvas.
                        .scaleEffect(x: tool == .hand ? -1 : 1, y: 1)
                }
            }
            .frame(width: ToolRailLayout.buttonSize, height: ToolRailLayout.buttonSize)
            .background(isSelected(tool) ? CompositorAppearance.ink.opacity(0.12) : .clear,
                        in: RoundedRectangle(cornerRadius: 7))
            .overlay {
                RoundedRectangle(cornerRadius: 7)
                    .strokeBorder(isSelected(tool) ? CompositorAppearance.ink.opacity(0.14) : .clear)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain).help(tool.label).accessibilityLabel(tool.label)
        .foregroundStyle(.primary)
        .accessibilityAddTraits(isSelected(tool) ? .isSelected : [])
    }
}

/// Liquify's tools in the rail, open under its button while it's in use: its ten tools, Face-Aware Liquify, and Restore
/// All, Thaw All and Show Mesh, each a click away.
struct LiquifyRailGroup: View {
    @Bindable var session: EditorSession
    let columns: Int

    /// One cell of the group: a tool, or a command.
    enum Entry: Hashable {
        case mode(LiquifyMode), faceAware, restoreAll, thawAll, mesh
        static let all: [Entry] = LiquifyMode.allCases.map(Entry.mode) + [.faceAware, .restoreAll, .thawAll, .mesh]
    }

    var body: some View {
        let size: CGFloat = columns >= 3 ? 24 : 20
        LazyVGrid(columns: Array(repeating: GridItem(.fixed(size), spacing: 3), count: columns), spacing: 3) {
            ForEach(Entry.all, id: \.self) { cell($0, size: size) }
        }
        .padding(.vertical, 4)
        .frame(maxWidth: .infinity)
        .background(CompositorAppearance.ink.opacity(0.05), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }

    private func cell(_ entry: Entry, size: CGFloat) -> some View {
        let (symbol, title, on, enabled): (String, String, Bool, Bool) = switch entry {
        case .mode(let mode): (mode.symbol, mode.title, session.brushSettings.liquify == mode, true)
        case .faceAware: ("face.smiling", FilterKind.faceLiquify.title + "…", false,
                          session.canAdjustColors && session.filterEdit == nil && session.hueSaturation == nil)
        case .restoreAll: ("arrow.uturn.backward.circle", "Restore All".localized, false, session.canRestoreLiquify)
        case .thawAll: ("sun.max.circle", "Thaw All".localized, false, session.canThawLiquify)
        case .mesh: ("squareshape.split.3x3", "Show Mesh".localized, session.showsLiquifyMesh, true)
        }
        return Button {
            switch entry {
            case .mode(let mode): session.selectLiquify(mode)
            case .faceAware: session.beginFilter(.faceLiquify)
            case .restoreAll: session.restoreLiquify()
            case .thawAll: session.thawLiquify()
            case .mesh: session.setLiquifyMesh(!session.showsLiquifyMesh)
            }
        } label: {
            Image(systemName: symbol).font(.system(size: size >= 24 ? 13 : 11))
                .frame(width: size, height: size)
                .background(on ? CompositorAppearance.ink.opacity(0.16) : .clear, in: RoundedRectangle(cornerRadius: 5))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain).foregroundStyle(.primary)
        .disabled(!enabled)
        .opacity(enabled ? 1 : 0.35)
        .help(title).accessibilityLabel(title)
        .accessibilityAddTraits(on ? .isSelected : [])
    }
}
