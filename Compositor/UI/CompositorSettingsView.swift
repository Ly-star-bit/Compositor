import Sparkle
import SwiftUI

struct CompositorSettingsView: View {
    private enum Page: String, CaseIterable {
        case general = "General", shortcuts = "Shortcuts", filters = "Filters", ai = "AI", updates = "Updates"

        var symbol: String {
            switch self {
            case .general: "gearshape"
            case .shortcuts: "keyboard"
            case .filters: "camera.filters"
            case .ai: "sparkles"
            case .updates: "arrow.down.circle"
            }
        }
    }

    /// The page shown, kept so the AI panel's gear can open Settings on its page.
    static let pageKey = "settings.page"
    static let aiPage = Page.ai.rawValue
    static let shortcutsPage = Page.shortcuts.rawValue

    let updater: SPUUpdater
    @AppStorage(pageKey) private var pageName = Page.general.rawValue
    private var page: Page {
        get { Page(rawValue: pageName) ?? .general }
        nonmutating set { pageName = newValue.rawValue }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 4) {
                ForEach(Page.allCases, id: \.self) { tab in
                    Button {
                        page = tab
                    } label: {
                        VStack(spacing: 4) {
                            Image(systemName: tab.symbol).font(.system(size: 20)).frame(height: 24)
                            Text(tab.rawValue.localized)
                        }
                        .frame(width: 78, height: 52)
                        .foregroundStyle(page == tab ? .primary : .secondary)
                        .background(page == tab ? CompositorAppearance.ink.opacity(0.09) : .clear,
                                    in: .rect(cornerRadius: PanelCorner.control))
                        .contentShape(.rect(cornerRadius: PanelCorner.control))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(tab.rawValue.localized)
                    .accessibilityAddTraits(page == tab ? .isSelected : [])
                }
            }
            .padding(.vertical, 6)
            Divider()
            ZStack {
                GeneralSettings().opacity(page == .general ? 1 : 0).allowsHitTesting(page == .general)
                    .accessibilityHidden(page != .general)
                KeyboardShortcutsSettings(settings: .shared).opacity(page == .shortcuts ? 1 : 0)
                    .disabled(page != .shortcuts).allowsHitTesting(page == .shortcuts).accessibilityHidden(page != .shortcuts)
                FilterSettingsPage(settings: .shared).opacity(page == .filters ? 1 : 0)
                    .disabled(page != .filters).allowsHitTesting(page == .filters).accessibilityHidden(page != .filters)
                AIProvidersSettings().opacity(page == .ai ? 1 : 0).allowsHitTesting(page == .ai)
                    .accessibilityHidden(page != .ai)
                UpdateSettings(updater: updater).opacity(page == .updates ? 1 : 0).allowsHitTesting(page == .updates)
                    .accessibilityHidden(page != .updates)
            }
        }
        .frame(width: 560, height: 580)
        .panelSurface()
        .panelTitle(String(localized: "Settings"))
        .toolbar(removing: .title)
        // The toolbar's glass blurred the header drawn under it.
        .toolbarBackgroundVisibility(.hidden, for: .windowToolbar)
        .background(SettingsWindowMarker())
    }
}

struct SettingsPageTitle: View {
    let title: LocalizedStringKey

    var body: some View {
        Text(title)
            .font(.title2.weight(.semibold))
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityAddTraits(.isHeader)
    }
}

struct SettingsWindowMarker: NSViewRepresentable {
    static let identifier = NSUserInterfaceItemIdentifier("compositorSettings")

    func makeNSView(context: Context) -> MarkerView { MarkerView() }
    func updateNSView(_ view: MarkerView, context: Context) {}

    final class MarkerView: NSView {
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            window?.identifier = SettingsWindowMarker.identifier
            DispatchQueue.main.async { [weak self] in
                guard let window = self?.window else { return }
                PanelTitleBar.install(in: window, title: String(localized: "Settings"), showsCloseButton: true)
            }
        }
    }
}

private struct GeneralSettings: View {
    @AppStorage(CompositorAppearance.defaultsKey) private var appearance = CompositorAppearance.dark
    @AppStorage(DirectImageSave.defaultsKey) private var directImageSave = false
    @AppStorage(DirectImageSave.qualityKey) private var jpegQuality = DirectImageSave.defaultQuality
    @AppStorage(MCPAccess.defaultsKey) private var access = MCPAccess.undecided
    @State private var language = AppLanguage.chosen
    @State private var offersRestart = false
    private let directImageSaveDescription = String(localized: "Open a compatible PNG or JPEG, then press ⌘S to overwrite the original. Layered images and unsupported edits save as .comp projects.")
    private let mcpDescription = String(localized: "Lets AI apps view and edit your open projects.")

    var body: some View {
        PanelScrollView {
            VStack(alignment: .leading, spacing: 16) {
                SettingsPageTitle(title: "General")
                SettingsCard {
                    HStack {
                        Text("Appearance").font(SettingsText.title)
                        Spacer()
                        CompositorSegmentedPicker("Appearance", selection: Binding(get: { appearance }, set: { option in
                            appearance = option
                            option.apply()
                        }), options: CompositorAppearance.allCases) { Text($0.rawValue.localized) }
                        .fixedSize()
                    }
                }
                SettingsCard {
                    HStack {
                        VStack(alignment: .leading, spacing: 3) {
                            Text("Language").font(SettingsText.title)
                            Text("Takes effect when Compositor next opens.").noteStyle()
                        }
                        Spacer()
                        StudioPopUp("Language", selection: Binding(get: { language }, set: { choice in
                            guard choice != language else { return }
                            language = choice
                            choice.choose()
                            offersRestart = choice != AppLanguage.showing
                        }), shows: language.title) {
                            ForEach(AppLanguage.allCases) { Text($0.title).tag($0) }
                        }
                        .fixedSize()
                    }
                }
                .alert("Restart Compositor to change its language?", isPresented: $offersRestart) {
                    Button("Restart Now") {
                        AppLanguage.relaunchesOnQuit = true
                        NSApp.terminate(nil)
                    }
                    Button("Later", role: .cancel) {}
                } message: {
                    Text("Open projects with unsaved changes ask to be saved first.")
                }
                RecentFilesSettings()
                AutosaveSettings()
                SettingsCard {
                    HStack {
                        VStack(alignment: .leading, spacing: 3) {
                            Text("Save edits to original images").font(SettingsText.title)
                            Text(directImageSaveDescription).noteStyle()
                        }
                        .accessibilityHidden(true)
                        Spacer()
                        Toggle("Save edits to original images", isOn: $directImageSave)
                            .toggleStyle(.studioSwitch).labelsHidden()
                            .accessibilityHint(directImageSaveDescription)
                    }
                    if directImageSave {
                        Divider()
                        HStack {
                            Text("JPEG quality").font(SettingsText.title)
                            Spacer()
                            AppSlider(value: $jpegQuality, in: 1...100, step: 1).frame(width: 150)
                                .accessibilityLabel("JPEG quality")
                            Text("\(Int(jpegQuality))%").monospacedDigit().frame(width: 48, alignment: .trailing)
                        }
                    }
                }
                SettingsCard {
                    HStack {
                        VStack(alignment: .leading, spacing: 3) {
                            Text("Allow MCP control").font(SettingsText.title)
                            Text(mcpDescription).noteStyle()
                        }
                        .accessibilityHidden(true)
                        Spacer()
                        Toggle("Allow MCP control", isOn: Binding(get: { access == .allowed }, set: {
                            access = $0 ? .allowed : .denied
                        }))
                        .toggleStyle(.studioSwitch)
                        .labelsHidden()
                        .accessibilityHint(mcpDescription)
                    }
                    Divider()
                    Text("Add Compositor to your AI app").noteStyle()
                    // With MCP control off, no AI app can use Compositor: the rows are dimmed and show no connection,
                    // though what's connected is kept for when it's turned on again.
                    ForEach(MCPClient.allCases, id: \.self) { MCPClientRow(client: $0, allowed: access == .allowed) }
                        .disabled(access != .allowed)
                    if access != .allowed {
                        Text("Turn on Allow MCP control to connect AI apps.").noteStyle()
                    }
                    if let problem = MCPConnect.shared.problem {
                        Text(problem).font(SettingsText.note).foregroundStyle(.red)
                    }
                }
            }
            .padding(24)
        }
    }
}

/// Whether what was opened before is shown as the app opens (see `RecentFiles`).
struct RecentFilesSettings: View {
    @AppStorage(RecentFiles.launchKey) private var isShown = true

    var body: some View {
        SettingsCard {
            HStack {
                VStack(alignment: .leading, spacing: 3) {
                    Text("Show recent files when Compositor opens").font(SettingsText.title)
                    Text("The projects and photos you opened before, as pictures. They’re also under File › Open Recent.").noteStyle()
                }
                Spacer()
                Toggle("Show recent files when Compositor opens", isOn: $isShown)
                    .toggleStyle(.studioSwitch).labelsHidden()
            }
        }
    }
}

/// Copies of unsaved work for after a crash: whether they're kept and how often (see `ProjectAutosave`).
struct AutosaveSettings: View {
    @AppStorage(ProjectAutosave.enabledKey) private var isEnabled = true
    @AppStorage(ProjectAutosave.minutesKey) private var minutes = ProjectAutosave.defaultInterval

    private static func name(_ minutes: Int) -> String {
        minutes == 1 ? String(localized: "1 minute") : String(localized: "\(minutes) minutes")
    }

    var body: some View {
        SettingsCard {
            HStack {
                VStack(alignment: .leading, spacing: 3) {
                    Text("Automatically save recovery information").font(SettingsText.title)
                    Text("Keeps a copy of unsaved work and offers it if Compositor quits unexpectedly. Your project files change only when you save.")
                        .noteStyle()
                }
                Spacer()
                Toggle("Automatically save recovery information", isOn: $isEnabled)
                    .toggleStyle(.studioSwitch).labelsHidden()
            }
            HStack {
                Text("Every").font(SettingsText.name)
                Spacer()
                StudioPopUp("Every", selection: $minutes, shows: Self.name(minutes)) {
                    ForEach(ProjectAutosave.intervals, id: \.self) { Text(Self.name($0)).tag($0) }
                }
                .fixedSize()
            }
            .disabled(!isEnabled)
            if let autosave = ProjectAutosave.running {
                if let problem = autosave.problem { Text(problem).font(SettingsText.note).foregroundStyle(.red) }
                if !autosave.recovered.isEmpty {
                    Divider()
                    HStack {
                        Text("Work from before is waiting to be recovered.").noteStyle()
                        Spacer()
                        Button("Show…") { autosave.workspace.map(RecoveredProjectsPanel.show) }
                    }
                }
            }
        }
    }
}

private struct FilterSettingsPage: View {
    let settings: FilterMenuSettings

    var body: some View {
        PanelScrollView {
            VStack(alignment: .leading, spacing: 6) {
                SettingsPageTitle(title: "Filters").overlay(alignment: .trailing) {
                    Button("Show All") { settings.showAll() }
                        .disabled(settings.hidden.isEmpty)
                }
                let shortcut = ShortcutSettings.shared.menu("f", modifiers: [.command])
                Text("Hidden filters are still available in Search Commands\(shortcut.isNone ? "" : " (\(shortcut.label))").")
                    .noteStyle()
                HStack(alignment: .top, spacing: 16) {
                    column("Filter & Adjustment Layer", filters: FilterMenuSettings.layerFilters)
                    column("Filter Only", filters: FilterMenuSettings.otherFilters)
                }
                // Both as tall as the longer one, so the cards end together.
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 10)
            }
            .padding(24)
        }
    }

    private func column(_ title: LocalizedStringKey, filters: [FilterKind]) -> some View {
        SettingsCard(spacing: 0, insets: EdgeInsets(top: 16, leading: 8, bottom: 10, trailing: 8)) {
            Text(title).font(SettingsText.title).padding(.horizontal, 8)
                .accessibilityAddTraits(.isHeader)
            Divider().padding(.horizontal, 8).padding(.top, 12).padding(.bottom, 6)
            ForEach(filters, id: \.self) { kind in
                FilterVisibilityRow(name: kind.title, isVisible: Binding(get: { !settings.hidden.contains(kind) }, set: {
                    settings.setVisible($0, for: kind)
                }))
            }
            Spacer(minLength: 0)
        }
    }
}

private struct FilterVisibilityRow: View {
    let name: String
    @Binding var isVisible: Bool
    @State private var hovering = false

    var body: some View {
        Button { isVisible.toggle() } label: {
            HStack(spacing: 9) {
                Image(systemName: isVisible ? "eye" : "eye.slash")
                    .font(.system(size: 12))
                    .frame(width: 16, height: 16)
                    .foregroundStyle(hovering ? .primary : .secondary)
                Text(name).font(SettingsText.name)
                    .foregroundStyle(.primary)
            }
            .opacity(isVisible ? 1 : 0.35)
            .padding(.horizontal, 8)
            .frame(maxWidth: .infinity, minHeight: 30, alignment: .leading)
            .background(hovering ? CompositorAppearance.ink.opacity(0.07) : .clear, in: .rect(cornerRadius: PanelCorner.control))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .accessibilityRepresentation {
            Toggle("Show \(name) in menus", isOn: $isVisible)
        }
    }
}

private struct UpdateSettings: View {
    let updater: SPUUpdater
    @Environment(\.openURL) private var openURL
    @State private var canCheck = false
    @State private var checksAutomatically = false
    @State private var lastChecked: Date?

    private var installedVersion: String {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? String(localized: "Development")
        guard let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String else { return version }
        return "\(version) (\(build))"
    }

    var body: some View {
        PanelScrollView {
            VStack(alignment: .leading, spacing: 16) {
                SettingsPageTitle(title: "Updates")

                SettingsCard {
                    HStack {
                        Text("Software Update").font(SettingsText.title)
                        Spacer()
                        Button("Check for Updates…") { updater.checkForUpdates() }
                            .controlSize(.small)
                            .disabled(!canCheck)
                    }
                    detail("Installed version", value: installedVersion)
                    detail("Last checked", value: lastChecked?.formatted(date: .abbreviated, time: .shortened) ?? String(localized: "Never"))
                    Divider()
                    HStack {
                        Text("Check for updates automatically").font(SettingsText.name).accessibilityHidden(true)
                        Spacer()
                        Toggle("Check for updates automatically", isOn: Binding(get: { checksAutomatically }, set: {
                            checksAutomatically = $0
                            updater.automaticallyChecksForUpdates = $0
                        }))
                        .toggleStyle(.studioSwitch).labelsHidden()
                    }
                }

                SettingsCard {
                    HStack {
                        VStack(alignment: .leading, spacing: 3) {
                            Text("Release Notes").font(SettingsText.title)
                            Text("Read what changed in each version on GitHub.").noteStyle()
                        }
                        Spacer()
                        Button("View GitHub Releases") {
                            openURL(URL(string: "https://github.com/robbietilton/Compositor/releases")!)
                        }
                        .controlSize(.small)
                    }
                }
            }
            .padding(24)
        }
        .onReceive(updater.publisher(for: \.canCheckForUpdates)) { canCheck = $0 }
        .onReceive(updater.publisher(for: \.automaticallyChecksForUpdates)) { checksAutomatically = $0 }
        .onReceive(updater.publisher(for: \.lastUpdateCheckDate)) { lastChecked = $0 }
    }

    private func detail(_ label: LocalizedStringKey, value: String) -> some View {
        HStack(spacing: 8) {
            Text(label).font(SettingsText.name)
            Spacer()
            Text(value).font(SettingsText.name).foregroundStyle(.secondary)
        }
    }
}

/// The AI apps an MCP connection is set up in. ChatGPT and Claude connect from here (see MCPConnect); Claude Code takes
/// a line pasted into Terminal, which the sandboxed app can't run itself.
private enum MCPClient: String, CaseIterable {
    case chatGPT = "ChatGPT", claude = "Claude", claudeCode = "Claude Code"
}

private struct MCPClientRow: View {
    let client: MCPClient
    /// MCP control is on: off, a connected app shows no dot.
    var allowed = true
    @State private var connect = MCPConnect.shared
    @State private var copied = false

    private var claudeCodeSetup: String {
        "claude mcp add --scope user compositor -- '\(MCPConnect.helper.replacingOccurrences(of: "'", with: "'\\''"))'"
    }

    private var note: String {
        if !allowed {
            switch client {
            case .chatGPT: return String(localized: "Adds Compositor to ChatGPT.")
            case .claude: return String(localized: "Adds Compositor to Claude as an extension.")
            case .claudeCode: return String(localized: "Paste into Terminal.")
            }
        }
        switch client {
        case .chatGPT:
            if MCPConnect.installed(MCPConnect.chatGPTBundleIDs) == nil { return String(localized: "ChatGPT isn't on this Mac.") }
            if !connect.chatGPTConnected { return String(localized: "Adds Compositor to ChatGPT.") }
            return connect.chatGPTNeedsRestart ? String(localized: "Connected. Restart ChatGPT to start using it.") : String(localized: "Connected. Ask ChatGPT in a new chat.")
        case .claude:
            if MCPConnect.installed([MCPConnect.claudeBundleID]) == nil { return String(localized: "Claude isn't on this Mac.") }
            if connect.claudeConnected { return String(localized: "Connected. Ask Claude in a new chat.") }
            if connect.claudeInstalled { return String(localized: "Disconnected. To remove it from Claude too, use Claude's Settings › Plugins.") }
            return connect.claudeWaiting ? String(localized: "Click Install in Claude to finish.") : String(localized: "Adds Compositor to Claude as an extension.")
        case .claudeCode:
            return String(localized: "Paste into Terminal.")
        }
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 5) {
                    Text(client.rawValue).font(SettingsText.name)
                    if allowed, client == .chatGPT ? connect.chatGPTConnected : client == .claude && connect.claudeConnected {
                        Circle().fill(.green).frame(width: 6, height: 6).accessibilityLabel("Connected")
                    }
                }
                Text(note).noteStyle()
            }
            Spacer()
            Group {
            switch client {
            case .chatGPT:
                if connect.chatGPTConnected {
                    Button("Disconnect") { connect.disconnectChatGPT() }
                } else {
                    Button("Connect") { connect.connectChatGPT() }
                        .disabled(MCPConnect.installed(MCPConnect.chatGPTBundleIDs) == nil)
                }
            case .claude:
                if connect.claudeConnected {
                    Button("Disconnect") { connect.disconnectClaude() }
                } else {
                    Button(connect.claudeWaiting ? String(localized: "Open Again") : String(localized: "Connect")) { connect.connectClaude() }
                        .disabled(MCPConnect.installed([MCPConnect.claudeBundleID]) == nil)
                }
            case .claudeCode:
                Button(copied ? String(localized: "Copied") : String(localized: "Copy Setup")) {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(claudeCodeSetup, forType: .string)
                    copied = true
                    Task { try? await Task.sleep(for: .seconds(1.5)); copied = false }
                }
                .help(claudeCodeSetup)
            }
            }
            .controlSize(.small)
        }
        .onAppear { connect.refresh() }
        // Back from Claude or ChatGPT: see what changed there.
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in connect.refresh() }
    }
}

/// The pages' three kinds of text: a card's title, a name under it, and every note in gray.
enum SettingsText {
    static let title = PanelText.heading
    static let name = Font.system(size: 13)
    static let note = PanelText.note
}

/// A card as the panels' (`PanelCard`), with the room a window of its own has.
struct SettingsCard<Content: View>: View {
    var spacing: CGFloat = 12
    var insets = EdgeInsets(top: 16, leading: 16, bottom: 16, trailing: 16)
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: spacing) {
            content
        }
        .padding(insets)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: PanelCorner.card, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: PanelCorner.card, style: .continuous).strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5))
    }
}
