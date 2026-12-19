import Foundation
import GRDB

public struct LinearLinks: Sendable {
    private let database: ScribeDatabase

    public init(database: ScribeDatabase) { self.database = database }

    public func save(meetingID: UUID, identifier: String, url: URL) async throws {
        try await database.writer.write { db in
            try db.execute(sql: "INSERT OR IGNORE INTO linearIssue (meetingID, identifier, url) VALUES (?, ?, ?)",
                           arguments: [meetingID, identifier, url.absoluteString])
        }
    }

    public func load(meetingID: UUID) async throws -> [(identifier: String, url: URL)] {
        try await database.writer.read { db in
            try Row.fetchAll(db, sql: "SELECT identifier, url FROM linearIssue WHERE meetingID = ? ORDER BY rowid",
                             arguments: [meetingID]).compactMap { row in
                guard let url = URL(string: row["url"]), url.scheme == "https" else { return nil }
                return (row["identifier"], url)
            }
        }
    }
}
