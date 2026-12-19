import Core
import Foundation
import GRDB

struct FolderRecord: Codable, FetchableRecord, PersistableRecord {
    static let databaseTableName = "folder"

    var id: UUID
    var name: String
    var createdAt: Date

    var model: Folder { Folder(id: id, name: name, createdAt: createdAt) }
}

struct MeetingTagRecord: Codable, FetchableRecord, PersistableRecord {
    static let databaseTableName = "meetingTag"

    var meetingID: UUID
    var name: String
}

struct GRDBLibraryRepository: LibraryRepository {
    let writer: any DatabaseWriter

    func folders() async throws -> [Folder] {
        try await writer.read { db in
            try FolderRecord.order(Column("name").collating(.localizedCaseInsensitiveCompare)).fetchAll(db).map(\.model)
        }
    }

    func createFolder(named name: String) async throws -> Folder {
        try await createFolder(named: name, filing: [])
    }

    func createFolder(named name: String, filing meetingIDs: Set<UUID>) async throws -> Folder {
        let record = FolderRecord(id: UUID(), name: try Self.folderName(name), createdAt: .now)
        try await mapDuplicate(record.name) {
            try await writer.write { db in
                try record.insert(db)
                for id in meetingIDs {
                    try db.execute(sql: "UPDATE meeting SET folderID = ? WHERE id = ? AND folderID IS NULL AND NOT keepUnfiled",
                                   arguments: [record.id, id])
                    guard db.changesCount == 1 else { throw LibraryError.staleSuggestion }
                }
            }
        }
        return record.model
    }

    func folderSuggestions() async throws -> [FolderSuggestion] {
        try await writer.read { try FolderMatching.suggestions(in: $0) }
    }

    func organizeUnfiled() async throws -> Int {
        try await writer.write { try FolderMatching.organize(in: $0) }
    }

    func renameFolder(id: UUID, to name: String) async throws {
        let name = try Self.folderName(name)
        try await mapDuplicate(name) {
            try await writer.write { db in
                try db.execute(sql: "UPDATE folder SET name = ? WHERE id = ?", arguments: [name, id])
            }
        }
    }

    func deleteFolder(id: UUID) async throws {
        _ = try await writer.write { try FolderRecord.deleteOne($0, key: id) }
    }

    func entries() async throws -> [LibraryEntry] {
        try await writer.read { db in
            let rows = try Row.fetchAll(db, sql: """
                SELECT meeting.*, EXISTS (
                    SELECT 1 FROM segment WHERE meetingID = meeting.id AND isFinal AND trim(text) <> ''
                ) AS hasTranscript, substr(json_extract(s.payload, '$.overview'), 1, 160) AS preview
                FROM meeting LEFT JOIN summary s ON s.meetingID = meeting.id AND json_valid(s.payload)
                ORDER BY meeting.startedAt DESC
                """)
            var tags: [UUID: [String]] = [:]
            for tag in try MeetingTagRecord.order(Column("name").collating(.localizedCaseInsensitiveCompare)).fetchAll(db) {
                tags[tag.meetingID, default: []].append(tag.name)
            }
            return try rows.map { row in
                let meeting = try MeetingRecord(row: row).model
                var entry = LibraryEntry(meeting: meeting, folderID: row["folderID"], tags: tags[meeting.id] ?? [],
                                         hasTranscript: row["hasTranscript"])
                entry.summaryPreview = row["preview"]
                return entry
            }
        }
    }

    func matchingMeetingIDs(_ query: String) async throws -> Set<UUID> {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !term.isEmpty else { return [] }
        return try await writer.read { db in
            try UUID.fetchSet(db, sql: """
                SELECT id FROM meeting WHERE instr(swiftLowercaseString(title), :term)
                UNION SELECT meetingID FROM meetingTag WHERE instr(swiftLowercaseString(name), :term)
                UNION SELECT meetingID FROM note WHERE instr(swiftLowercaseString(text), :term)
                UNION SELECT meetingID FROM segment WHERE isFinal = 1 AND
                    (instr(swiftLowercaseString(text), :term) OR instr(swiftLowercaseString(speakerName), :term))
                UNION SELECT s.meetingID FROM summary s, json_tree(CASE WHEN json_valid(s.payload) THEN s.payload END) j
                    WHERE j.type = 'text' AND j.key NOT IN ('meetingID', 'templateID', 'createdAt')
                    AND instr(swiftLowercaseString(j.value), :term)
                """, arguments: ["term": term])
        }
    }

    func move(meetingID: UUID, toFolder folderID: UUID?) async throws {
        try await writer.write { db in
            try db.execute(sql: "UPDATE meeting SET folderID = ?, keepUnfiled = ? WHERE id = ?",
                           arguments: [folderID, folderID == nil, meetingID])
        }
    }

    func setTags(_ tags: [String], meetingID: UUID) async throws {
        let tags = Tags.normalize(tags)
        try await writer.write { db in
            try MeetingTagRecord.filter(Column("meetingID") == meetingID).deleteAll(db)
            for tag in tags { try MeetingTagRecord(meetingID: meetingID, name: tag).insert(db) }
        }
    }

    private static func folderName(_ name: String) throws -> String {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw LibraryError.emptyFolderName }
        return trimmed
    }

    private func mapDuplicate(_ name: String, _ body: () async throws -> Void) async throws {
        do {
            try await body()
        } catch let error as DatabaseError where error.extendedResultCode == .SQLITE_CONSTRAINT_UNIQUE {
            throw LibraryError.duplicateFolderName(name)
        }
    }
}
