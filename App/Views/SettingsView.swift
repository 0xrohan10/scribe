import Core
import Intelligence
import Settings
import SwiftUI

struct SettingsView: View {
    @Bindable var model: AppModel
    @State private var visited: Set<SettingsTab> = []

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("Settings").font(Theme.pageTitle)
                Spacer()
                Picker("Settings category", selection: $model.settingsTab) {
                    Text("Connections").tag(SettingsTab.connections)
                    Text("AI & Search").tag(SettingsTab.ai)
                    Text("Vocabulary").tag(SettingsTab.vocabulary)
                    Text("About").tag(SettingsTab.about)
                }
                .labelsHidden().pickerStyle(.segmented).fixedSize()
            }
            .padding(.horizontal, 20)
            tabs
                .onChange(of: model.settingsTab, initial: true) { visited.insert(model.settingsTab) }
        }
        .frame(maxWidth: 720)
        .padding(.horizontal, 24)
        .padding(.vertical, 20)
        .frame(maxWidth: .infinity)
    }

    private var tabs: some View {
        ZStack {
            page(.connections) {
                hex
                CalendarSettingsSection(model: model.calendars)
                LinearSettings(store: model.linearKey)
            }
            page(.ai) {
                ProviderSection(
                    title: "Questions and summaries", registry: Providers.llm,
                    selection: Binding($model.settings.llmProviderID), allowsNone: false, model: model,
                    listModels: { d in
                        try await Providers.llm.make(id: d.id, config: model.settings.config(for: d, secrets: model.secrets)).availableModels()
                    })
                ProviderSection(
                    title: "Web search", registry: Providers.webSearch,
                    selection: $model.settings.webSearchProviderID, allowsNone: true, model: model)
                if model.settings.webSearchProviderID != nil {
                    ProviderSection(
                        title: "Only search when needed", registry: Providers.searchGate,
                        selection: $model.settings.searchGateProviderID, allowsNone: true, model: model)
                }
            }
            page(.vocabulary) { VocabularySection(vocabulary: $model.settings.vocabulary) }
            page(.about) { AboutSection() }
        }
        .formStyle(.grouped)
        .scrollContentBackground(.hidden)
        .font(.system(size: 13))
    }

    // Keep drafts and scroll positions without loading providers before the first visit.
    @ViewBuilder
    private func page(_ tab: SettingsTab, @ViewBuilder content: () -> some View) -> some View {
        let selected = model.settingsTab == tab
        if selected || visited.contains(tab) {
            Form(content: content)
                .disabled(!selected)
                .accessibilityHidden(!selected)
                .allowsHitTesting(selected)
                .opacity(selected ? 1 : 0)
        }
    }

    private var hex: some View {
        Section {
            Toggle("Import meetings from Hex", isOn: Binding(
                get: { model.settings.hexImportEnabledSince != nil },
                set: { model.settings.setHexImportEnabled($0) }))
            if model.settings.hexImportEnabledSince != nil {
                switch model.hexConnectionStatus {
                case .connecting: Text("Connecting to Hex…")
                case .connected: Label("Connected to Hex", systemImage: "checkmark.circle")
                case .retrying: Text("Retrying connection. Check that Hex is running from /Applications and its local API is on.")
                }
            }
        } header: {
            Label("Hex", systemImage: "waveform")
        } footer: {
            Text("Scribe imports meetings that start after you turn on import. Turning it off keeps saved meetings.")
        }
    }
}

private struct LinearSettings: View {
    let store: LinearKeyStore
    @State private var input = ""
    @State private var configured = false
    @State private var message: String?

    var body: some View {
        Section {
            HStack {
                SecureField(configured ? "Replace personal API key" : "Personal API key", text: $input)
                    .textFieldStyle(.roundedBorder)
                    .accessibilityIdentifier("linear.key")
                Button("Save") { update { try store.save(input) } }
                    .disabled(input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                if configured {
                    Button("Remove", role: .destructive) { update { try store.remove() } }
                }
            }
            if let message { Text(message).foregroundStyle(.red) }
        } header: {
            Label("Linear", systemImage: "square.stack")
        } footer: {
            Text(configured ? "Key saved. You can check the workspace before creating issues." :
                    "Use a CargoGrid or AutoVentures key with read and issue creation permissions.")
            Text("Scribe stores this key unencrypted in Application Support. Other apps running as you may read it.")
        }
        .onAppear { configured = store.isConfigured }
    }

    private func update(_ change: () throws -> Void) {
        do {
            try change()
            configured = store.isConfigured
            input = ""
            message = nil
        } catch {
            message = "Couldn't update the Linear key. Check the key and file permissions."
        }
    }
}

/// Lists a provider's current models for the model picker.
private typealias ModelLister = @MainActor (ProviderDescriptor) async throws -> [String]

private struct ProviderSection<P>: View {
    let title: String
    let registry: ProviderRegistry<P>
    @Binding var selection: String?
    let allowsNone: Bool
    @Bindable var model: AppModel
    /// Nil when the provider can't list its models.
    var listModels: ModelLister?

    var body: some View {
        Section(title) {
            Picker("Provider", selection: $selection) {
                if allowsNone { Text("None").tag(String?.none) }
                ForEach(registry.descriptors) { d in
                    Text(d.isAvailable ? d.displayName : "\(d.displayName) (unavailable)").tag(Optional(d.id)).disabled(!d.isAvailable)
                }
            }
            if let selection, let descriptor = registry.descriptor(id: selection) {
                ProviderFields(descriptor: descriptor, model: model, listModels: listModels).id(descriptor.id)
            }
        }
    }
}

private struct ProviderFields: View {
    let descriptor: ProviderDescriptor
    let model: AppModel
    let listModels: ModelLister?
    /// The key as saved in the Keychain, which SwiftUI can't observe.
    @State private var apiKey = ""
    @State private var customEndpoint: Bool

    init(descriptor: ProviderDescriptor, model: AppModel, listModels: ModelLister?) {
        self.descriptor = descriptor
        self.model = model
        self.listModels = listModels
        _customEndpoint = State(initialValue: model.settings.baseURLs[descriptor.id] != nil)
    }

    var body: some View {
        if descriptor.needsAPIKey || descriptor.needsBaseURL {
            CommitField(label: descriptor.needsAPIKey ? "API key" : "API key (optional)", secure: true, stored: apiKey) { value in
                try model.secrets.setSecret(value.isEmpty ? nil : value, for: descriptor.secretKey)
                apiKey = value
            }
            .onAppear { apiKey = model.secrets.secret(for: descriptor.secretKey) ?? "" }
        }
        if descriptor.needsBaseURL, let defaultURL = descriptor.defaultBaseURL {
            Toggle("Use a custom endpoint", isOn: $customEndpoint)
                .help("Connect to Ollama, LM Studio, OpenRouter or another compatible endpoint.")
                .onChange(of: customEndpoint) { _, on in if !on { model.settings.baseURLs[descriptor.id] = nil } }
            if customEndpoint {
                CommitField(
                    label: "Base URL", prompt: "http://localhost:11434/v1",
                    stored: model.settings.baseURLs[descriptor.id]?.absoluteString ?? ""
                ) { value in
                    guard let url = URL(string: value), ["http", "https"].contains(url.scheme), url.host() != nil else {
                        throw SettingsInputError("Enter a full URL, like http://localhost:11434/v1")
                    }
                    model.settings.baseURLs[descriptor.id] = url
                }
            } else {
                LabeledContent("Base URL", value: defaultURL.absoluteString)
            }
        }
        if let defaultModel = descriptor.defaultModel {
            let stored = Binding(
                get: { model.settings.models[descriptor.id] ?? "" },
                set: { model.settings.models[descriptor.id] = $0.isEmpty ? nil : $0 })
            if let listModels {
                ModelPicker(defaultModel: defaultModel, stored: stored) { try await listModels(descriptor) }
                    // Reload models after saving the API key or endpoint.
                    .id("\(apiKey)|\(model.settings.baseURLs[descriptor.id]?.absoluteString ?? "")")
            } else {
                CommitField(label: "Model", prompt: defaultModel, stored: stored.wrappedValue) { stored.wrappedValue = $0 }
            }
        }
    }
}

/// Picks from the provider's live model list, with a free-text fallback for anything it doesn't list.
private struct ModelPicker: View {
    let defaultModel: String
    @Binding var stored: String
    let load: @MainActor () async throws -> [String]
    @State private var models: [String]?
    @State private var loadError: String?
    @State private var custom = false

    private static let customTag = "\u{0}custom"

    var body: some View {
        if loadError == nil {
            LabeledContent("Model") {
                HStack {
                    if let models {
                        Picker("Model", selection: Binding(
                            get: { custom ? Self.customTag : stored },
                            set: { value in
                                custom = value == Self.customTag
                                if !custom { stored = value }
                            }
                        )) {
                            Text("Default (\(defaultModel))").tag("")
                            Divider()
                            ForEach(models, id: \.self) { Text($0).tag($0) }
                            Divider()
                            Text("Custom…").tag(Self.customTag)
                        }
                        .labelsHidden()
                        .accessibilityIdentifier("model.picker")
                    } else {
                        ProgressView().controlSize(.small)
                        Text("Loading models…").foregroundStyle(.secondary)
                    }
                }
            }
            .task {
                guard models == nil else { return }
                do {
                    let list = try await load()
                    models = list
                    custom = !stored.isEmpty && !list.contains(stored)
                } catch LLMError.http(let status, _) {
                    loadError = switch status {
                    case 401, 403: "Check your API key and model access."
                    case 429: "Too many requests. Try again later."
                    default: "Check your provider and endpoint (HTTP \(status))."
                    }
                } catch is CancellationError {
                    return
                } catch {
                    loadError = error.localizedDescription
                }
            }
        }
        if custom || loadError != nil {
            CommitField(label: custom ? "Custom model" : "Model", prompt: defaultModel, stored: stored) { stored = $0 }
        }
        if let loadError {
            Text("Couldn't load models. \(loadError) You can enter a model name manually.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }
}

private struct SettingsInputError: LocalizedError {
    let errorDescription: String?
    init(_ message: String) { errorDescription = message }
}

/// Saves the field on Save or Return and shows whether the displayed value is saved.
private struct CommitField: View {
    let label: String
    var prompt = ""
    var secure = false
    let stored: String
    let save: (String) throws -> Void
    @State private var draft = ""
    @State private var initialized = false
    @State private var error: String?

    private var isDirty: Bool { draft.trimmingCharacters(in: .whitespacesAndNewlines) != stored }

    var body: some View {
        LabeledContent(label) {
            HStack {
                Group {
                    if secure {
                        SecureField(label, text: $draft, prompt: Text(prompt))
                    } else {
                        TextField(label, text: $draft, prompt: Text(prompt))
                    }
                }
                .textFieldStyle(.roundedBorder)
                .labelsHidden()
                .onSubmit(commit)
                Group {
                    if isDirty {
                        Button("Save", action: commit).buttonStyle(.borderedProminent)
                    } else if !stored.isEmpty {
                        Label("Saved", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                    }
                }
                .frame(width: 70, alignment: .leading)
            }
        }
        .onAppear {
            guard !initialized else { return }
            initialized = true
            draft = stored
        }
        .onChange(of: stored) { _, new in draft = new }
        .onChange(of: draft) { error = nil }
        if let error {
            Text(error).font(.caption).foregroundStyle(.red)
        }
    }

    private func commit() {
        let value = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        do {
            try save(value)
            draft = value
        } catch {
            self.error = error.localizedDescription
        }
    }
}

/// Custom spellings and transcript corrections.
private struct VocabularySection: View {
    @Binding var vocabulary: Vocabulary
    @State private var term = ""
    @State private var heardAs = ""
    @State private var error: String?

    var body: some View {
        Section {
            HStack {
                TextField("Word or name", text: $term, prompt: Text("Word or name"))
                TextField("Often written as (optional)", text: $heardAs, prompt: Text("Often written as (optional)"))
                Button("Add", action: add)
                    .disabled(term.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            .textFieldStyle(.roundedBorder)
            .labelsHidden()
            .onSubmit(add)
            .onChange(of: term) { error = nil }
            .onChange(of: heardAs) { error = nil }
            if let error {
                Text(error).font(.caption).foregroundStyle(.red)
            }
            ForEach(vocabulary.entries.reversed()) { entry in
                HStack {
                    Text(entry.term)
                    if let heardAs = entry.heardAs {
                        Text("also written as \"\(heardAs)\"").foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("Remove", systemImage: "minus.circle") { vocabulary.entries.removeAll { $0.id == entry.id } }
                        .labelStyle(.iconOnly)
                        .buttonStyle(.borderless)
                }
            }
        } header: {
            Text("Vocabulary")
        } footer: {
            Text("Add names and terms to guide AI spelling. Saving an alternate spelling leaves transcripts unchanged.")
        }
    }

    private func add() {
        do {
            let entry = try vocabulary.validated(VocabularyEntry(term: term, heardAs: heardAs))
            vocabulary.entries.append(entry)
            term = ""
            heardAs = ""
        } catch {
            self.error = error.localizedDescription
        }
    }
}

private struct AboutSection: View {
    private let info = Bundle.main.infoDictionary ?? [:]

    var body: some View {
        Section("About") {
            // ScribeVersion and ScribeGitSHA are stamped into the built Info.plist by scripts/stamp-version.sh.
            LabeledContent("Version") {
                Text("\(info["ScribeVersion"] as? String ?? "?") (\(info["CFBundleVersion"] as? String ?? "?"))")
                    .textSelection(.enabled)
            }
            LabeledContent("Commit") {
                Text(info["ScribeGitSHA"] as? String ?? "unknown")
                    .monospaced()
                    .textSelection(.enabled)
            }
        }
    }
}
