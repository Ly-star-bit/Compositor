import SwiftUI

/// How the tool rail lays out its tools: always in two columns, so a tool is in the same place whatever the window's height,
/// with a thin line between what selects, what retouches, what draws and what looks.
enum ToolRailLayout {
    static let buttonSize = CGSize(width: 36, height: 34)
    static let spacing: CGFloat = 4
    static let columns = 2
    static let width: CGFloat = 90
    /// Left clear above and below a line between groups, besides the rows' own spacing.
    static let lineMargin: CGFloat = 5
    static let topPadding: CGFloat = 2
    static let bottomPadding: CGFloat = 12
    /// Above the color swatches.
    static let swatchGap: CGFloat = 12
    /// The first tool of each group after the first.
    private static let groupStarts: [ToolRailItem] = [.tool(.crop), .tool(.gradient), .tool(.hand)]

    /// The tools in rows of two, in the rail's order read left to right.
    static func rows<Item>(_ tools: [Item]) -> [[Item]] {
        stride(from: 0, to: tools.count, by: columns).map { Array(tools[$0..<min($0 + columns, tools.count)]) }
    }

    static func startsGroup(_ row: [ToolRailItem]) -> Bool { row.first.map(groupStarts.contains) ?? false }
}

/// What the rail shows: the tools, and Liquify beside Smear, the tool it's a mode of, with a button of its own. Liquify's
/// own tools are in the options bar, so the rail keeps its height whichever tool is in use.
enum ToolRailItem: Hashable {
    case tool(NavigationTool)
    case liquify

    static let all: [ToolRailItem] = NavigationTool.allCases.filter { $0 != .idle }
        .flatMap { $0 == .blur ? [ToolRailItem.tool($0), .liquify] : [.tool($0)] }
}

/// The tools down the left of the window, with the color swatches under them. They scroll when the window is too short
/// for every tool, rather than pushing the bars above and below away.
struct ToolRail: View {
    @Bindable var session: EditorSession

    var body: some View {
        IndicatorlessScrollView { ToolRailStack(session: session) }
            .frame(width: ToolRailLayout.width)
            .frame(minHeight: 0, maxHeight: .infinity, alignment: .top)
    }
}

/// The rail's contents: the tools in rows, and the color swatches.
struct ToolRailStack: View {
    @Bindable var session: EditorSession

    private var liquifying: Bool { session.tool == .blur && session.blurMode == .liquify }

    var body: some View {
        VStack(spacing: ToolRailLayout.spacing) {
            ForEach(Array(ToolRailLayout.rows(ToolRailItem.all).enumerated()), id: \.offset) { _, row in
                if ToolRailLayout.startsGroup(row) {
                    Studio.line.frame(width: 56, height: 1).padding(.vertical, ToolRailLayout.lineMargin)
                }
                HStack(spacing: ToolRailLayout.spacing) {
                    ForEach(row, id: \.self) { item in
                        switch item {
                        case .tool(let tool): toolButton(tool)
                        case .liquify: liquifyButton
                        }
                    }
                }
                // A lone last tool stays in the left column.
                .frame(width: ToolRailLayout.buttonSize.width * 2 + ToolRailLayout.spacing, alignment: .leading)
            }
            ColorPaletteControls(session: session).padding(.top, ToolRailLayout.swatchGap)
        }
        .padding(.top, ToolRailLayout.topPadding).padding(.bottom, ToolRailLayout.bottomPadding)
        .frame(width: ToolRailLayout.width)
    }

    /// Smear's button is Blur or Smudge, Liquify having its own.
    private func isSelected(_ tool: NavigationTool) -> Bool { session.tool == tool && !(tool == .blur && liquifying) }

    private var liquifyButton: some View {
        Button {
            if session.activeLayer?.isLiquifyLayer == true, !session.isMaskSelected, let id = session.activeLayerID {
                LiquifyWorkspace.open(editing: id, on: session)
            } else {
                session.selectLiquify(session.brushSettings.liquify)
            }
        } label: {
            Image(systemName: "hand.draw").font(.system(size: 16.5)).railButton(selected: liquifying)
        }
        .buttonStyle(.plain).help("Liquify".localized).accessibilityLabel("Liquify".localized)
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
                        .font(.system(size: 16.5))
                        // Type's letters stay letters: in Chinese the symbol is drawn as the word 格式, as wide as two buttons.
                        .environment(\.locale, Locale(identifier: "en"))
                        // The hand turned so its thumb is on the left, as a left hand grabbing the canvas.
                        .scaleEffect(x: tool == .hand ? -1 : 1, y: 1)
                }
            }
            .railButton(selected: isSelected(tool))
        }
        .buttonStyle(.plain).help(tool.label).accessibilityLabel(tool.label)
        .accessibilityAddTraits(isSelected(tool) ? .isSelected : [])
    }
}

private extension View {
    /// A tool's icon in its square, on a raised plate while it's the tool in use.
    func railButton(selected: Bool) -> some View {
        frame(width: ToolRailLayout.buttonSize.width, height: ToolRailLayout.buttonSize.height)
            .foregroundStyle(CompositorAppearance.ink.opacity(selected ? 1 : 0.78))
            .background { if selected { StudioChosen(radius: 7) } }
            .contentShape(Rectangle())
    }
}
