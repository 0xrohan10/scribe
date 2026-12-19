import AppKit
import Core
import Intelligence
import Observation
import Persistence
import Settings

/// What the main window shows beside the sidebar.
enum Route: Hashable {
    case library
    case libraryQuestions
    case todos
    case upcoming
    case meeting
    case settings
}

enum HexConnectionStatus {
    case connecting, connected, retrying
}

enum SettingsTab {
    case connections, ai, vocabulary, about
}

/// Owns the stores, configures providers, and manages meeting state.
@MainActor @Observable
final class AppModel {
    var settings: AppSettings {
        didSet {
            settingsStore.save(settings)
            if settings.hexImportEnabledSince != oldValue.hexImportEnabledSince, allowsHexImport {
                configureHexImport()
            }
        }
    }
    private(set) var hexConnectionStatus: HexConnectionStatus = .connecting
    private(set) var shown: MeetingViewModel?
    var route: Route = .library
    var settingsTab: SettingsTab = .connections
    private(set) var recentMeetings: [Meeting] = []
    var lastError: String?

    let secrets: any SecretStore
    let linearKey: LinearKeyStore
    let library: LibraryModel
    let todos: TodosModel
    let calendars: CalendarModel
    let libraryQuestions = LibraryQuestionsModel()
    @ObservationIgnored private let settingsStore: SettingsStore
    @ObservationIgnored private let database: ScribeDatabase
    @ObservationIgnored private let legacyRecordings: URL?
    @ObservationIgnored private var hexImportTask: Task<Void, Never>?
    @ObservationIgnored private let allowsHexImport: Bool
    @ObservationIgnored private let mainWindow = MainWindowController()
    @ObservationIgnored private var llmOverride: (any LLMProvider)?

    init() {
        allowsHexImport = true
        let support = URL.applicationSupportDirectory.appending(path: "Scribe", directoryHint: .isDirectory)
        secrets = KeychainSecretStore()
        linearKey = LinearKeyStore(directory: support.appending(path: "Linear"))
        calendars = CalendarModel(secrets: secrets)
        settingsStore = SettingsStore()
        settings = settingsStore.load()
        legacyRecordings = support.appending(path: "Recordings", directoryHint: .isDirectory)
        do {
            database = try ScribeDatabase(url: support.appending(path: "scribe.sqlite"))
        } catch {
            database = try! ScribeDatabase.inMemory()
            lastError = "Couldn't open the database, so nothing will be saved: \(error.localizedDescription)"
        }
        library = LibraryModel(repository: database.library)
        todos = TodosModel(repository: database.todos)

        configureHexImport()
        Task { await refreshRecent() }
    }

    #if DEBUG
    /// Uses in-memory stores for screenshots without Hex, Keychain, or saved settings.
    init(preview settings: AppSettings, secrets: any SecretStore, database: ScribeDatabase) {
        allowsHexImport = false
        let defaults = UserDefaults(suiteName: "scribe.preview")!
        defaults.removePersistentDomain(forName: "scribe.preview")
        self.secrets = secrets
        linearKey = LinearKeyStore(directory: URL.temporaryDirectory.appending(path: UUID().uuidString))
        calendars = CalendarModel(secrets: secrets, defaults: defaults)
        settingsStore = SettingsStore(defaults: defaults)
        self.settings = settings
        self.database = database
        library = LibraryModel(repository: database.library)
        todos = TodosModel(repository: database.todos)
        legacyRecordings = nil
    }

    /// Sets the main window's content for screenshots without opening the window.
    func display(_ vm: MeetingViewModel?, route: Route) {
        shown = vm
        self.route = route
    }

    convenience init(
        uiTesting settings: AppSettings, secrets: any SecretStore, database: ScribeDatabase,
        llm: any LLMProvider
    ) {
        self.init(preview: settings, secrets: secrets, database: database)
        llmOverride = llm
        Task { await refreshRecent() }
    }
    #endif

    deinit {
        hexImportTask?.cancel()
    }

    private func configureHexImport() {
        let previous = hexImportTask
        previous?.cancel()
        hexConnectionStatus = .connecting
        let enabledSince = settings.hexImportEnabledSince
        hexImportTask = Task { [weak self, database] in
            await previous?.value
            guard !Task.isCancelled, let enabledSince else { return }
            await HexMeetingImporter(database: database).run(enabledSince: enabledSince, onConnectionChange: { @MainActor [weak self] connected in
                guard let self, self.settings.hexImportEnabledSince == enabledSince, !Task.isCancelled else { return }
                self.hexConnectionStatus = connected ? .connected : .retrying
            }) { [weak self] in
                await self?.refreshRecent()
            }
        }
    }

    func showWindow() {
        mainWindow.show(app: self)
    }

    func showLibrary(_ filter: LibraryFilter = .all) {
        library.selection = filter
        route = .library
        showWindow()
    }

    func showSettings(_ tab: SettingsTab = .connections) {
        // Rebuild the meeting's AI clients on its next open, using the saved settings and keys.
        shown = nil
        settingsTab = tab
        route = .settings
        showWindow()
    }

    func showLibraryQuestions() {
        route = .libraryQuestions
        showWindow()
    }

    func showTodos() {
        route = .todos
        showWindow()
    }

    func openTodoSource(_ item: TodoItem) {
        guard let id = item.meetingID else { return }
        Task {
            do {
                guard let meeting = try await database.meetings.meeting(id: id) else {
                    todos.lastError = "That meeting has been deleted. The todo is still saved."
                    await todos.reload()
                    return
                }
                openPast(meeting)
            } catch { todos.lastError = error.localizedDescription }
        }
    }

    func askMeetings(_ question: String) {
        libraryQuestions.ask(question) {
            let llm = try llmOverride ?? makeProvider(Providers.llm, id: settings.llmProviderID)
            return MeetingLibraryQA(llm: llm, search: database.meetingSearch, vocabulary: settings.vocabulary.terms)
        }
    }

    func openEvidence(_ source: MeetingEvidence) {
        libraryQuestions.sourceError = nil
        Task {
            do {
                guard let meeting = try await database.meetings.meeting(id: source.meeting.id) else {
                    libraryQuestions.sourceError = "That meeting has been deleted."
                    return
                }
                openPast(meeting)
            } catch {
                libraryQuestions.sourceError = "Couldn't open the source: \(error.localizedDescription)"
            }
        }
    }

    private func show(_ vm: MeetingViewModel) {
        shown = vm
        route = .meeting
        showWindow()
    }

    func openPast(_ meeting: Meeting, showTranscript: Bool = false) {
        if let shown, shown.id == meeting.id {
            shown.showSummary = !showTranscript
            show(shown)
            return
        }
        Task {
            do {
                guard let saved = try await database.meetings.meeting(id: meeting.id) else { return }
                let llm = makeLLM()
                let vm = try await MeetingViewModel.review(
                    saved, transcripts: database.transcripts, noteRepository: database.notes, summaries: database.summaries,
                    qa: llm.map(makeQA), summarizer: llm.map(makeSummarizer), meetings: database.meetings, learn: learnCorrection)
                vm.showSummary = !showTranscript
                show(vm)
            } catch {
                lastError = error.localizedDescription
            }
        }
    }

    /// Deletes a finished meeting and its transcript, notes, summary, and old audio files.
    func deleteMeeting(_ meeting: Meeting) {
        NSApp.activate()
        let alert = NSAlert()
        alert.messageText = "Delete \"\(meeting.title)\"?"
        alert.informativeText = "This deletes the transcript, notes, summary, and any old audio recordings. Scribe keeps the todos without a meeting link. You can't undo this."
        alert.alertStyle = .warning
        alert.addButton(withTitle: "Delete").hasDestructiveAction = true
        alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn else { return }

        Task {
            do {
                try await database.meetings.delete(id: meeting.id)
                calendars.removeTranscriptLinks(to: meeting.id)
                if let directory = legacyRecordings?.appending(path: meeting.id.uuidString),
                   FileManager.default.fileExists(atPath: directory.path) {
                    try FileManager.default.removeItem(at: directory)
                }
            } catch {
                lastError = "Couldn't delete the meeting: \(error.localizedDescription)"
            }
            if shown?.id == meeting.id {
                shown = nil
                route = .library
            }
            await refreshRecent()
        }
    }

    func refreshRecent() async {
        recentMeetings = (try? await database.meetings.recent(limit: 15)) ?? []
        await library.reload()
        await todos.reload()
    }

    // MARK: Helpers

    private func makeProvider<P>(_ registry: ProviderRegistry<P>, id: String) throws -> P {
        guard let descriptor = registry.descriptor(id: id) else { throw ProviderError.unknownProvider(id) }
        return try registry.make(id: id, config: settings.config(for: descriptor, secrets: secrets))
    }

    func makeLLM() -> (any LLMProvider)? {
        llmOverride ?? (try? makeProvider(Providers.llm, id: settings.llmProviderID))
    }

    var linearLinks: LinearLinks { LinearLinks(database: database) }

    func makeLinearService() throws -> any LinearService {
        #if DEBUG
        if UITestingMode.directory != nil { return TestLinearService() }
        #endif
        return LinearClient(apiKey: try linearKey.load())
    }

    private func makeQA(_ llm: any LLMProvider) -> QAEngine {
        // Use the AI provider's search if the search provider lacks valid settings, such as an API key.
        let webSearch = settings.webSearchProviderID.flatMap { try? makeProvider(Providers.webSearch, id: $0) }
        let searchGate = settings.searchGateProviderID.flatMap { try? makeProvider(Providers.searchGate, id: $0) }
        return QAEngine(llm: llm, webSearch: webSearch, searchGate: searchGate, vocabulary: settings.vocabulary.terms)
    }

    /// Saves corrections from a meeting's chat in Settings ▸ Vocabulary.
    private func learnCorrection(term: String, heardAs: String) throws -> VocabularyEntry {
        try settings.vocabulary.learn(term, heardAs: heardAs)
    }

    private func makeSummarizer(_ llm: any LLMProvider) -> LLMSummarizer {
        LLMSummarizer(llm: llm, vocabulary: settings.vocabulary.terms)
    }
}
