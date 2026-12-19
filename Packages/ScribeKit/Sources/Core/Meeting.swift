import Foundation

public enum MeetingApp: Sendable, Hashable, Codable {
    case zoom
    case teams
    case meet
    case other(String)

    public var displayName: String {
        switch self {
        case .zoom: "Zoom"
        case .teams: "Microsoft Teams"
        case .meet: "Google Meet"
        case .other(let name): name
        }
    }
}

public struct Meeting: Sendable, Identifiable, Hashable, Codable {
    public let id: UUID
    public var title: String
    public var app: MeetingApp?
    public var startedAt: Date
    public var endedAt: Date?
    public var templateID: String
    public var micAudioPath: String?
    public var systemAudioPath: String?
    /// When Scribe first detected that guest transcription coverage could be incomplete.
    public var guestCoverageIssueAt: Date?

    public init(
        id: UUID = UUID(), title: String, app: MeetingApp? = nil, startedAt: Date = .now, endedAt: Date? = nil,
        templateID: String = SummaryTemplate.general.id, micAudioPath: String? = nil, systemAudioPath: String? = nil,
        guestCoverageIssueAt: Date? = nil
    ) {
        self.id = id
        self.title = title
        self.app = app
        self.startedAt = startedAt
        self.endedAt = endedAt
        self.templateID = templateID
        self.micAudioPath = micAudioPath
        self.systemAudioPath = systemAudioPath
        self.guestCoverageIssueAt = guestCoverageIssueAt
    }
}

public struct Note: Sendable, Identifiable, Hashable, Codable {
    public let id: UUID
    public let meetingID: UUID
    public var text: String
    /// Position of the note in the transcript, in seconds.
    public var timestamp: TimeInterval
    public var flagged: Bool
    public var createdAt: Date

    public init(id: UUID = UUID(), meetingID: UUID, text: String, timestamp: TimeInterval, flagged: Bool = false, createdAt: Date = .now) {
        self.id = id
        self.meetingID = meetingID
        self.text = text
        self.timestamp = timestamp
        self.flagged = flagged
        self.createdAt = createdAt
    }
}

public struct ActionItem: Sendable, Hashable, Codable {
    public var task: String
    public var owner: String?
    public var due: String?

    public init(task: String, owner: String? = nil, due: String? = nil) {
        self.task = task
        self.owner = owner
        self.due = due
    }
}

public struct MeetingSummary: Sendable, Hashable, Codable {
    public var meetingID: UUID
    public var templateID: String
    public var overview: String
    public var decisions: [String]
    public var actionItems: [ActionItem]
    public var openQuestions: [String]
    /// Items the user flagged in their notes, as the model restated them.
    public var flagged: [String]
    /// Words the model thinks the transcriber misheard, for the user to fix or dismiss.
    public var uncertainTerms: [UncertainTerm]
    public var createdAt: Date

    public init(
        meetingID: UUID, templateID: String, overview: String, decisions: [String] = [], actionItems: [ActionItem] = [],
        openQuestions: [String] = [], flagged: [String] = [], uncertainTerms: [UncertainTerm] = [], createdAt: Date = .now
    ) {
        self.meetingID = meetingID
        self.templateID = templateID
        self.overview = overview
        self.decisions = decisions
        self.actionItems = actionItems
        self.openQuestions = openQuestions
        self.flagged = flagged
        self.uncertainTerms = uncertainTerms
        self.createdAt = createdAt
    }

    // Summaries saved before `uncertainTerms` existed have no such key.
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        meetingID = try c.decode(UUID.self, forKey: .meetingID)
        templateID = try c.decode(String.self, forKey: .templateID)
        overview = try c.decode(String.self, forKey: .overview)
        decisions = try c.decode([String].self, forKey: .decisions)
        actionItems = try c.decode([ActionItem].self, forKey: .actionItems)
        openQuestions = try c.decode([String].self, forKey: .openQuestions)
        flagged = try c.decode([String].self, forKey: .flagged)
        uncertainTerms = try c.decodeIfPresent([UncertainTerm].self, forKey: .uncertainTerms) ?? []
        createdAt = try c.decode(Date.self, forKey: .createdAt)
    }
}

/// A word in the transcript that looks misheard, and what the model thinks was said.
public struct UncertainTerm: Sendable, Hashable, Codable {
    /// As the transcript has it, e.g. "Rowan".
    public var heard: String
    /// The model's best guess, e.g. "Rohan".
    public var suggestion: String
    public var explanation: String?

    public init(heard: String, suggestion: String, explanation: String? = nil) {
        self.heard = heard
        self.suggestion = suggestion
        self.explanation = explanation
    }

    /// Use the same matching rules as Fix, including whole words and case-only changes.
    public func changes(_ transcript: Transcript) -> Bool {
        let rule = Vocabulary(entries: [.init(term: suggestion, heardAs: heard)])
        let correct = rule.makeCorrection()
        return transcript.segments.contains { $0.isFinal && correct($0.text) != $0.text }
    }

    /// Keep mixed output as context and let the user supply the spelling.
    private var suggestedSpelling: String? {
        let text = suggestion.trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.count <= Vocabulary.maxLength, text.split(separator: " ").count <= 4,
            text.contains(where: { $0.isLetter || $0.isNumber }),
            text.wholeMatch(of: /[\p{L}\p{M}\p{N}._+#&'’ -]+/) != nil,
            !text.hasSuffix("."),
            text.lowercased().firstMatch(of: /\b(likely|possibly|probably|perhaps|maybe|means|meant|because|should be|or|i think)\b/) == nil
        else { return nil }
        return text
    }

    public static func recommendations(_ terms: [Self], in transcript: Transcript) -> [Self] {
        var seen = Set<String>()
        return terms.compactMap { candidate in
            guard let heard = try? Vocabulary().validated(.init(term: candidate.heard)).term else { return nil }
            let spelling = candidate.suggestedSpelling
            let context = [spelling == nil ? candidate.suggestion : nil, candidate.explanation]
                .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }.joined(separator: "\n")
            guard spelling != heard, spelling != nil || !context.isEmpty else { return nil }
            let term = Self(heard: heard, suggestion: spelling ?? "", explanation: context.isEmpty ? nil : context)
            guard term.changes(transcript), seen.insert(heard.lowercased()).inserted else { return nil }
            return term
        }
    }
}

public struct SummaryTemplate: Sendable, Identifiable, Hashable, Codable {
    public let id: String
    public var name: String
    /// Extra guidance appended to the summary prompt.
    public var instructions: String

    public init(id: String, name: String, instructions: String) {
        self.id = id
        self.name = name
        self.instructions = instructions
    }

    public static let general = SummaryTemplate(id: "general", name: "General", instructions: "")
}

public protocol MeetingSummarizer: Sendable {
    func summarize(meeting: Meeting, transcript: Transcript, notes: [Note]) async throws -> MeetingSummary
}
