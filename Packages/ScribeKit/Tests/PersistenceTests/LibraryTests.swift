import Core
import Foundation
import GRDB
import Testing

@testable import Persistence

@Suite struct LibraryTests {
    let db = try! ScribeDatabase.inMemory()

    @Test func organizeExistingMeetingsWithoutChangingManualChoices() async throws {
        let folder = try await db.library.createFolder(named: "North Star")
        let prior = try await meeting("North Star weekly")
        try await db.library.move(meetingID: prior.id, toFolder: folder.id)
        let followUp = try await meeting("NorthStar signoff")
        let first = try await meeting("TMS sync: design")
        let second = try await meeting("TMS sync: delivery")
        let excluded = try await meeting("TMS sync: budget")
        try await db.library.move(meetingID: excluded.id, toFolder: nil)
        _ = try await meeting("Meeting · Dec 1, 2026 at 2:00 PM")
        _ = try await meeting("Meeting · Dec 2, 2026 at 2:00 PM")
        _ = try await meeting("West Star review")
        #expect(try await db.library.organizeUnfiled() == 3)
        let entries = try await db.library.entries()
        #expect(Set(entries.filter { $0.folderID == folder.id }.map(\.id)) == [prior.id, followUp.id])
        let created = try #require(try await db.library.folders().first { $0.name == "TMS" })
        #expect(Set(entries.filter { $0.folderID == created.id }.map(\.id)) == [first.id, second.id])
        #expect(try await db.library.organizeUnfiled() == 0)
    }

    private func meeting(_ title: String, at t: TimeInterval = 0) async throws -> Meeting {
        let m = Meeting(title: title, startedAt: Date(timeIntervalSince1970: t))
        try await db.meetings.save(m)
        return m
    }

    @Test func newGroupsIncludeSpacedVariantsButSkipConflictingTitles() async throws {
        for title in ["NorthStar kickoff", "NorthStar sync", "North Star review", "TMS weekly", "TMS planning",
                      "TMS and NorthStar"] {
            _ = try await meeting(title)
        }
        #expect(try await db.library.organizeUnfiled() == 5)
        #expect(try await db.library.organizeUnfiled() == 0)
        let unfiled = try await db.library.entries().filter { $0.folderID == nil }
        #expect(unfiled.map(\.meeting.title) == ["TMS and NorthStar"])
    }

    @Test func suggestionsGroupRelatedNotesAndRespectManualChoices() async throws {
        let first = try await meeting("Atlas kickoff")
        let second = try await meeting("Planning")
        try await db.notes.save(Note(meetingID: second.id, text: "Follow up with Atlas", timestamp: 0))
        let excluded = try await meeting("Atlas weekly")
        try await db.library.move(meetingID: excluded.id, toFolder: nil)
        try await db.meetings.save(excluded)
        let suggestions = try await db.library.folderSuggestions()
        let group = try #require(suggestions.first)
        #expect(group.name == "Atlas")
        let ids = Set(group.meetings.map(\.id))
        #expect(ids == [first.id, second.id])
        #expect(try await db.library.folders().isEmpty)
        let folder = try await db.library.createFolder(named: "Project Atlas", filing: ids)
        let entries = try await db.library.entries()
        #expect(Set(entries.filter { $0.folderID == folder.id }.map(\.id)) == ids)
        #expect(try await db.library.folderSuggestions().isEmpty)
    }

    @Test func staleReviewCannotOverrideAMoveOrCreateAPartialFolder() async throws {
        let first = try await meeting("Atlas review")
        let second = try await meeting("Atlas sync")
        let manual = try await db.library.createFolder(named: "Customers")
        try await db.library.move(meetingID: second.id, toFolder: manual.id)
        await #expect(throws: LibraryError.staleSuggestion) {
            try await db.library.createFolder(named: "Atlas", filing: [first.id, second.id])
        }
        #expect(try await db.library.folders().map(\.id) == [manual.id])
        let entries = try await db.library.entries()
        #expect(entries.first { $0.id == first.id }?.folderID == nil)
        #expect(entries.first { $0.id == second.id }?.folderID == manual.id)
    }

    @Test func previewsKeepMeetingsWithoutReadableSummariesInDateOrder() async throws {
        let older = try await meeting("No summary", at: 1)
        let summarized = try await meeting("Planning", at: 2)
        let malformed = try await meeting("Old import", at: 3)
        let overview = String(repeating: "é", count: 160)
        try await db.summaries.save(MeetingSummary(meetingID: summarized.id, templateID: "general", overview: overview + " more"))
        try await db.writer.write { db in
            try db.execute(sql: "INSERT INTO summary (meetingID, payload, createdAt) VALUES (?, ?, ?)",
                           arguments: [malformed.id, "not-json", Date.now])
        }
        let entries = try await db.library.entries()
        #expect(entries.map(\.id) == [malformed.id, summarized.id, older.id])
        #expect(entries.map(\.summaryPreview) == [nil, overview, nil])
    }

    @Test func librarySearchMatchesLiteralTextAcrossSavedFields() async throws {
        let first = try await meeting("CAFÉ review")
        let second = try await meeting("Planning")
        #expect(try await db.library.matchingMeetingIDs(" café ") == [first.id])
        try await db.library.setTags(["finance"], meetingID: first.id)
        try await db.notes.save(Note(meetingID: first.id, text: "10% discount", timestamp: 0))
        try await db.transcripts.upsert([
            .init(speaker: .them, text: "Approve the discount", start: 0, end: 2, isFinal: true, speakerName: "Ari"),
            .init(speaker: .me, text: "Unfinished", start: 2, end: 3, isFinal: false)
        ], meetingID: second.id)
        try await db.summaries.save(MeetingSummary(meetingID: second.id, templateID: "general",
                                                  overview: "Discount", actionItems: [.init(task: "Send invoice")]))
        #expect(try await db.library.matchingMeetingIDs("financ") == [first.id])
        #expect(try await db.library.matchingMeetingIDs("%") == [first.id])
        #expect(try await db.library.matchingMeetingIDs("discount") == [first.id, second.id])
        #expect(try await db.library.matchingMeetingIDs("approve the") == [second.id])
        #expect(try await db.library.matchingMeetingIDs("ARI") == [second.id])
        #expect(try await db.library.matchingMeetingIDs("invoice") == [second.id])
        #expect(try await db.library.matchingMeetingIDs("unfinished").isEmpty)
        #expect(try await db.library.matchingMeetingIDs("general").isEmpty)
    }

    @Test func foldersAreAlphabeticalAndUniqueIgnoringCase() async throws {
        _ = try await db.library.createFolder(named: "  sales ")
        _ = try await db.library.createFolder(named: "Hiring")
        #expect(try await db.library.folders().map(\.name) == ["Hiring", "sales"])
        await #expect(throws: LibraryError.duplicateFolderName("Sales")) { try await db.library.createFolder(named: "Sales") }
        await #expect(throws: LibraryError.emptyFolderName) { try await db.library.createFolder(named: "  ") }
    }

    @Test func renameRejectsDuplicates() async throws {
        let a = try await db.library.createFolder(named: "A")
        _ = try await db.library.createFolder(named: "B")
        try await db.library.renameFolder(id: a.id, to: "Customers")
        await #expect(throws: LibraryError.duplicateFolderName("b")) { try await db.library.renameFolder(id: a.id, to: "b") }
        #expect(try await db.library.folders().map(\.name) == ["B", "Customers"])
    }

    @Test func entriesCarryFolderAndTagsNewestFirst() async throws {
        let old = try await meeting("Old", at: 1)
        _ = try await meeting("New", at: 2)
        let folder = try await db.library.createFolder(named: "Sales")
        try await db.library.move(meetingID: old.id, toFolder: folder.id)
        try await db.library.setTags([" #acme", "Q4", "acme", ""], meetingID: old.id)

        let entries = try await db.library.entries()
        #expect(entries.map(\.meeting.title) == ["New", "Old"])
        #expect(entries[1].folderID == folder.id)
        #expect(entries[1].tags == ["acme", "Q4"])
        #expect(entries[0].folderID == nil && entries[0].tags.isEmpty)
    }

    @Test func resavingMeetingKeepsFolderAndTags() async throws {
        var m = try await meeting("M")
        let folder = try await db.library.createFolder(named: "Sales")
        try await db.library.move(meetingID: m.id, toFolder: folder.id)
        try await db.library.setTags(["acme"], meetingID: m.id)
        m.endedAt = .now
        m.title = "Renamed"
        try await db.meetings.save(m)

        let entry = try #require(try await db.library.entries().first)
        #expect(entry.meeting.title == "Renamed")
        #expect(entry.folderID == folder.id)
        #expect(entry.tags == ["acme"])
    }

    @Test func deletingFolderUnfilesItsMeetings() async throws {
        let m = try await meeting("M")
        let folder = try await db.library.createFolder(named: "Sales")
        try await db.library.move(meetingID: m.id, toFolder: folder.id)
        try await db.library.deleteFolder(id: folder.id)
        #expect(try await db.library.entries().first?.folderID == nil)
        #expect(try await db.library.folders().isEmpty)
    }

    @Test func deletingMeetingRemovesItsTags() async throws {
        let m = try await meeting("M")
        try await db.library.setTags(["acme"], meetingID: m.id)
        try await db.meetings.delete(id: m.id)
        let count = try await db.writer.read { try MeetingTagRecord.fetchCount($0) }
        #expect(count == 0)
    }

    @Test func upgradesExistingV1Database() async throws {
        let queue = try DatabaseQueue()
        try ScribeDatabase.migrator.migrate(queue, upTo: "v1")
        let m = Meeting(title: "From v1")
        try await queue.write { db in
            try db.execute(
                sql: "INSERT INTO meeting (id, title, startedAt, templateID) VALUES (?, ?, ?, ?)",
                arguments: [m.id, m.title, m.startedAt, m.templateID])
        }

        let upgraded = try ScribeDatabase(writer: queue)
        let entries = try await upgraded.library.entries()
        #expect(entries.map(\.meeting.title) == ["From v1"])
        #expect(entries.first?.folderID == nil)
        #expect(entries.first?.meeting.guestCoverageIssueAt == nil)
    }

    @Test func upgradingRecordedMeetingPreservesSavedContentsAndManualTitle() async throws {
        let queue = try DatabaseQueue()
        try ScribeDatabase.migrator.migrate(queue, upTo: "v4-guest-coverage")
        let start = Date(timeIntervalSince1970: 1_700_000_000)
        let meeting = Meeting(
            title: "Edited by hand", app: .zoom, startedAt: start, endedAt: start.addingTimeInterval(60),
            micAudioPath: "legacy/mic.m4a", systemAudioPath: "legacy/system.m4a", guestCoverageIssueAt: start)
        let note = Note(meetingID: meeting.id, text: "Check the quote", timestamp: 15, flagged: true, createdAt: start)
        let summary = MeetingSummary(meetingID: meeting.id, templateID: "general", overview: "Quote requested.", createdAt: start)
        try await queue.write { db in
            try MeetingRecord(meeting).insert(db)
            for (speaker, text, time) in [("me", "Can you send a quote?", 2), ("them", "Yes.", 10)] {
                try db.execute(
                    sql: "INSERT INTO segment (id, meetingID, speaker, text, start, end, isFinal) VALUES (?, ?, ?, ?, ?, ?, 1)",
                    arguments: [UUID(), meeting.id, speaker, text, time, time + 1])
            }
            try NoteRecord(note).insert(db)
            try SummaryRecord(meetingID: meeting.id, payload: summary, createdAt: start).insert(db)
            try db.execute(sql: "UPDATE summary SET payload = json_remove(payload, '$.uncertainTerms')")
        }

        let upgraded = try ScribeDatabase(writer: queue)
        #expect(try await upgraded.library.entries().first?.meeting == meeting)
        let turns = try await upgraded.transcripts.segments(meetingID: meeting.id)
        #expect(turns.map(\.speaker) == [.me, .them])
        #expect(turns.map(\.text) == ["Can you send a quote?", "Yes."])
        #expect(try await upgraded.notes.notes(meetingID: meeting.id) == [note])
        #expect(try await upgraded.summaries.summary(meetingID: meeting.id) == summary)
    }
}
