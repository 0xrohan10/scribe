import Core
import Foundation
import Intelligence
import Notes
import Observation

struct ChatMessage: Identifiable, Equatable {
    enum Role { case user, assistant }
    let id = UUID()
    let role: Role
    var text: String
    var activity: String?
    var sources: [WebSource] = []
    var isStreaming = false
    var error: String?
}

/// Review state for a saved meeting.
@MainActor @Observable
final class MeetingViewModel: Identifiable {
    let id: UUID
    private(set) var meeting: Meeting
    private(set) var transcript = Transcript()
    var showSummary = true
    private(set) var notes: [Note] = []
    private(set) var draft = NoteDraft()
    private var isSavingNote = false
    private(set) var messages: [ChatMessage] = []
    private(set) var proposedCorrections: [UncertainTerm] = []
    @ObservationIgnored private var pendingCorrection: Task<Void, Never>?
    private(set) var summary: MeetingSummary?
    private(set) var isRegenerating = false
    var titleDraft: String
    private(set) var isSavingTitle = false
    var warnings: [String] = []
    /// The note whose moment the transcript is showing.
    var focusedNote: Note?

    @ObservationIgnored private let notesController: NotesController
    @ObservationIgnored private let qa: QAEngine?
    @ObservationIgnored private let summarizer: LLMSummarizer?
    @ObservationIgnored private let summaries: any SummaryRepository
    @ObservationIgnored private let meetings: any MeetingRepository
    @ObservationIgnored private let transcripts: any TranscriptRepository
    /// Saves a correction to the user's vocabulary. Without one, the chat can't fix the transcript.
    @ObservationIgnored private let learn: (@MainActor (_ term: String, _ heardAs: String) throws -> VocabularyEntry)?
    var canSummarize: Bool { summarizer != nil && !transcript.isEmpty && !isRegenerating }
    var canAsk: Bool { qa != nil }
    var canCorrect: Bool { learn != nil }

    private init(
        meeting: Meeting, notes: NotesController, qa: QAEngine?, summarizer: LLMSummarizer?,
        summaries: any SummaryRepository, transcripts: any TranscriptRepository, meetings: any MeetingRepository,
        learn: (@MainActor (_ term: String, _ heardAs: String) throws -> VocabularyEntry)?
    ) {
        self.id = meeting.id
        self.meeting = meeting
        self.titleDraft = meeting.title
        self.notesController = notes
        self.qa = qa
        self.summarizer = summarizer
        self.summaries = summaries
        self.meetings = meetings
        self.transcripts = transcripts
        self.learn = learn
    }

    /// Loads a finished meeting for review.
    static func review(
        _ meeting: Meeting, transcripts: any TranscriptRepository, noteRepository: any NoteRepository, summaries: any SummaryRepository,
        qa: QAEngine?, summarizer: LLMSummarizer?, meetings: any MeetingRepository,
        learn: (@MainActor (_ term: String, _ heardAs: String) throws -> VocabularyEntry)? = nil
    ) async throws -> MeetingViewModel {
        let notes = NotesController(meetingID: meeting.id, repository: noteRepository)
        let vm = MeetingViewModel(
            meeting: meeting, notes: notes, qa: qa, summarizer: summarizer, summaries: summaries, transcripts: transcripts, meetings: meetings,
            learn: learn)
        vm.transcript = Transcript(segments: try await transcripts.segments(meetingID: meeting.id))
        vm.notes = try await notes.load()
        vm.summary = try await summaries.summary(meetingID: meeting.id)
        if let terms = vm.summary?.uncertainTerms {
            vm.summary?.uncertainTerms = UncertainTerm.recommendations(terms, in: vm.transcript)
        }
        return vm
    }

    var canSaveTitle: Bool {
        !isSavingTitle
            && !titleDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && titleDraft != meeting.title
    }

    func saveTitle() async {
        guard canSaveTitle else { return }
        let draft = titleDraft
        let title = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        isSavingTitle = true
        defer { isSavingTitle = false }
        do {
            try await meetings.rename(id: id, to: title)
            meeting.title = title
            if titleDraft == draft { titleDraft = title }
        } catch {
            warnings.append("Couldn't save title: \(error.localizedDescription)")
        }
    }

    func setTemplate(_ id: String) {
        meeting.templateID = id
        Task {
            do { try await meetings.setTemplate(id: meeting.id, to: id) }
            catch { warnings.append("Couldn't save template: \(error.localizedDescription)") }
        }
    }

    func regenerateSummary() async {
        guard let summarizer, !transcript.isEmpty, !isRegenerating else { return }
        isRegenerating = true
        defer { isRegenerating = false }
        do {
            let s = try await summarizer.summarize(meeting: meeting, transcript: transcript, notes: notes)
            try await summaries.save(s)
            summary = s
        } catch {
            warnings.append("Summary failed: \(error.localizedDescription)")
        }
    }

    // MARK: Uncertain terms

    /// Applies the model's suggestion for a word it thinks was misheard, like a correction made in chat.
    func fix(_ term: UncertainTerm) async {
        guard !term.suggestion.isEmpty else { return }
        let previous = pendingCorrection
        let task = Task {
            await previous?.value
            await applyCorrection(term)
        }
        pendingCorrection = task
        await task.value
    }

    private func applyCorrection(_ term: UncertainTerm) async {
        guard term.changes(transcript) else {
            await resolve(term)
            return
        }
        do {
            try await correct(term.heard, to: term.suggestion)
            await resolve(term)
        } catch {
            warnings.append("Couldn't fix \"\(term.heard)\": \(error.localizedDescription)")
        }
    }

    func dismiss(_ term: UncertainTerm) async {
        await resolve(term)
    }

    func dismissProposal(_ term: UncertainTerm) {
        proposedCorrections.removeAll { $0 == term }
    }

    /// Removes all suggestions for these words from the summary.
    private func resolve(_ term: UncertainTerm) async {
        proposedCorrections.removeAll { $0.heard.lowercased() == term.heard.lowercased() }
        guard var s = summary else { return }
        s.uncertainTerms.removeAll { $0.heard.lowercased() == term.heard.lowercased() }
        guard summary != s else { return }
        summary = s
        do {
            try await summaries.save(s)
        } catch {
            warnings.append("Couldn't save summary: \(error.localizedDescription)")
        }
    }

    // MARK: Notes

    func updateDraft(_ text: String) {
        draft.update(text, now: focusedNote?.timestamp ?? transcript.duration)
    }

    func commitDraft() async {
        guard !isSavingNote else { return }
        isSavingNote = true
        defer { isSavingNote = false }
        do {
            let pending = draft
            try await notesController.commit(pending)
            if draft == pending { draft.reset() }
            notes = await notesController.notes
        } catch {
            warnings.append("Couldn't save note: \(error.localizedDescription)")
        }
    }

    func update(_ note: Note) async {
        guard note.meetingID == id, !note.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        do {
            try await notesController.update(note)
            notes = await notesController.notes
            if focusedNote?.id == note.id { focusedNote = note }
        } catch {
            warnings.append("Couldn't save note: \(error.localizedDescription)")
        }
    }

    func toggleFlag(_ note: Note) async {
        do {
            _ = try await notesController.toggleFlag(note.id)
            notes = await notesController.notes
        } catch {
            warnings.append("Couldn't update note: \(error.localizedDescription)")
        }
    }

    func delete(_ note: Note) async {
        do {
            try await notesController.delete(note.id)
            notes = await notesController.notes
            if focusedNote?.id == note.id { focusedNote = nil }
        } catch {
            warnings.append("Couldn't delete note: \(error.localizedDescription)")
        }
    }

    // MARK: Q&A

    func ask(_ question: String) async {
        guard let qa, !question.trimmingCharacters(in: .whitespaces).isEmpty else { return }
        let history = messages.filter { $0.error == nil && !$0.text.isEmpty }.suffix(10).map {
            LLMMessage(role: $0.role == .user ? .user : .assistant, content: $0.text)
        }
        messages.append(ChatMessage(role: .user, text: question))
        messages.append(ChatMessage(role: .assistant, text: "", isStreaming: true))
        let index = messages.count - 1

        do {
            for try await delta in qa.answer(question, transcript: transcript, now: transcript.duration, history: Array(history), correct: corrector) {
                switch delta {
                case .text(let t):
                    messages[index].text += t
                    messages[index].activity = nil
                case .activity(let a): messages[index].activity = a
                case .sources(let s): messages[index].sources += s
                case .done, .toolCall: break
                }
            }
        } catch {
            messages[index].error = error.localizedDescription
        }
        messages[index].isStreaming = false
        messages[index].activity = nil
    }

    private var corrector: QAEngine.Corrector? {
        guard learn != nil else { return nil }
        return { [weak self] heard, term in
            guard let self else { throw CancellationError() }
            return try await self.proposeCorrection(heard, to: term)
        }
    }

    private func proposeCorrection(_ heard: String, to term: String) throws -> String {
        var vocabulary = Vocabulary()
        let entry = try vocabulary.learn(term, heardAs: heard)
        let proposal = UncertainTerm(heard: entry.heardAs ?? heard, suggestion: entry.term)
        guard proposal.changes(transcript) else { return "No matching text in this transcript." }
        if !proposedCorrections.contains(proposal) { proposedCorrections.append(proposal) }
        return "Review the proposed correction before applying it."
    }

    private func correct(_ heard: String, to term: String) async throws {
        guard let learn else { throw CancellationError() }
        let entry = try learn(term, heard)
        var corrected = transcript
        let changed = corrected.correct(with: Vocabulary(entries: [entry]))
        try await transcripts.upsert(changed.filter(\.isFinal), meetingID: meeting.id)
        transcript = corrected
    }
}

extension MeetingSummary {
    var markdown: String {
        func section(_ title: String, _ items: [String]) -> String {
            items.isEmpty ? "" : "\n## \(title)\n" + items.map { "- \($0)" }.joined(separator: "\n") + "\n"
        }
        let actions = actionItems.map { item in
            [item.owner.map { "**\($0)**: " }, item.task, item.due.map { " (due \($0))" }].compactMap { $0 }.joined()
        }
        return "## Overview\n\(overview)\n" + section("Flagged", flagged) + section("Decisions", decisions)
            + section("Action items", actions) + section("Open questions", openQuestions)
    }
}
