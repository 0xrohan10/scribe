import Core
import Foundation

/// Answers by describing what it was sent, so you can see what reached the model.
/// Summary requests get a JSON summary built from the prompt's transcript and notes.
public struct EchoLLM: LLMProvider {
    public let id = "echo"
    public let capabilities = LLMCapabilities()

    public init() {}

    public func complete(_ req: LLMRequest) -> AsyncThrowingStream<LLMDelta, Error> {
        let text: String
        if req.system?.hasPrefix("Write one Linear issue draft per bullet.") == true {
            let lines = Self.lines(in: req.messages.last?.content ?? "")
            let bullets = lines.drop(while: { $0 != "Bullets:" }).dropFirst().prefix(while: { $0 != "Transcript:" })
            let drafts: [[String: Any]] = bullets.enumerated().map { index, bullet in
                ["bulletIndex": index, "title": bullet, "problem": "Billing migration risk.",
                 "requestedOutcome": "Complete a dry run.", "segmentIndex": 1]
            }
            text = String(decoding: try! JSONSerialization.data(withJSONObject: ["drafts": drafts]), as: UTF8.self)
        } else {
            text = (req.system ?? "").contains("Reply with only a JSON object") ? Self.summary(req) : Self.answer(req)
        }
        return AsyncThrowingStream { continuation in
            continuation.yield(.text(text))
            continuation.yield(.done(stopReason: "end_turn"))
            continuation.finish()
        }
    }

    private static func answer(_ req: LLMRequest) -> String {
        let transcriptLines = lines(in: req.system ?? "").filter { $0.hasPrefix("[") }
        let question = req.messages.last?.content ?? ""
        return "(echo) “\(question)” with \(transcriptLines.count) transcript lines, \(req.messages.count - 1) earlier messages, \(req.system?.count ?? 0) chars of system prompt."
    }

    private static func summary(_ req: LLMRequest) -> String {
        let input = lines(in: req.messages.last?.content ?? "")
        let transcript = input.drop(while: { $0 != "<transcript>" }).prefix(while: { $0 != "</transcript>" }).filter { $0.hasPrefix("[") }
        let notes = input.drop(while: { !$0.hasPrefix("<my_notes") }).prefix(while: { $0 != "</my_notes>" }).filter { $0.hasPrefix("★ [") || $0.hasPrefix("[") }
        let payload: [String: Any] = [
            "overview": "(echo) \(transcript.count) transcript lines and \(notes.count) notes.",
            "decisions": [],
            "actionItems": notes.filter { !$0.hasPrefix("★") }.map { ["task": $0, "owner": "Me"] },
            "openQuestions": transcript.filter { $0.hasSuffix("?") },
            "flagged": notes.filter { $0.hasPrefix("★") },
        ]
        let data = try! JSONSerialization.data(withJSONObject: payload, options: [.prettyPrinted, .sortedKeys])
        return String(decoding: data, as: UTF8.self)
    }

    private static func lines(in text: String) -> [String] {
        text.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
    }
}
