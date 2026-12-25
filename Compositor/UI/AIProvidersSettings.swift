import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// Settings › AI: the model that finds clothes, downloaded and deleted here, and the services the AI panel can send work to,
/// and the one it uses. A key goes to the keychain as it's saved and is never shown again, only its last few characters, so
/// the person can tell which one is there.
struct AIProvidersSettings: View {
    @State private var store = AIProviderStore.shared
    @State private var keyDraft = ""
    /// The saved key's last characters, "" for a key too short to show any of; nil when there's none.
    @State private var savedKey: String?
    @State private var workflowTask = AIImageTask.remove
    @State private var removing: AIProviderConfig?
    @State private var loadProblem: String?

    init() {}

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Text("AI").font(.title2.weight(.semibold))
                SelfieModelCard()
                services
                if let config = store.selected {
                    details(config)
                    if config.kind == .comfyUI { workflows(config) }
                }
            }
            .padding(24)
        }
        .onChange(of: store.selected?.id, initial: true) {
            keyDraft = ""
            loadProblem = nil
            readSavedKey()
        }
        .confirmationDialog(Text("Remove “\(removing.map(Self.name) ?? "")”?"),
                            isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }),
                            titleVisibility: .visible, presenting: removing) { config in
            Button("Remove", role: .destructive) { store.remove(config.id) }
        } message: { _ in
            Text("Its API key is deleted from your keychain too.")
        }
    }

    private var services: some View {
        AISettingsCard {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("Services").font(AISettingsText.title)
                    Text("The AI panel uses the one chosen here, and sends it the area you're working on.")
                        .font(AISettingsText.note).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                Spacer()
                Menu("Add Service") {
                    ForEach(AIProviderKind.allCases, id: \.self) { kind in
                        Button(kind.title) { _ = store.add(kind) }
                    }
                }
                .controlSize(.small)
                .fixedSize()
            }
            if store.providers.isEmpty {
                Text("No services yet. Add one that you have an API key for, or a ComfyUI server running on this Mac.")
                    .font(AISettingsText.note).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            } else {
                VStack(spacing: 2) {
                    ForEach(store.providers) { row($0) }
                }
            }
        }
    }

    private func row(_ config: AIProviderConfig) -> some View {
        let chosen = store.selected?.id == config.id
        return HStack(spacing: 8) {
            Button {
                store.selectedID = config.id
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: chosen ? "checkmark.circle.fill" : "circle")
                        .foregroundStyle(chosen ? Color.accentColor : Color.secondary)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(Self.name(config)).font(AISettingsText.name)
                        Text(config.kind.title).font(AISettingsText.note).foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(chosen ? .isSelected : [])
            Button {
                removing = config
            } label: {
                Image(systemName: "minus.circle")
            }
            .buttonStyle(.borderless)
            .foregroundStyle(.secondary)
            .help("Remove this service")
            .accessibilityLabel("Remove \(Self.name(config))")
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(chosen ? CompositorAppearance.ink.opacity(0.07) : .clear, in: .rect(cornerRadius: 8))
    }

    private func details(_ config: AIProviderConfig) -> some View {
        AISettingsCard {
            VStack(alignment: .leading, spacing: 3) {
                Text(config.kind.title).font(AISettingsText.title)
                Text(config.kind.help).font(AISettingsText.note).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Divider()
            field("Name") {
                TextField("Name", text: text(\.name), prompt: Text(config.kind.title))
            }
            field("Base URL") {
                HStack(spacing: 6) {
                    TextField("Base URL", text: text(\.baseURL), prompt: Text(verbatim: config.kind.defaultBaseURL))
                    if config.baseURL != config.kind.defaultBaseURL {
                        Button {
                            text(\.baseURL).wrappedValue = config.kind.defaultBaseURL
                        } label: {
                            Image(systemName: "arrow.counterclockwise")
                        }
                        .buttonStyle(.borderless)
                        .help("Use the default address")
                    }
                }
            }
            if config.kind.usesModel {
                field("Model") {
                    TextField("Model", text: text(\.model), prompt: Text(verbatim: config.kind.defaultModel))
                }
            }
            field("API Key") {
                HStack(spacing: 6) {
                    SecureField("API Key", text: $keyDraft,
                                prompt: savedKey == nil ? Text("Paste your key") : Text("Paste a new key to replace it"))
                        .onSubmit(saveKey)
                    Button("Save", action: saveKey)
                        .disabled(keyDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    if savedKey != nil {
                        Button("Remove") {
                            AIKeychain.setKey(nil, for: config.id)
                            readSavedKey()
                        }
                    }
                }
            }
            Group {
                if let savedKey {
                    savedKey.isEmpty ? Text("A key is saved in your keychain.")
                        : Text("A key ending in “\(savedKey)” is saved in your keychain.")
                } else if config.kind.needsAPIKey {
                    Text("Paste your key and click Save. It's kept in your keychain, not with Compositor's settings.")
                } else {
                    Text("Optional: only for a server behind a proxy that asks for a key.")
                }
            }
            .font(AISettingsText.note)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func workflows(_ config: AIProviderConfig) -> some View {
        let workflow = config.workflows[workflowTask.rawValue] ?? ""
        return AISettingsCard {
            VStack(alignment: .leading, spacing: 3) {
                Text("Workflows").font(AISettingsText.title)
                Text("ComfyUI runs a workflow of yours for each job. In ComfyUI, choose Workflow › Export (API), then paste the file's contents here or load the file. Compositor fills in these placeholders:")
                    .font(AISettingsText.note).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            VStack(alignment: .leading, spacing: 3) {
                placeholder("{{image}}", "The picture, for a Load Image node: its MASK output is the area to change.")
                placeholder("{{mask}}", "The mask as a picture of its own, white where to change.")
                placeholder("{{prompt}}", "The prompt, inside a text.")
                placeholder("{{seed}}", "A new random seed for each run.")
                placeholder("{{width}} {{height}}", "The picture's size in pixels.")
                placeholder("{{count}}", "How many images are still wanted.")
            }
            Text("Write a number's placeholder in quotes, as in \"seed\": \"{{seed}}\": the quotes go when it's filled in, so the file stays valid JSON.")
                .font(AISettingsText.note).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            CompositorSegmentedPicker("Job", selection: $workflowTask, options: AIImageTask.allCases) { Text($0.title) }
            WorkflowEditor(text: Binding(get: { store.selected?.workflows[workflowTask.rawValue] ?? "" }, set: setWorkflow))
                .frame(height: 160)
                .background(CompositorAppearance.ink.opacity(0.05), in: .rect(cornerRadius: 8))
                .clipShape(.rect(cornerRadius: 8))
            HStack(alignment: .firstTextBaseline) {
                Group {
                    if let loadProblem {
                        Text(loadProblem).foregroundStyle(.red)
                    } else if workflow.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        Text("No workflow for \(workflowTask.title) yet.").foregroundStyle(.secondary)
                    } else if let problem = ComfyWorkflow.problem(in: workflow) {
                        Text(problem).foregroundStyle(.orange)
                    } else {
                        Text("Ready for \(workflowTask.title).").foregroundStyle(.secondary)
                    }
                }
                .font(AISettingsText.note)
                .fixedSize(horizontal: false, vertical: true)
                Spacer()
                Button("Paste") {
                    if let pasted = NSPasteboard.general.string(forType: .string) { setWorkflow(pasted) }
                }
                Button("Load…", action: loadWorkflow)
                Button("Clear") { setWorkflow("") }
                    .disabled(workflow.isEmpty)
            }
            .controlSize(.small)
        }
    }

    private func field<Content: View>(_ label: LocalizedStringKey, @ViewBuilder content: () -> Content) -> some View {
        HStack(spacing: 10) {
            Text(label).font(AISettingsText.name).frame(width: 72, alignment: .leading)
            content().textFieldStyle(.roundedBorder).labelsHidden()
        }
    }

    private func placeholder(_ token: String, _ meaning: LocalizedStringKey) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(verbatim: token).font(.system(size: 11, design: .monospaced)).frame(width: 128, alignment: .leading)
            Text(meaning).font(AISettingsText.note).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }

    /// One of the chosen service's settings, saved as it's typed.
    private func text(_ setting: WritableKeyPath<AIProviderConfig, String>) -> Binding<String> {
        Binding(get: { store.selected?[keyPath: setting] ?? "" }, set: { value in
            guard var config = store.selected else { return }
            config[keyPath: setting] = value
            store.update(config)
        })
    }

    private func setWorkflow(_ text: String) {
        guard var config = store.selected else { return }
        config.workflows[workflowTask.rawValue] = text.isEmpty ? nil : text
        store.update(config)
        loadProblem = nil
    }

    private func loadWorkflow() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        panel.message = String(localized: "Choose a workflow exported from ComfyUI with Workflow › Export (API).")
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            setWorkflow(try String(contentsOf: url, encoding: .utf8))
        } catch {
            loadProblem = error.localizedDescription
        }
    }

    private func saveKey() {
        guard let config = store.selected, !keyDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        AIKeychain.setKey(keyDraft, for: config.id)
        keyDraft = ""
        readSavedKey()
    }

    /// Only a long key shows its end: four characters of a short one would give too much of it away.
    private func readSavedKey() {
        guard let config = store.selected, let key = AIKeychain.key(for: config.id) else {
            savedKey = nil
            return
        }
        savedKey = key.count >= 16 ? String(key.suffix(4)) : ""
    }

    nonisolated private static func name(_ config: AIProviderConfig) -> String {
        let name = config.name.trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty ? config.kind.title : name
    }
}

private extension AIProviderKind {
    /// What the service is and where its key comes from, under its name in Settings.
    var help: String {
        switch self {
        case .openAI:
            String(localized: "OpenAI's Images API, or any service compatible with it. Get a key at platform.openai.com, or use the address and key your service gives you.")
        case .gemini:
            String(localized: "Google's Gemini image models. Get a key in Google AI Studio, at aistudio.google.com.")
        case .comfyUI:
            String(localized: "A ComfyUI server on this Mac or your network, running the workflows below. Start ComfyUI before using the AI panel.")
        case .stability:
            String(localized: "Stability AI's image editing: Erase to remove, Inpaint to fill and replace backgrounds, Outpaint to expand. Stability retired it at its own address; Comfy offers it at stability.comfy.org, with a Comfy API key from platform.comfy.org.")
        case .replicate:
            String(localized: "Runs an inpainting model on Replicate: its owner/name, or owner/name:version for a particular version. Get a key at replicate.com.")
        case .fal:
            String(localized: "Runs an inpainting model on fal, by its endpoint, such as fal-ai/flux-pro/v1/fill. Get a key at fal.ai.")
        }
    }

    /// ComfyUI's workflows choose their own models, and Stability has an endpoint for each job.
    var usesModel: Bool { self != .comfyUI && self != .stability }
}

/// A plain-text editor for a workflow's JSON. SwiftUI's own would turn typed quotes into curly ones, which JSON can't read.
private struct WorkflowEditor: NSViewRepresentable {
    @Binding var text: String

    func makeNSView(context: Context) -> NSScrollView {
        let scrollView = NSTextView.scrollableTextView()
        scrollView.drawsBackground = false
        guard let view = scrollView.documentView as? NSTextView else { return scrollView }
        view.delegate = context.coordinator
        view.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
        view.textColor = .labelColor
        view.isRichText = false
        view.allowsUndo = true
        view.isAutomaticQuoteSubstitutionEnabled = false
        view.isAutomaticDashSubstitutionEnabled = false
        view.isAutomaticTextReplacementEnabled = false
        view.isAutomaticSpellingCorrectionEnabled = false
        view.isContinuousSpellCheckingEnabled = false
        view.drawsBackground = false
        view.textContainerInset = NSSize(width: 4, height: 6)
        view.string = text
        return scrollView
    }

    func updateNSView(_ scrollView: NSScrollView, context: Context) {
        context.coordinator.text = $text
        guard let view = scrollView.documentView as? NSTextView, view.string != text else { return }
        view.string = text
    }

    func makeCoordinator() -> Coordinator { Coordinator(text: $text) }

    final class Coordinator: NSObject, NSTextViewDelegate {
        var text: Binding<String>
        init(text: Binding<String>) { self.text = text }

        func textDidChange(_ notification: Notification) {
            guard let view = notification.object as? NSTextView else { return }
            text.wrappedValue = view.string
        }
    }
}

/// The model Camera Raw's Clothes mask is made with: what it is for, whether it is on this Mac, and the only button that
/// fetches it.
struct SelfieModelCard: View {
    var download = SelfieModelDownload.shared

    var body: some View {
        AISettingsCard {
            VStack(alignment: .leading, spacing: 3) {
                Text("Clothes Mask").font(AISettingsText.title)
                Text("Camera Raw’s Clothes mask is made with a model from Google (MediaPipe Selfie Multiclass, 16 MB) that tells clothes from skin, hair and what is behind them. On a Mac whose macOS can’t find skin and hair by itself, it finds those too. It is downloaded only when you click Download, and then works on this Mac, without the internet.")
                    .font(AISettingsText.note).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: 8) {
                switch download.state {
                case .absent:
                    Text("Not downloaded").font(AISettingsText.name).foregroundStyle(.secondary)
                    Spacer()
                    Button("Download") { download.start() }
                case .downloading(let share):
                    ProgressView(value: share) { Text("Downloading…").font(AISettingsText.note).foregroundStyle(.secondary) }
                    Button("Cancel") { download.cancel() }
                case .ready:
                    Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                    Text("Downloaded, ready to use").font(AISettingsText.name)
                    Spacer()
                    Button("Delete") { download.delete() }
                        .help("Take the model off this Mac. It can be downloaded again")
                }
            }
            .controlSize(.small)
            if let problem = download.problem {
                Label(problem, systemImage: "exclamationmark.triangle").font(AISettingsText.note).fixedSize(horizontal: false, vertical: true)
            }
        }
        .onAppear { download.refresh() }
    }
}

/// The Settings window's three kinds of text, as its General page sets them: a card's title, a name, and a note.
private enum AISettingsText {
    static let title = Font.system(size: 13, weight: .semibold)
    static let name = Font.system(size: 13)
    static let note = Font.system(size: 11)
}

/// A card as the General page draws them.
private struct AISettingsCard<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            content
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(CompositorAppearance.ink.opacity(0.04), in: RoundedRectangle(cornerRadius: 12))
    }
}
