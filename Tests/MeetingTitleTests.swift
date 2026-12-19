import Core
import Fixtures
import Foundation
import Intelligence
import Persistence
import Testing

private actor TitleStore: MeetingRepository, NoteRepository, SummaryRepository, TranscriptRepository {
    var saved: Meeting?
    var fails = false
    func failWrites() { fails = true }
    func save(_ meeting: Meeting) throws {
        if fails { throw CocoaError(.fileWriteUnknown) }
        saved = meeting
    }
    func rename(id: UUID, to title: String) throws {
        if fails { throw CocoaError(.fileWriteUnknown) }
        saved = Meeting(id: id, title: title)
    }
    func meeting(id: UUID) -> Meeting? { saved }
    func setTemplate(id: UUID, to templateID: String) { saved?.templateID = templateID }
    func recent(limit: Int) -> [Meeting] { saved.map { [$0] } ?? [] }
    func delete(id: UUID) {}
    func save(_ note: Note) {}
    func notes(meetingID: UUID) -> [Note] { [] }
    func save(_ summary: MeetingSummary) {}
    func summary(meetingID: UUID) -> MeetingSummary? { nil }
    func segments(meetingID: UUID) -> [TranscriptSegment] { [] }
    func upsert(_ segments: [TranscriptSegment], meetingID: UUID) {}
}

@MainActor
struct TranscriptCorrectionTests {
    @Test func concurrentFixesKeepBothChanges() async throws {
        let db = try ScribeDatabase.inMemory()
        let meeting = Meeting(title: "Review")
        try await db.meetings.save(meeting)
        try await db.transcripts.upsert([
            .init(speaker: .me, text: "Ask Rowan and Sara.", start: 0, end: 1, isFinal: true)
        ], meetingID: meeting.id)
        var vocabulary = Vocabulary()
        let vm = try await MeetingViewModel.review(
            meeting, transcripts: db.transcripts, noteRepository: db.notes, summaries: db.summaries,
            qa: nil, summarizer: nil, meetings: db.meetings, learn: { try vocabulary.learn($0, heardAs: $1) })
        async let first: Void = vm.fix(.init(heard: "Rowan", suggestion: "Rohan"))
        async let second: Void = vm.fix(.init(heard: "Sara", suggestion: "Sarah"))
        _ = await (first, second)
        #expect(vm.transcript.segments.first?.text == "Ask Rohan and Sarah.")
        #expect(try await db.transcripts.segments(meetingID: meeting.id).first?.text == "Ask Rohan and Sarah.")
    }

    @Test func chatCannotChangeTranscriptWithoutApproval() async throws {
        let db = try ScribeDatabase.inMemory()
        let meeting = Meeting(title: "Review")
        try await db.meetings.save(meeting)
        try await db.transcripts.upsert([
            .init(speaker: .them, text: "Ask Rowan.", start: 0, end: 1, isFinal: true)
        ], meetingID: meeting.id)
        var vocabulary = Vocabulary()
        let vm = try await MeetingViewModel.review(
            meeting, transcripts: db.transcripts, noteRepository: db.notes, summaries: db.summaries,
            qa: QAEngine(llm: CorrectionLLM()), summarizer: nil, meetings: db.meetings,
            learn: { try vocabulary.learn($0, heardAs: $1) })
        await vm.ask("Who owns the task?")
        #expect(vocabulary.entries.isEmpty)
        #expect(try await db.transcripts.segments(meetingID: meeting.id).first?.text == "Ask Rowan.")
        let proposal = try #require(vm.proposedCorrections.first)
        await vm.fix(proposal)
        #expect(vocabulary.terms == ["Rohan"])
        #expect(vm.proposedCorrections.isEmpty)
        #expect(try await db.transcripts.segments(meetingID: meeting.id).first?.text == "Ask Rohan.")
    }

    @Test func openingLongMeetingLoadsNotesAndDropsStaleSuggestions() async throws {
        let db = try ScribeDatabase.inMemory()
        let meeting = Meeting(title: "Review")
        try await db.meetings.save(meeting)
        try await db.notes.save(Note(meetingID: meeting.id, text: "Confirm date", timestamp: 900))
        let segments = (0..<3000).map { i in
            TranscriptSegment(speaker: .me, text: "Discuss next steps.", start: Double(i), end: Double(i + 1), isFinal: true)
        }
        try await db.transcripts.upsert(segments, meetingID: meeting.id)
        try await db.summaries.save(MeetingSummary(
            meetingID: meeting.id, templateID: "general", overview: "Review",
            uncertainTerms: [.init(heard: "Rowan", suggestion: "Rohan")]))
        let vm = try await MeetingViewModel.review(
            meeting, transcripts: db.transcripts, noteRepository: db.notes, summaries: db.summaries,
            qa: nil, summarizer: nil, meetings: db.meetings)
        #expect(vm.notes.map(\.text) == ["Confirm date"])
        #expect(vm.transcript.segments == segments)
        #expect(vm.summary?.uncertainTerms.isEmpty == true)
    }

    @Test func onlyEditedSpellingIsAppliedAndLearned() async throws {
        let db = try ScribeDatabase.inMemory()
        let meeting = Meeting(title: "Review")
        try await db.meetings.save(meeting)
        try await db.transcripts.upsert([
            .init(speaker: .me, text: "Ask Rowan.", start: 0, end: 1, isFinal: true)
        ], meetingID: meeting.id)
        let mixed = UncertainTerm(heard: "Rowan", suggestion: "Probably Rohan based on the notes")
        try await db.summaries.save(MeetingSummary(
            meetingID: meeting.id, templateID: "general", overview: "Review", uncertainTerms: [mixed]))
        var vocabulary = Vocabulary()
        let vm = try await MeetingViewModel.review(
            meeting, transcripts: db.transcripts, noteRepository: db.notes, summaries: db.summaries,
            qa: nil, summarizer: nil, meetings: db.meetings, learn: { try vocabulary.learn($0, heardAs: $1) })
        var term = try #require(vm.summary?.uncertainTerms.first)
        #expect(term.explanation == mixed.suggestion)
        await vm.fix(term)
        #expect(vocabulary.entries.isEmpty)
        term.suggestion = "Rohan"
        await vm.fix(term)
        #expect(vocabulary.terms == ["Rohan"])
        #expect(try await db.transcripts.segments(meetingID: meeting.id).first?.text == "Ask Rohan.")
        #expect(try await db.summaries.summary(meetingID: meeting.id)?.uncertainTerms.isEmpty == true)
    }
}

private struct CorrectionLLM: LLMProvider {
    let id = "correction"
    let capabilities = LLMCapabilities()
    func complete(_ req: LLMRequest) -> AsyncThrowingStream<LLMDelta, Error> {
        AsyncThrowingStream { continuation in
            continuation.yield(.toolCall(.init(name: "correct_transcript", arguments: ["heard": "Rowan", "correct": "Rohan"])))
            continuation.finish()
        }
    }
}

@MainActor
struct MeetingTitleTests {
    @Test func savedTitleSurvivesReopeningFromSQLite() async throws {
        let database = try ScribeDatabase.inMemory()
        let meeting = Meeting(title: "Original", endedAt: Date(timeIntervalSince1970: 1_700_000_000))
        try await database.meetings.save(meeting)
        let segment = TranscriptSegment(speaker: .them, text: "Plan the billing migration.", start: 0, end: 1, isFinal: true)
        try await database.transcripts.upsert([segment], meetingID: meeting.id)
        let vm = try await MeetingViewModel.review(
            meeting, transcripts: database.transcripts, noteRepository: database.notes, summaries: database.summaries,
            qa: nil, summarizer: nil, meetings: database.meetings)
        var latest = meeting
        let updatedEnd = Date(timeIntervalSince1970: 1_700_000_060)
        latest.endedAt = updatedEnd
        latest.templateID = "planning"
        try await database.meetings.save(latest)
        vm.titleDraft = "Billing migration planning"
        await vm.saveTitle()

        let saved = try #require(try await database.meetings.meeting(id: meeting.id))
        let reopened = try await MeetingViewModel.review(
            saved, transcripts: database.transcripts, noteRepository: database.notes, summaries: database.summaries,
            qa: nil, summarizer: nil, meetings: database.meetings)
        #expect(vm.warnings.isEmpty)
        #expect(reopened.meeting.title == "Billing migration planning")
        #expect(reopened.titleDraft == "Billing migration planning")
        #expect(reopened.transcript.segments == [segment])
        #expect(reopened.meeting.endedAt == latest.endedAt)
        #expect(reopened.meeting.templateID == latest.templateID)
        #expect(try await database.library.entries().first?.meeting.title == "Billing migration planning")
    }

    @Test func savingDeletedMeetingDoesNotRecreateIt() async throws {
        let database = try ScribeDatabase.inMemory()
        let meeting = Meeting(title: "Original")
        try await database.meetings.save(meeting)
        let vm = try await MeetingViewModel.review(
            meeting, transcripts: database.transcripts, noteRepository: database.notes, summaries: database.summaries,
            qa: nil, summarizer: nil, meetings: database.meetings)
        try await database.meetings.delete(id: meeting.id)
        vm.titleDraft = "Unsaved title"
        await vm.saveTitle()
        #expect(try await database.meetings.meeting(id: meeting.id) == nil)
        #expect(!vm.warnings.isEmpty)
        #expect(vm.titleDraft == "Unsaved title")
        #expect(vm.meeting.title == "Original")
    }

    @Test func reviewNoteKeepsItsTranscriptTimestampWhenEdited() async throws {
        let db = try ScribeDatabase.inMemory()
        let meeting = Meeting(title: "Roadmap", endedAt: .now)
        try await db.meetings.save(meeting)
        let segment = TranscriptSegment(speaker: .them, text: "Review the estimate.", start: 25, end: 30, isFinal: true)
        try await db.transcripts.upsert([segment], meetingID: meeting.id)
        let vm = try await MeetingViewModel.review(
            meeting, transcripts: db.transcripts, noteRepository: db.notes, summaries: db.summaries,
            qa: nil, summarizer: LLMSummarizer(llm: EchoLLM()), meetings: db.meetings)
        vm.updateDraft("! Check estimate")
        await vm.commitDraft()
        var note = try #require(vm.notes.first)
        #expect(note.timestamp == 30)
        #expect(note.flagged)
        note.text = "Ask finance to check the estimate"
        await vm.update(note)
        let saved = try await db.notes.notes(meetingID: meeting.id)
        #expect(saved.map(\.id) == [note.id])
        #expect(saved.first?.text == note.text)
        #expect(saved.first?.timestamp == 30)
        #expect(try await db.summaries.summary(meetingID: meeting.id) == nil)
        await vm.regenerateSummary()
        let requested = try #require(try await db.summaries.summary(meetingID: meeting.id))
        #expect(requested.flagged.contains { $0.contains(note.text) })
        #expect(try await db.meetings.meeting(id: meeting.id)?.title == "Roadmap")
    }

    private func model(store: TitleStore) async throws -> MeetingViewModel {
        let meeting = Meeting(title: "Original")
        return try await MeetingViewModel.review(
            meeting, transcripts: store, noteRepository: store, summaries: store,
            qa: nil, summarizer: nil, meetings: store)
    }

    @Test func pastMeetingTitleChangesOnlyWhenSaved() async throws {
        let store = TitleStore()
        let vm = try await model(store: store)
        vm.titleDraft = "  Saved title  "
        #expect(vm.meeting.title == "Original")
        #expect(await store.saved == nil)
        await vm.saveTitle()
        #expect(vm.meeting.title == "Saved title")
        #expect(vm.titleDraft == "Saved title")
        #expect(await store.saved?.title == "Saved title")
        #expect(!vm.canSaveTitle)
    }

    @Test func failedSaveKeepsDraftAndOriginalTitle() async throws {
        let store = TitleStore()
        await store.failWrites()
        let vm = try await model(store: store)
        vm.titleDraft = "My title"
        await vm.saveTitle()
        #expect(vm.meeting.title == "Original")
        #expect(vm.titleDraft == "My title")
        #expect(vm.canSaveTitle)
        #expect(!vm.warnings.isEmpty)
    }

    @Test func blankTitleCannotBeSaved() async throws {
        let store = TitleStore()
        let vm = try await model(store: store)
        vm.titleDraft = " \n "
        #expect(!vm.canSaveTitle)
        await vm.saveTitle()
        #expect(await store.saved == nil)
        #expect(vm.meeting.title == "Original")
    }
}
