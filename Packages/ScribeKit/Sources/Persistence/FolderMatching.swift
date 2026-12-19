import Core
import Foundation
import GRDB

enum FolderMatching {
    // Keep project names intact (for example, Atlas and Atla must not match).
    private static let generic: Set<String> = [
        "meeting", "meetings", "weekly", "daily", "monthly", "quarterly", "sync", "team", "review",
        "planning", "project", "discussion", "update", "updates", "follow", "call", "standup", "status",
        "check", "chat", "kickoff", "notes", "untitled", "next", "today", "tomorrow", "week",
        "monday", "tuesday", "wednesday", "thursday", "friday", "saturday", "sunday",
        "morning", "afternoon", "evening", "jan", "feb", "mar", "apr", "may", "jun",
        "jul", "aug", "sep", "oct", "nov", "dec", "january", "february", "march", "april", "june",
        "july", "august", "september", "october", "november", "december", "new", "hex",
    ]

    private static func topics(_ text: String) -> Set<String> {
        Set(MeetingSearchTerms.extract(from: text, limit: 200, stem: false).filter {
            $0.count >= 3 && $0.contains(where: \.isLetter) && !generic.contains($0)
        })
    }

    private static func words(_ text: String) -> [String] {
        text.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init)
    }

    // Match whole words, allowing a compound name to be written with or without spaces.
    private static func mentions(_ name: String, in title: String) -> Bool {
        let parts = words(name.lowercased())
        let target = parts.dropFirst(parts.first == "project" ? 1 : 0).joined()
        let tokens = words(title.lowercased())
        guard !topics(name).isEmpty else { return false }
        for start in tokens.indices {
            var phrase = ""
            for token in tokens[start...] {
                phrase += token
                if phrase == target { return true }
                if !target.hasPrefix(phrase) { break }
            }
        }
        return false
    }

    /// Organize only on explicit request, using the same snapshot for every decision.
    static func organize(in db: Database) throws -> Int {
        let folders = try FolderRecord.fetchAll(db)
        let rows = try Row.fetchAll(db, sql: """
            SELECT m.id, m.title, json_extract(s.payload, '$.overview') AS overview
            FROM meeting m LEFT JOIN summary s ON s.meetingID = m.id AND json_valid(s.payload)
            WHERE m.folderID IS NULL AND NOT m.keepUnfiled ORDER BY m.startedAt DESC, m.id
            """)
        var assignments: [UUID: UUID] = [:]
        var groups: [String: Set<UUID>] = [:]
        var labels: [String: String] = [:]
        var confirmed = Set<String>()
        var ambiguous = Set<UUID>()
        var remaining: [UUID: String] = [:]
        for row in rows {
            let id: UUID = row["id"]
            let title: String = row["title"]
            let matches = folders.filter { mentions($0.name, in: title) }
            if !matches.isEmpty {
                if matches.count == 1 { assignments[id] = matches[0].id }
                continue
            }
            remaining[id] = title
            let overview: String = row["overview"] ?? ""
            let keys = topics(title)
            for (index, word) in words(title).enumerated() {
                let key = word.lowercased()
                guard keys.contains(key), word.first?.isUppercase == true else { continue }
                let acronym = word == word.uppercased()
                let compound = !acronym && word.dropFirst().contains(where: \.isUppercase)
                // A lone common title word isn't enough to create a folder.
                guard index == 0 || compound else { continue }
                groups[key, default: []].insert(id)
                labels[key] = word
                if acronym || compound || mentions(word, in: overview) { confirmed.insert(key) }
            }
        }
        var recurring = groups.filter { $0.value.count >= 2 && confirmed.contains($0.key) }
        // Use the same name matching for proposed folders as for existing ones, including
        // alternate spacing and meetings that mention more than one proposed group.
        for key in Array(recurring.keys) {
            for (id, title) in remaining where mentions(key, in: title) {
                recurring[key]?.insert(id)
            }
        }
        var claimed = Set<UUID>()
        for ids in recurring.values {
            ambiguous.formUnion(claimed.intersection(ids))
            claimed.formUnion(ids)
        }
        for key in recurring.keys.sorted() {
            guard let ids = recurring[key]?.subtracting(ambiguous), ids.count >= 2, let name = labels[key] else { continue }
            let folder = FolderRecord(id: UUID(), name: name, createdAt: .now)
            try folder.insert(db)
            for id in ids { assignments[id] = folder.id }
        }
        for (id, folder) in assignments {
            try db.execute(sql: "UPDATE meeting SET folderID = ? WHERE id = ? AND folderID IS NULL AND NOT keepUnfiled",
                           arguments: [folder, id])
        }
        return assignments.count
    }

    /// Called only inside the first import transaction.
    static func destination(for show: HexMeetingShow, in db: Database) throws -> UUID? {
        let title = show.meeting.title ?? ""
        let subject = topics(title)
        let folders = try FolderRecord.fetchAll(db)
        guard !folders.isEmpty else { return nil }
        var transcript = Set<String>()
        var repeated = Set<String>()
        for entry in show.entries {
            try Task.checkCancellation()
            let words = topics(entry.text)
            repeated.formUnion(transcript.intersection(words))
            transcript.formUnion(words)
        }
        let guests = Set((show.meeting.speakers ?? []).compactMap { $0.name?.lowercased() })
            .subtracting(["", "guest", "unknown", "me", "you"])
        let filed = try Row.fetchAll(db, sql: "SELECT id, title, folderID FROM meeting WHERE folderID IS NOT NULL")
        let priorByFolder = Dictionary(grouping: filed) { row -> UUID in row["folderID"] }
        var candidates = Set<UUID>()
        for folder in folders {
            let keys = topics(folder.name)
            let named = mentions(folder.name, in: title)
            if named && (title.caseInsensitiveCompare(folder.name) == .orderedSame || keys.isSubset(of: transcript)) {
                candidates.insert(folder.id)
                continue
            }
            for row in priorByFolder[folder.id] ?? [] {
                let previous: String = row["title"]
                let previousTopics = topics(previous)
                let shared = subject.intersection(previousTopics)
                if named && (mentions(folder.name, in: previous) || keys.isSubset(of: previousTopics)) {
                    candidates.insert(folder.id)
                    break
                }
                let recurring = !shared.isEmpty && title.caseInsensitiveCompare(previous) == .orderedSame
                let discussed = !keys.isEmpty && keys.isSubset(of: repeated) && keys.isSubset(of: previousTopics)
                guard !guests.isEmpty, shared.count >= 2 || recurring || discussed else { continue }
                let id: UUID = row["id"]
                let speakers = try String.fetchSet(db, sql: """
                    SELECT swiftLowercaseString(speakerName) FROM segment
                    WHERE meetingID = ? AND isFinal AND speakerName IS NOT NULL
                    """, arguments: [id])
                if !guests.isDisjoint(with: speakers) {
                    candidates.insert(folder.id)
                    break
                }
            }
        }
        return candidates.count == 1 ? candidates.first : nil
    }

    /// Only propose groups. The user reviews the meetings and chooses the final folder name.
    static func suggestions(in db: Database) throws -> [FolderSuggestion] {
        let existing = try Set(FolderRecord.fetchAll(db).map { $0.name.lowercased() })
        let rows = try Row.fetchAll(db, sql: """
            SELECT * FROM meeting WHERE folderID IS NULL AND NOT keepUnfiled ORDER BY startedAt DESC, id
            """)
        var groups: [String: [Meeting]] = [:]
        var spelling: [String: String] = [:]
        for row in rows {
            try Task.checkCancellation()
            let meeting = try MeetingRecord(row: row).model
            var keys = topics(meeting.title)
            for word in meeting.title.split(whereSeparator: { !$0.isLetter && !$0.isNumber }) where keys.contains(word.lowercased()) {
                spelling[word.lowercased()] = String(word)
            }
            let content = try Row.fetchCursor(db, sql: """
                SELECT text, 1 AS isNote FROM note WHERE meetingID = ?
                UNION ALL SELECT text, 0 FROM segment WHERE meetingID = ? AND isFinal
                UNION ALL SELECT json_extract(payload, '$.overview'), 0 FROM summary
                    WHERE meetingID = ? AND json_valid(payload) AND json_type(payload, '$.overview') = 'text'
                """, arguments: [meeting.id, meeting.id, meeting.id])
            var mentioned = Set<String>()
            while let item = try content.next() {
                let text: String = item["text"]
                let isNote: Bool = item["isNote"]
                let words = text.split(whereSeparator: { !$0.isLetter && !$0.isNumber })
                for word in words.dropFirst(isNote ? 0 : 1) where word.first?.isUppercase == true && word.count >= 4 {
                    let key = word.lowercased()
                    guard !generic.contains(key), topics(key).contains(key) else { continue }
                    if isNote || !mentioned.insert(key).inserted {
                        keys.insert(key)
                        if spelling[key] == nil { spelling[key] = String(word) }
                    }
                }
            }
            for key in keys.subtracting(existing) {
                groups[key, default: []].append(meeting)
            }
        }
        // Prefer the largest groups. Avoid showing identical groups under multiple names.
        var seen = Set<Set<UUID>>()
        return groups.sorted {
            $0.value.count == $1.value.count ? $0.key < $1.key : $0.value.count > $1.value.count
        }.compactMap { key, meetings in
            guard meetings.count >= 2, seen.insert(Set(meetings.map(\.id))).inserted else { return nil }
            return FolderSuggestion(name: spelling[key] ?? key, meetings: meetings)
        }
    }
}
