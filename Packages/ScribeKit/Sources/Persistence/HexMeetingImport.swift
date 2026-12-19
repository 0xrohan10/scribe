import Core
import Foundation
import GRDB

struct HexMeeting: Decodable, Sendable {
    let id: String
    let title: String?
    let application: String?
    let timestamp_ms: Int64
    let duration_ms: Int64
    let status: String
    let transcript_source: String?
    let speakers: [HexSpeaker]?
    var isFinal: Bool { status == "complete" && transcript_source == "final" }
}

struct HexSpeaker: Decodable, Sendable {
    let id: String
    let name: String?
}

struct HexMeetingShow: Decodable, Sendable {
    let version: Int
    let meeting: HexMeeting
    let entries: [HexTranscriptEntry]
}

struct HexTranscriptEntry: Decodable, Sendable {
    enum Source: String, Decodable, Sendable { case microphone, system }
    let source: Source
    let start_ms: Int64
    let end_ms: Int64
    let text: String
    let speaker: String?
}

extension ScribeDatabase {
    func hasHexReceipt(id: String) async throws -> Bool {
        try await writer.read { try Self.hasHexReceipt(id: id, in: $0) }
    }

    private static func hasHexReceipt(id: String, in db: Database) throws -> Bool {
        try Bool.fetchOne(db, sql: "SELECT EXISTS(SELECT 1 FROM hexMeetingReceipt WHERE sourceID = ?)", arguments: [id]) == true
    }

    /// Returns false if the source meeting was previously imported, even if deleted locally.
    func importHexMeeting(_ show: HexMeetingShow, expectedID: String) async throws -> Bool {
        guard show.version == 1, !expectedID.isEmpty, show.meeting.id == expectedID,
              show.meeting.isFinal,
              show.meeting.duration_ms >= 0 else {
            throw CocoaError(.fileReadCorruptFile)
        }
        return try await writer.write { db in
            try Task.checkCancellation()
            let source = show.meeting
            guard try !Self.hasHexReceipt(id: source.id, in: db) else { return false }
            let startedAt = Date(timeIntervalSince1970: Double(source.timestamp_ms) / 1000)
            let meeting = Meeting(
                title: source.title ?? "Hex meeting", app: source.application.map(MeetingApp.other), startedAt: startedAt,
                endedAt: startedAt.addingTimeInterval(Double(source.duration_ms) / 1000))
            try MeetingRecord(meeting).insert(db)
            var speakerNames: [String: String] = [:]
            for speaker in source.speakers ?? [] { speakerNames[speaker.id] = speaker.name }
            for entry in show.entries {
                try Task.checkCancellation()
                guard entry.start_ms >= 0, entry.end_ms >= 0 else { throw CocoaError(.fileReadCorruptFile) }
                let segment = TranscriptSegment(
                    speaker: entry.source == .microphone ? .me : .them, text: entry.text,
                    start: Double(entry.start_ms) / 1000, end: Double(entry.end_ms) / 1000, isFinal: true,
                    speakerID: entry.speaker, speakerName: entry.speaker.flatMap { speakerNames[$0] })
                try SegmentRecord(segment, meetingID: meeting.id).insert(db)
            }
            try Task.checkCancellation()
            if let folderID = try FolderMatching.destination(for: show, in: db) {
                try db.execute(sql: "UPDATE meeting SET folderID = ? WHERE id = ?", arguments: [folderID, meeting.id])
            }
            try db.execute(
                sql: "INSERT INTO hexMeetingReceipt (sourceID, meetingID) VALUES (?, ?)",
                arguments: [source.id, meeting.id])
            return true
        }
    }
}
