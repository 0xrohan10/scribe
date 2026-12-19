import Foundation
import GRDB

protocol HexMeetingSource: Sendable {
    func subscribe() async throws -> HexSubscription
    func list(since: Int64, until: Int64?) async throws -> Data
    func show(id: String) async throws -> Data
}

extension HexLocalTransport: HexMeetingSource {}

private struct HexMeetingPage: Decodable {
    struct Skipped: Decodable {}
    let version: Int
    let meetings: [HexMeeting]
    let skipped: [Skipped]
    let truncated: Bool
}

private enum HexSyncError: Error {
    case incompatibleResponse, incompletePage
}

/// Reads final transcripts into the local library. No recording session or AI provider is involved.
public struct HexMeetingImporter: Sendable {
    private let database: ScribeDatabase
    private let source: any HexMeetingSource

    public init(database: ScribeDatabase) {
        self.init(database: database, source: HexLocalTransport())
    }

    init(database: ScribeDatabase, source: any HexMeetingSource) {
        self.database = database
        self.source = source
    }

    public func run(
        enabledSince: Int64, onConnectionChange: @Sendable (Bool) async -> Void,
        onImport: @Sendable () async -> Void
    ) async {
        guard enabledSince > 0 else { return }
        while !Task.isCancelled {
            do {
                try await synchronize(enabledSince: enabledSince, onConnected: { await onConnectionChange(true) }, onImport: onImport)
            } catch {
                // Discovery, the subscriber slot and CLI snapshots can all be temporarily unavailable.
                // Errors may contain private paths or output; never log them.
            }
            guard !Task.isCancelled else { return }
            await onConnectionChange(false)
            do { try await Task.sleep(for: .seconds(5)) } catch { return }
        }
    }

    func synchronize(
        enabledSince: Int64, onConnected: @Sendable () async -> Void = {}, onImport: @Sendable () async -> Void
    ) async throws {
        try Task.checkCancellation()
        let subscription = try await source.subscribe()
        defer { subscription.cancel() }
        try await catchUp(enabledSince: enabledSince, onImport: onImport)
        await onConnected()
        for try await id in subscription.events {
            try Task.checkCancellation()
            if try await !database.hasHexReceipt(id: id) {
                // Hex may not replay a late completion. Rewind before lookup so a crash also retries it.
                try await database.writer.write { db in
                    try db.execute(sql: "DELETE FROM hexImportCursor WHERE enabledSince = ?", arguments: [enabledSince])
                }
                try await catchUp(enabledSince: enabledSince, hint: id, onImport: onImport)
            }
        }
    }

    private func catchUp(enabledSince: Int64, hint: String? = nil, onImport: @Sendable () async -> Void) async throws {
        let saved = try await database.writer.read { db in
            try Int64.fetchOne(db, sql: "SELECT cursor FROM hexImportCursor WHERE enabledSince = ?", arguments: [enabledSince])
        }
        // A late event can refer to a recovered meeting behind the cursor.
        let since = hint == nil ? max(enabledSince, saved ?? enabledSince) : enabledSince
        var newestEnd = since
        var earliestPending: Int64?
        var skipped = false
        var needsRetry = false
        var until: Int64?

        repeat {
            try Task.checkCancellation()
            let pageSince = until.map { min(since, $0 - 1) } ?? since
            let data = try await source.list(since: pageSince, until: until)
            let page = try JSONDecoder().decode(HexMeetingPage.self, from: data)
            guard page.version == 1 else { throw HexSyncError.incompatibleResponse }
            skipped = skipped || !page.skipped.isEmpty
            for meeting in page.meetings where meeting.timestamp_ms >= enabledSince {
                try Task.checkCancellation()
                if let hint, meeting.id != hint { continue }
                let start = meeting.timestamp_ms
                let (end, overflow) = start.addingReportingOverflow(meeting.duration_ms)
                guard !overflow, meeting.duration_ms >= 0 else { throw HexSyncError.incompatibleResponse }
                if meeting.status == "failed" { continue }
                if meeting.isFinal {
                    do {
                        if try await importFinal(id: meeting.id, enabledSince: enabledSince, onImport: onImport) {
                            if hint != nil { return }
                            newestEnd = max(newestEnd, end)
                            continue
                        }
                    } catch {
                        try Task.checkCancellation()
                        // A missing or unreadable show must not block the other meetings on this page.
                        needsRetry = true
                    }
                }
                earliestPending = min(earliestPending ?? start, start)
            }
            guard page.truncated else { break }
            guard let oldest = page.meetings.map(\.timestamp_ms).min() else { throw HexSyncError.incompletePage }
            if oldest < enabledSince { break } // The remaining starts all predate consent.
            // --until is exclusive. Include the boundary millisecond so tied starts are not lost.
            let (next, overflow) = oldest.addingReportingOverflow(1)
            guard !overflow, until.map({ next < $0 }) ?? true else { throw HexSyncError.incompletePage }
            until = next
        } while true

        if needsRetry { throw HexSyncError.incompletePage }
        let cursor = min(skipped ? since : newestEnd, earliestPending ?? newestEnd)
        guard hint == nil, cursor != since else { return }
        try await database.writer.write { db in
            try Task.checkCancellation()
            try db.execute(sql: "DELETE FROM hexImportCursor")
            try db.execute(sql: "INSERT INTO hexImportCursor (enabledSince, cursor) VALUES (?, ?)", arguments: [enabledSince, cursor])
        }
    }

    private func importFinal(id: String, enabledSince: Int64, onImport: @Sendable () async -> Void) async throws -> Bool {
        if try await database.hasHexReceipt(id: id) { return true }
        let data = try await source.show(id: id)
        let show = try JSONDecoder().decode(HexMeetingShow.self, from: data)
        guard show.version == 1, show.meeting.id == id else { throw HexSyncError.incompatibleResponse }
        guard show.meeting.timestamp_ms >= enabledSince, show.meeting.isFinal else { return false }
        try Task.checkCancellation()
        if try await database.importHexMeeting(show, expectedID: id) { await onImport() }
        return true
    }
}
