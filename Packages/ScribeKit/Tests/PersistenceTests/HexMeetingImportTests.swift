import Core
import Foundation
import GRDB
import Testing

@testable import Persistence

@Suite struct HexMeetingImportTests {
    private let id = "synthetic-hex-123"
    private let payload = """
        {"version":1,"meeting":{"id":"synthetic-hex-123","title":"Fixture","timestamp_ms":1700000000500,
        "duration_ms":4500,"status":"complete","application":"Test call","transcript_source":"final","speakers":[{"id":"guest-1","name":"Guest"}]},"entries":[
        {"source":"microphone","start_ms":250,"end_ms":750,"text":"One"},
        {"source":"system","speaker":"guest-1","start_ms":1500,"end_ms":3200,"text":"Two"}]}
        """

    @Test func newImportsUseUniqueFolderMatchesAndNeverRefileOnRetry() async throws {
        let db = try ScribeDatabase.inMemory()
        let folder = try await db.library.createFolder(named: "Project Atlas")
        let first = Meeting(title: "Atlas kickoff")
        try await db.meetings.save(first)
        try await db.library.move(meetingID: first.id, toFolder: folder.id)
        let data = payload.replacingOccurrences(of: "Fixture", with: "Atlas engineering review")
        let show = try JSONDecoder().decode(HexMeetingShow.self, from: Data(data.utf8))
        #expect(try await db.importHexMeeting(show, expectedID: id))
        let imported = try #require(try await db.library.entries().first { $0.id != first.id })
        #expect(try await db.library.entries().filter(\.hasTranscript).map(\.id) == [imported.id])
        #expect(imported.folderID == folder.id)
        try await db.library.move(meetingID: imported.id, toFolder: nil)
        #expect(try await !db.importHexMeeting(show, expectedID: id))
        #expect(try await db.library.entries().first { $0.id == imported.id }?.folderID == nil)
    }

    @Test func recurringTopicAndNamedSpeakerConnectDifferentTitles() async throws {
        let db = try ScribeDatabase.inMemory()
        let folder = try await db.library.createFolder(named: "Atlas")
        let prior = Meeting(title: "Atlas kickoff")
        try await db.meetings.save(prior)
        try await db.library.move(meetingID: prior.id, toFolder: folder.id)
        try await db.transcripts.upsert([
            .init(speaker: .them, text: "Welcome", start: 0, end: 1, isFinal: true, speakerName: "Jamie")
        ], meetingID: prior.id)
        let data = payload.replacingOccurrences(of: "Guest", with: "Jamie")
            .replacingOccurrences(of: "One", with: "Discuss Atlas")
            .replacingOccurrences(of: "Two", with: "Approve Atlas")
        let show = try JSONDecoder().decode(HexMeetingShow.self, from: Data(data.utf8))
        #expect(try await db.importHexMeeting(show, expectedID: id))
        let imported = try #require(try await db.library.entries().first { $0.id != prior.id })
        #expect(imported.folderID == folder.id)
    }

    @Test(arguments: ["Atlas Nimbus", "Weekly sync", "Atlasian review"])
    func conflictingGenericAndPartialMatchesStayUnfiled(title: String) async throws {
        let db = try ScribeDatabase.inMemory()
        for name in ["Atlas", "Nimbus", "Weekly sync"] { _ = try await db.library.createFolder(named: name) }
        let data = payload.replacingOccurrences(of: "Fixture", with: title)
            .replacingOccurrences(of: "One", with: "Atlas Nimbus")
        let show = try JSONDecoder().decode(HexMeetingShow.self, from: Data(data.utf8))
        #expect(try await db.importHexMeeting(show, expectedID: id))
        #expect(try await db.library.entries().first?.folderID == nil)
    }

    @Test func retryPreservesEditsAndDeletionReceipt() async throws {
        let db = try ScribeDatabase.inMemory()
        let show = try JSONDecoder().decode(HexMeetingShow.self, from: Data(payload.utf8))
        async let first = db.importHexMeeting(show, expectedID: id)
        async let second = db.importHexMeeting(show, expectedID: id)
        let inserted = try await [first, second]
        #expect(inserted.filter { $0 }.count == 1)
        let meetings = try await db.meetings.recent(limit: 10)
        #expect(meetings.count == 1)
        let meeting = try #require(meetings.first)
        #expect(meeting.title == "Fixture")
        #expect(meeting.app == .other("Test call"))
        #expect(meeting.startedAt.timeIntervalSince1970 == 1700000000.5)
        #expect(meeting.endedAt?.timeIntervalSince(meeting.startedAt) == 4.5)
        var segments = try await db.transcripts.segments(meetingID: meeting.id)
        #expect(segments.map(\.speaker) == [.me, .them])
        #expect(segments.map(\.start) == [0.25, 1.5])
        #expect(segments.map(\.end) == [0.75, 3.2])
        #expect(segments.map(\.isFinal) == [true, true])
        #expect(segments.map(\.text) == ["One", "Two"])
        #expect(segments.map(\.speakerID) == [nil, "guest-1"])
        #expect(segments.map(\.speakerName) == [nil, "Guest"])

        try await db.meetings.rename(id: meeting.id, to: "Edited")
        segments[1].text = "Corrected"
        try await db.transcripts.upsert(segments, meetingID: meeting.id)
        #expect(try await !db.importHexMeeting(show, expectedID: id))
        #expect(try await db.meetings.meeting(id: meeting.id)?.title == "Edited")
        #expect(try await db.transcripts.segments(meetingID: meeting.id) == segments)
        try await db.meetings.delete(id: meeting.id)
        #expect(try await db.hasHexReceipt(id: id))
        #expect(try await !db.importHexMeeting(show, expectedID: id))
        #expect(try await db.meetings.recent(limit: 10).isEmpty)
    }

    @Test func failedWritesLeaveNoMeetingOrReceipt() async throws {
        let db = try ScribeDatabase.inMemory()
        let show = try JSONDecoder().decode(HexMeetingShow.self, from: Data(payload.utf8))
        await #expect(throws: (any Error).self) {
            try await db.importHexMeeting(show, expectedID: "wrong-id")
        }
        try await db.writer.write {
            try $0.execute(sql: """
                CREATE TRIGGER reject_receipt BEFORE INSERT ON hexMeetingReceipt
                BEGIN SELECT RAISE(ABORT, 'synthetic receipt failure'); END
                """)
        }
        await #expect(throws: (any Error).self) {
            try await db.importHexMeeting(show, expectedID: id)
        }
        #expect(try await !db.hasHexReceipt(id: id))
        #expect(try await db.meetings.recent(limit: 10).isEmpty)
        let count = try await db.writer.read { try Int.fetchOne($0, sql: "SELECT count(*) FROM segment") }
        #expect(count == 0)
        try await db.writer.write { try $0.execute(sql: "DROP TRIGGER reject_receipt") }
        #expect(try await db.importHexMeeting(show, expectedID: id))
    }

    @Test func unknownSourceIsNotAssignedToAGuest() throws {
        let unknown = payload.replacingOccurrences(of: "\"system\"", with: "\"unknown\"")
        #expect(throws: DecodingError.self) {
            try JSONDecoder().decode(HexMeetingShow.self, from: Data(unknown.utf8))
        }
    }
}
