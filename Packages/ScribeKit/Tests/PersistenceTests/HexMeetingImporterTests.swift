import Core
import Foundation
import Testing
@testable import Persistence

@Suite struct HexMeetingImporterTests {
    private let boundary: Int64 = 1_800_000_000_000

    /// Synthetic snapshots and a finite stream model a disconnect without running either app.
    private actor Source: HexMeetingSource {
        let pages: [Data]
        let shows: [String: Data]
        let events: [String]
        var requests: [String] = []
        var pageIndex = 0

        init(pages: [Data], shows: [String: Data], events: [String] = []) {
            self.pages = pages
            self.shows = shows
            self.events = events
        }

        func subscribe() -> HexSubscription {
            requests.append("subscribe")
            let (stream, continuation) = AsyncThrowingStream<String, Error>.makeStream()
            for event in events { continuation.yield(event) }
            continuation.finish()
            return HexSubscription(events: stream, cancel: {})
        }

        func list(since: Int64, until: Int64?) throws -> Data {
            requests.append("list \(since) \(until.map(String.init) ?? "-")")
            guard pageIndex < pages.count else { throw FixtureError.unexpectedRequest }
            defer { pageIndex += 1 }
            return pages[pageIndex]
        }

        func show(id: String) throws -> Data {
            requests.append("show \(id)")
            guard let result = shows[id] else { throw FixtureError.unexpectedRequest }
            return result
        }
    }

    private enum FixtureError: Error { case unexpectedRequest }

    private func meeting(_ id: String, at start: Int64, status: String = "complete", source: String = "final") -> String {
        """
        {"id":"\(id)","title":"Synthetic \(id)","timestamp_ms":\(start),"duration_ms":1000,
         "application":null,"status":"\(status)","transcript_source":"\(source)","in_progress":false,"warnings":[]}
        """
    }

    private func page(_ rows: [String], truncated: Bool = false) -> Data {
        Data(#"{"version":1,"meetings":[\#(rows.joined(separator: ","))],"truncated":\#(truncated),"skipped":[]}"#.utf8)
    }

    private func show(_ meeting: String) -> Data {
        Data("""
        {"version":1,"meeting":\(meeting),"entries":[{"source":"system","start_ms":123,"end_ms":456,"text":"Fixture turn."}],
         "notes":{"title":"Private fixture note","summary":"Not for import","generated_at_ms":4}}
        """.utf8)
    }

    @Test func restartImportsOfflineCompletionAndPreservesEditsOnReplay() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("synthetic.sqlite")
        let old = meeting("old", at: boundary - 1) // Still overlaps the CLI time window.
        let pending = meeting("pending", at: boundary + 1, status: "interrupted", source: "rolling")
        let rolling = meeting("rolling", at: boundary + 2, source: "rolling")
        let ready = meeting("ready", at: boundary + 3)
        let first = Source(pages: [page([ready, rolling, pending, old])], shows: ["ready": show(ready)], events: ["ready"])
        do {
            let db = try ScribeDatabase(url: url)
            try await HexMeetingImporter(database: db, source: first).synchronize(enabledSince: boundary) {}
            #expect(await first.requests == ["subscribe", "list \(boundary) -", "show ready"])
            let row = try #require(try await db.meetings.recent(limit: 1).first)
            try await db.meetings.rename(id: row.id, to: "User edit")
        }
        let db = try ScribeDatabase(url: url)
        let completed = meeting("pending", at: boundary + 1)
        let second = Source(pages: [page([ready, rolling, completed])], shows: ["pending": show(completed)], events: ["pending"])
        try await HexMeetingImporter(database: db, source: second).synchronize(enabledSince: boundary) {}
        #expect(await second.requests == ["subscribe", "list \(boundary + 1) -", "show pending"])
        let meetings = try await db.meetings.recent(limit: 10)
        #expect(meetings.map(\.title) == ["User edit", "Synthetic pending"])
        for row in meetings {
            #expect(try await db.transcripts.segments(meetingID: row.id).count == 1)
            #expect(try await db.summaries.summary(meetingID: row.id) == nil)
            #expect(try await db.notes.notes(meetingID: row.id).isEmpty)
            #expect(row.micAudioPath == nil && row.systemAudioPath == nil)
        }
    }

    @Test func failedLateCompletionIsRetriedWithoutEventReplay() async throws {
        let db = try ScribeDatabase.inMemory()
        let newer = meeting("newer", at: boundary + 4000)
        let late = meeting("late", at: boundary)
        let first = Source(pages: [page([newer]), page([newer, late])],
                           shows: ["newer": show(newer)], events: ["late"])
        await #expect(throws: (any Error).self) {
            try await HexMeetingImporter(database: db, source: first).synchronize(enabledSince: boundary) {}
        }
        #expect(await first.requests.last == "show late")
        let reconnect = Source(pages: [page([newer, late])], shows: ["late": show(late)])
        try await HexMeetingImporter(database: db, source: reconnect).synchronize(enabledSince: boundary) {}
        #expect(await reconnect.requests == ["subscribe", "list \(boundary) -", "show late"])
        #expect(try await db.meetings.recent(limit: 10).map(\.title) == ["Synthetic newer", "Synthetic late"])
    }

    @Test func pagedScanAndEventDuringListingBothReachTheLibrary() async throws {
        let db = try ScribeDatabase.inMemory()
        let a = meeting("a", at: boundary + 100)
        let b = meeting("b", at: boundary)
        let live = meeting("live", at: boundary + 200)
        let source = Source(pages: [page([a], truncated: true), page([a, b]), page([live, a, b])],
                            shows: ["a": show(a), "b": show(b), "live": show(live)], events: ["live", "live"])
        try await HexMeetingImporter(database: db, source: source).synchronize(enabledSince: boundary) {}
        #expect(await source.requests == [
            "subscribe", "list \(boundary) -", "show a", "list \(boundary) \(boundary + 101)", "show b",
            "list \(boundary) -", "show live"
        ])
        #expect(try await db.meetings.recent(limit: 10).count == 3)
    }

    @Test func showMustStillBeFinalInScopeAndMatchTheExactID() async throws {
        let db = try ScribeDatabase.inMemory()
        let latest = page([meeting("old", at: boundary - 1), meeting("draft", at: boundary), meeting("prefix", at: boundary)])
        let source = Source(pages: [page([]), latest, latest, latest], shows: [
            "draft": show(meeting("draft", at: boundary, source: "rolling")),
            "prefix": show(meeting("prefix-of-another-id", at: boundary))
        ], events: ["old", "draft", "prefix"])
        await #expect(throws: (any Error).self) {
            try await HexMeetingImporter(database: db, source: source).synchronize(enabledSince: boundary) {}
        }
        #expect(await source.requests == [
            "subscribe", "list \(boundary) -", "list \(boundary) -", "list \(boundary) -", "show draft",
            "list \(boundary) -", "show prefix"
        ])
        #expect(try await db.meetings.recent(limit: 10).isEmpty)
    }
}
