import Core
import Foundation
import GRDB

enum MeetingSearchTerms {
    static func extract(from query: String, limit: Int = 16, stem: Bool = true) -> [String] {
        let ignored: Set<String> = [
            "a", "an", "and", "are", "as", "at", "about", "across", "all", "be", "been", "but", "by", "can", "could",
            "did", "do", "does", "for", "from", "give", "had", "has", "have", "how", "i", "in", "is", "it", "its",
            "me", "meeting", "meetings", "my", "of", "on", "or", "our", "please", "said", "saved", "show", "some",
            "tell", "that", "the", "their", "them", "there", "these", "they", "this", "those", "to", "us", "was",
            "we", "were", "what", "when", "where", "which", "who", "why", "will", "with", "would", "you", "your",
        ]
        var seen = Set<String>()
        return query.lowercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber }).compactMap { word in
            var term = String(word)
            if stem, term.count > 4, term.hasSuffix("s"), !term.hasSuffix("ss"), !term.hasSuffix("us"), !term.hasSuffix("is") {
                term.removeLast()
            }
            guard term.count > 1, !ignored.contains(term), seen.insert(term).inserted else { return nil }
            return term
        }.prefix(limit).map { $0 }
    }
}

/// A name or two shared terms from one excerpt can connect differently titled meetings.
private struct MeetingTopic {
    let terms: [String]
    let names: Set<String>

    init(source: MeetingEvidence, excluding query: [String]) {
        let ignored: Set<String> = [
            "meeting", "sync", "weekly", "daily", "monthly", "review", "update", "follow", "team",
            "project", "planning", "discussion", "next", "week", "today", "tomorrow", "yesterday",
            "monday", "tuesday", "wednesday", "thursday", "friday", "saturday", "sunday",
        ]
        let excluded = ignored.union(query)
        let text = source.meeting.title + " " + source.text
        let words = MeetingSearchTerms.extract(from: text, limit: 200).filter {
            $0.count >= 4 && !excluded.contains($0) && $0.contains(where: \.isLetter)
        }
        // A capital inside a sentence is a stronger signal than sentence-initial capitalization.
        let labels = source.text.split(whereSeparator: { ".!?\n".contains($0) }).flatMap { sentence in
            sentence.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).dropFirst()
                .filter { $0.first?.isUppercase == true }
        }
        let recurring = Set(MeetingSearchTerms.extract(from: source.meeting.title))
            .intersection(MeetingSearchTerms.extract(from: source.text, limit: 200))
        let identifiers = recurring.union(MeetingSearchTerms.extract(from: labels.joined(separator: " ")))
        let strong = words.filter(identifiers.contains)
        names = Set(strong.prefix(6))
        terms = Array((strong + words.filter { !identifiers.contains($0) }).prefix(6))
    }

    func matches(_ candidate: MeetingEvidence) -> Bool {
        let words = Set(MeetingSearchTerms.extract(from: candidate.meeting.title + " " + candidate.text, limit: 200))
        return !names.isDisjoint(with: words) || words.intersection(terms).count >= 2
    }
}

struct GRDBMeetingSearchRepository: MeetingSearchRepository {
    let writer: any DatabaseWriter

    func search(_ query: String, limit: Int) async throws -> [MeetingEvidence] {
        let terms = MeetingSearchTerms.extract(from: query)
        guard !terms.isEmpty, limit > 0 else { return [] }
        let limit = min(limit, 50)
        return try await writer.read { db in
            let direct = try Self.matches(in: db, terms: terms, limit: limit)
            guard limit >= 3, !direct.isEmpty else { return direct }
            try Task.checkCancellation()

            // Search once more, in the same snapshot. Never expand from an inferred match.
            let topics = direct.prefix(min(4, limit - limit / 3)).map { MeetingTopic(source: $0, excluding: terms) }
                .filter { !$0.names.isEmpty || $0.terms.count >= 2 }
            var seen = Set<String>()
            let relatedTerms = (0..<6).flatMap { index in
                topics.compactMap { $0.terms.indices.contains(index) ? $0.terms[index] : nil }
            }.filter { seen.insert($0).inserted }.prefix(12)
            guard !relatedTerms.isEmpty else { return direct }
            let matchedMeetings = Set(direct.map(\.meeting.id))
            var added = Set<UUID>()
            let related = try Self.matches(in: db, terms: Array(relatedTerms), limit: 50).filter { source in
                guard !matchedMeetings.contains(source.meeting.id),
                    topics.contains(where: { $0.matches(source) })
                else { return false }
                return added.insert(source.meeting.id).inserted
            }.prefix(limit / 3)
            return Array(direct.prefix(limit - related.count)) + related
        }
    }

    private static func matches(in db: Database, terms: [String], limit: Int) throws -> [MeetingEvidence] {
        let values: [String: (any DatabaseValueConvertible)?] = Dictionary(uniqueKeysWithValues: terms.enumerated().map { ("term\($0.offset)", "%\($0.element)%") })
        let arguments = StatementArguments(values)
        func rows(table: String, text: String, extra: String, condition: String = "1") throws -> [Row] {
            let content = "swiftLowercaseString(\(text))"
            let title = "swiftLowercaseString(m.title)"
            let matches = terms.indices.map { "(\(content) LIKE :term\($0) OR \(title) LIKE :term\($0))" }.joined(separator: " OR ")
            let score = terms.indices.map { "(CASE WHEN \(content) LIKE :term\($0) THEN 3 WHEN \(title) LIKE :term\($0) THEN 1 ELSE 0 END)" }.joined(separator: " + ")
            return try Row.fetchAll(
                db,
                sql: """
                    SELECT * FROM (
                        SELECT m.*, \(extra), (\(score)) AS evidenceScore,
                            row_number() OVER (PARTITION BY m.id ORDER BY (\(score)) DESC, x.rowid) AS sourceRank
                        FROM \(table) x JOIN meeting m ON m.id = x.meetingID
                        WHERE \(condition) AND (\(matches))
                    ) WHERE sourceRank <= 4
                    ORDER BY evidenceScore DESC, startedAt DESC LIMIT \(limit * 8)
                    """, arguments: arguments)
        }
        var candidates: [MeetingEvidence] = []
        for row in try rows(table: "segment", text: "x.text || ' ' || coalesce(x.speakerName, '')", extra: "x.id AS evidenceID, x.text, x.start AS evidenceTime, x.speaker, x.speakerName", condition: "x.isFinal = 1") {
            let id: UUID = row["evidenceID"]
            let speaker = Speaker(rawValue: row["speaker"])
            candidates.append(
                MeetingEvidence(
                    id: "segment-\(id)", meeting: try MeetingRecord(row: row).model,
                    kind: .transcript, text: row["text"], timestamp: row["evidenceTime"],
                    speakerLabel: speaker?.label(name: row["speakerName"])))
        }
        for row in try rows(table: "note", text: "x.text", extra: "x.id AS evidenceID, x.text, x.timestamp AS evidenceTime") {
            let id: UUID = row["evidenceID"]
            candidates.append(
                MeetingEvidence(
                    id: "note-\(id)", meeting: try MeetingRecord(row: row).model,
                    kind: .note, text: row["text"], timestamp: row["evidenceTime"]))
        }
        for row in try rows(table: "summary", text: "x.payload", extra: "x.meetingID, x.payload, x.createdAt") {
            let meeting = try MeetingRecord(row: row).model
            let summary = try SummaryRecord(row: row).payload
            let sections: [(MeetingEvidence.Kind, [String])] = [
                (.overview, [summary.overview]), (.decision, summary.decisions),
                (.openQuestion, summary.openQuestions), (.flagged, summary.flagged),
            ]
            for (kind, items) in sections {
                for (index, text) in items.enumerated() where !text.isEmpty {
                    candidates.append(
                        MeetingEvidence(
                            id: "summary-\(meeting.id)-\(kind.rawValue)-\(index)",
                            meeting: meeting, kind: kind, text: text))
                }
            }
            for (index, item) in summary.actionItems.enumerated() where !item.task.isEmpty {
                candidates.append(
                    MeetingEvidence(
                        id: "summary-\(meeting.id)-action-\(index)", meeting: meeting,
                        kind: .actionItem, text: item.task, owner: item.owner, due: item.due))
            }
        }
        func score(_ source: MeetingEvidence) -> Int {
            let text = [source.kind.rawValue, source.text, source.speakerLabel, source.owner, source.due].compactMap { $0 }.joined(separator: " ").lowercased()
            let title = source.meeting.title.lowercased()
            return terms.reduce(0) { $0 + (text.contains($1) ? 3 : title.contains($1) ? 1 : 0) }
        }
        let ranked = candidates.map { (source: $0, score: score($0)) }.filter { $0.score > 0 }.sorted {
            if $0.score != $1.score { return $0.score > $1.score }
            if $0.source.meeting.startedAt != $1.source.meeting.startedAt {
                return $0.source.meeting.startedAt > $1.source.meeting.startedAt
            }
            return $0.source.id < $1.source.id
        }
        // Give each meeting a turn before taking more excerpts from the same meeting.
        var perMeeting: [UUID: Int] = [:]
        var rounds = Array(repeating: [MeetingEvidence](), count: 4)
        for (source, _) in ranked {
            let round = perMeeting[source.meeting.id, default: 0]
            guard round < rounds.count else { continue }
            rounds[round].append(source)
            perMeeting[source.meeting.id] = round + 1
        }
        var result: [MeetingEvidence] = []
        for var source in rounds.joined().prefix(limit) {
            source.text = Self.excerpt(source.text, terms: terms)
            result.append(source)
        }
        return result
    }

    private static func excerpt(_ text: String, terms: [String]) -> String {
        guard text.count > 1200 else { return text }
        let match = terms.compactMap { text.range(of: $0, options: .caseInsensitive)?.lowerBound }.min() ?? text.startIndex
        let start = text.index(match, offsetBy: -200, limitedBy: text.startIndex) ?? text.startIndex
        return String(text[start...].prefix(1200))
    }
}
