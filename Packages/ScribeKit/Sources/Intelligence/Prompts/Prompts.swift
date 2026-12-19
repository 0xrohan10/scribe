import Core
import Foundation

enum Prompts {
    static let speakerGuidance = """
        "Me" labels the user's turns; "Them" labels guest turns and may include several people. \
        Use speaker names supplied in parentheses. Do not infer a specific guest's identity from the track label.
        """

    static func qaSystem(transcript: String, now: TimeInterval, vocabulary: [String] = []) -> String {
        """
        Answer the user's questions about this saved meeting. The reference point for time-relative questions \
        is \(now.clockString) from the start of the meeting.

        \(speakerGuidance) The transcript may contain errors; say when the evidence is unclear.

        Answer in a few sentences. When citing the \
        transcript, include the [m:ss] timestamp. If the question needs facts not in the transcript, use web \
        search when available and say what came from the web. If you don't know, say so.
        \(vocabularyNote(vocabulary))
        <transcript>
        \(transcript.isEmpty ? "(no saved transcript)" : transcript)
        </transcript>
        """
    }

    /// The user's spellings for names and terms the transcriber may have misheard. Empty when there are none.
    static func vocabularyNote(_ terms: [String]) -> String {
        guard !terms.isEmpty else { return "" }
        return "\nThe user's vocabulary, below, is how they spell names and terms; the transcript may have misheard them. "
            + "Use these spellings.\n<vocabulary>\n\(terms.joined(separator: "\n"))\n</vocabulary>\n"
    }

    static func webResults(_ results: [WebSearchResult]) -> String {
        "<web_results>\n"
            + results.enumerated().map { "[\($0.offset + 1)] \($0.element.title) — \($0.element.url.absoluteString)\n\($0.element.snippet)" }
            .joined(separator: "\n\n")
            + "\n</web_results>"
    }

    static func summarySystem(template: SummaryTemplate, vocabulary: [String] = []) -> String {
        """
        Summarize this saved meeting from its transcript and the user's notes. \(speakerGuidance)

        Give the user's notes the highest priority when deciding what to cover. They show what the user cared about. Include \
        every note, and put every flagged (★) note in `flagged`, restated clearly with any \
        relevant context from the transcript. Use the note timestamps to find the matching discussion.

        Be specific and concise. Don't invent owners or dates; use null when unknown. Use "Me" as the \
        owner for things the user committed to.

        In uncertainTerms, include only clear transcription errors in names or technical terms. Copy the \
        shortest matching whole word or phrase from the transcript into heard. The app replaces EVERY \
        occurrence with suggestion and saves it as a vocabulary rule. Give only the exact replacement \
        (1–4 words), with no explanation, qualifiers, alternatives, quotes or formatting. Put the reason \
        for the correction in explanation, in one short sentence based on meeting context. Never paraphrase. \
        If the spelling is unclear or the change only works in one context, omit it. Return [] if none qualify.
        \(vocabularyNote(vocabulary))\(template.instructions.isEmpty ? "" : "\nMeeting type: \(template.name). \(template.instructions)\n")
        Reply with only a JSON object of this shape:
        {
          "overview": "2–4 sentence summary",
          "decisions": ["…"],
          "actionItems": [{"task": "…", "owner": "name or null", "due": "when or null"}],
          "openQuestions": ["…"],
          "flagged": ["…"],
          "uncertainTerms": [{"heard": "Rowan", "suggestion": "Rohan", "explanation": "The notes spell the name Rohan."}]
        }
        """
    }

    static func summaryInput(meeting: Meeting, transcript: Transcript, notes: [Note]) -> String {
        let noteLines = notes.sorted { $0.timestamp < $1.timestamp }.map { note in
            "\(note.flagged ? "★ " : "")[\(note.timestamp.clockString)] \(note.text)"
        }
        let coverage = meeting.guestCoverageIssueAt == nil ? "" : """

            Scribe detected a problem with guest transcript coverage. State in the overview that guest coverage may \
            be incomplete. Distinguish the user's proposals and reports from documented guest agreement. Do not infer \
            guest agreement or commitments from silence, microphone text, or the user's notes alone. Put decisions \
            and commitments that depend on missing guest evidence in `openQuestions` as unconfirmed; do not put them \
            in `decisions` or `actionItems`.
            """
        return """
            Meeting: \(meeting.title)\(meeting.app.map { " (\($0.displayName))" } ?? "")\(coverage)

            <my_notes priority="high">
            \(noteLines.isEmpty ? "(no notes)" : noteLines.joined(separator: "\n"))
            </my_notes>

            <transcript>
            \(transcript.formatted())
            </transcript>
            """
    }
}
