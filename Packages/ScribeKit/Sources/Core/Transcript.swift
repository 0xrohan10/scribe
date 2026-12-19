import Foundation

public enum Speaker: String, Sendable, Codable, Hashable {
    case me
    case them

    public func label(name: String?) -> String {
        let role = self == .me ? "Me" : "Them"
        guard let name else { return role }
        let separators = CharacterSet.controlCharacters.union(.newlines)
        let label = name.components(separatedBy: separators)
            .filter { !$0.isEmpty }.joined(separator: " ").trimmingCharacters(in: .whitespaces)
        return label.isEmpty ? role : "\(role) (\(label))"
    }
}

public struct TranscriptSegment: Sendable, Identifiable, Hashable, Codable {
    public let id: UUID
    public var speaker: Speaker
    public var speakerID: String?
    public var speakerName: String?
    public var text: String
    /// Seconds from the start of the meeting.
    public var start: TimeInterval
    public var end: TimeInterval
    /// Partial segments are re-emitted with the same `id` until a final one replaces them.
    public var isFinal: Bool

    public init(id: UUID = UUID(), speaker: Speaker, text: String, start: TimeInterval, end: TimeInterval, isFinal: Bool,
                speakerID: String? = nil, speakerName: String? = nil) {
        self.id = id
        self.speaker = speaker
        self.speakerID = speakerID
        self.speakerName = speakerName
        self.text = text
        self.start = start
        self.end = end
        self.isFinal = isFinal
    }

    public var speakerLabel: String { speaker.label(name: speakerName) }
}

/// Meeting transcript: segments ordered by start time, partials replaced in place by id.
public struct Transcript: Sendable, Equatable {
    public private(set) var segments: [TranscriptSegment] = []

    public init(segments: [TranscriptSegment] = []) {
        // Keep the last revision of each ID. Stable sorting preserves arrival order for ties.
        var seen = Set<UUID>(minimumCapacity: segments.count)
        let latest = segments.reversed().filter { seen.insert($0.id).inserted }
        self.segments = latest.reversed().sorted { $0.start < $1.start }
    }

    public mutating func upsert(_ segment: TranscriptSegment) {
        if let i = segments.firstIndex(where: { $0.id == segment.id }) {
            segments.remove(at: i)
        }
        let insertAt = segments.lastIndex(where: { $0.start <= segment.start }).map { $0 + 1 } ?? 0
        segments.insert(segment, at: insertAt)
    }

    /// Rewrites every segment with `vocabulary`'s corrections and returns the ones that changed.
    public mutating func correct(with vocabulary: Vocabulary) -> [TranscriptSegment] {
        let correct = vocabulary.makeCorrection()
        var changed: [TranscriptSegment] = []
        for i in segments.indices {
            let text = correct(segments[i].text)
            guard text != segments[i].text else { continue }
            segments[i].text = text
            changed.append(segments[i])
        }
        return changed
    }

    public var isEmpty: Bool { segments.isEmpty }
    public var duration: TimeInterval { segments.map(\.end).max() ?? 0 }

    /// Segments that overlap `[from, to]`.
    public func segments(from: TimeInterval, to: TimeInterval) -> [TranscriptSegment] {
        segments.filter { $0.end >= from && $0.start <= to }
    }

    /// Plain-text rendering used as LLM context: `[m:ss] Me: …`.
    public func formatted(_ subset: [TranscriptSegment]? = nil) -> String {
        (subset ?? segments)
            .filter { !$0.text.isEmpty }
            .map { "[\($0.start.clockString)] \($0.speakerLabel): \($0.text)" }
            .joined(separator: "\n")
    }
}
