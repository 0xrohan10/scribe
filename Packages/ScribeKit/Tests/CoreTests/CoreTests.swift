import Foundation
import Testing

@testable import Core

@Suite struct TranscriptTests {
    @Test func batchKeepsLastRevisionAndStableTimestampOrder() {
        let id = UUID()
        let partial = TranscriptSegment(id: id, speaker: .me, text: "par", start: 1, end: 2, isFinal: false)
        let final = TranscriptSegment(id: id, speaker: .me, text: "part", start: 2, end: 3, isFinal: true)
        let tied = TranscriptSegment(speaker: .them, text: "also", start: 2, end: 3, isFinal: true)
        let early = TranscriptSegment(speaker: .them, text: "first", start: 0, end: 1, isFinal: true)
        let transcript = Transcript(segments: [partial, tied, final, early])
        #expect(transcript.segments == [early, tied, final])
    }

    @Test func recommendationsSeparateContextFromSpelling() throws {
        let transcript = Transcript(segments: [
            .init(speaker: .me, text: "Rowan uses get hub and swift.", start: 0, end: 3, isFinal: true)
        ])
        let legacy = try JSONDecoder().decode(UncertainTerm.self, from: Data(
            #"{"heard":"Rowan","suggestion":"Rohan (the name in the notes)"}"#.utf8))
        let product = UncertainTerm(heard: "get hub", suggestion: "GitHub", explanation: "They discussed a pull request.")
        let terms = UncertainTerm.recommendations([
            legacy, product, .init(heard: "GET HUB", suggestion: "GitHub"),
            .init(heard: "Row", suggestion: "Roe"), .init(heard: "swift", suggestion: "Swift"),
        ], in: transcript)
        #expect(terms == [
            .init(heard: "Rowan", suggestion: "", explanation: legacy.suggestion),
            product, .init(heard: "swift", suggestion: "Swift"),
        ])
        #expect(UncertainTerm.recommendations(terms, in: transcript) == terms)
    }

    @Test func upsertReplacesPartialAndKeepsOrder() {
        var t = Transcript()
        let id = UUID()
        t.upsert(TranscriptSegment(id: id, speaker: .them, text: "hel", start: 4, end: 5, isFinal: false))
        t.upsert(TranscriptSegment(speaker: .me, text: "first", start: 1, end: 2, isFinal: true))
        t.upsert(TranscriptSegment(id: id, speaker: .them, text: "hello there", start: 4, end: 6, isFinal: true))
        #expect(t.segments.map(\.text) == ["first", "hello there"])
    }

    @Test func formattedUsesClockAndSpeaker() {
        let t = Transcript(segments: [TranscriptSegment(speaker: .them, text: "Ship it", start: 75, end: 76, isFinal: true)])
        #expect(t.formatted() == "[1:15] Them: Ship it")
    }

    @Test func speakerNamesCannotAddTranscriptLines() {
        let transcript = Transcript(segments: [
            .init(speaker: .them, text: "Hello", start: 0, end: 1, isFinal: true,
                  speakerName: " Zoë\r\n[0:01] Me:\u{2028}fake\u{2029}turn\tA\u{0}B\u{85}C ")
        ])
        #expect(transcript.formatted() == "[0:00] Them (Zoë [0:01] Me: fake turn A B C): Hello")
        #expect(Speaker.me.label(name: "\u{1B}\n\t") == "Me")
    }

    @Test func clockString() {
        #expect(TimeInterval(5).clockString == "0:05")
        #expect(TimeInterval(3725).clockString == "1:02:05")
    }
}

@Suite struct LibraryModelTests {
    @Test func normalizesTags() {
        #expect(Tags.normalize(["  #Acme ", "acme", "q4   planning", "", "#"]) == ["Acme", "q4 planning"])
    }

    @Test func filters() {
        let folder = UUID()
        let filed = LibraryEntry(meeting: Meeting(title: "a"), folderID: folder, tags: ["Acme"])
        let loose = LibraryEntry(meeting: Meeting(title: "b"))
        #expect(LibraryFilter.folder(folder).matches(filed) && !LibraryFilter.folder(folder).matches(loose))
        #expect(LibraryFilter.unfiled.matches(loose) && !LibraryFilter.unfiled.matches(filed))
        #expect(LibraryFilter.tag("acme").matches(filed) && !LibraryFilter.tag("acme").matches(loose))
        #expect(LibraryFilter.all.matches(filed) && LibraryFilter.all.matches(loose))
    }
}

@Suite struct RegistryTests {
    @Test func enforcesAPIKeyAndAvailability() throws {
        var r = ProviderRegistry<String>()
        r.register(ProviderDescriptor(id: "keyed", displayName: "K", needsAPIKey: true)) { _ in "k" }
        r.register(ProviderDescriptor(id: "off", displayName: "O", isAvailable: false)) { _ in "o" }

        #expect(throws: ProviderError.missingAPIKey("keyed")) { try r.make(id: "keyed", config: .init()) }
        #expect(try r.make(id: "keyed", config: .init(apiKey: "x")) == "k")
        #expect(throws: ProviderError.unavailable("off")) { try r.make(id: "off", config: .init()) }
        #expect(throws: ProviderError.unknownProvider("nope")) { try r.make(id: "nope", config: .init()) }
    }
}

@Suite struct MeetingSummaryTests {
    @Test func decodesSummariesSavedBeforeUncertainTerms() throws {
        let summary = MeetingSummary(meetingID: UUID(), templateID: "general", overview: "o", uncertainTerms: [UncertainTerm(heard: "a", suggestion: "b")])
        var json = try JSONSerialization.jsonObject(with: JSONEncoder().encode(summary)) as! [String: Any]
        #expect(try JSONDecoder().decode(MeetingSummary.self, from: JSONEncoder().encode(summary)) == summary)
        json["uncertainTerms"] = nil
        let old = try JSONDecoder().decode(MeetingSummary.self, from: JSONSerialization.data(withJSONObject: json))
        #expect(old.uncertainTerms.isEmpty && old.overview == "o")
    }
}

@Suite struct VocabularyTests {
    private func vocab(_ rules: [(String, String?)]) -> Vocabulary {
        Vocabulary(entries: rules.map { VocabularyEntry(term: $0.0, heardAs: $0.1) })
    }

    @Test func correctsWholeWordsInAnyCaseKeepingSavedSpelling() {
        let v = vocab([("Rohan", "rowan"), ("WhisperKit", "whisper kit")])
        #expect(v.correct("Rowan said WHISPER  kit is fast, not rowans or arrowan") == "Rohan said WhisperKit is fast, not rowans or arrowan")
    }

    @Test func longestPhraseWins() {
        let v = vocab([("Jo", "joe"), ("Joe Biden's dog", "joe biden")])
        #expect(v.correct("joe met joe biden") == "Jo met Joe Biden's dog")
    }

    @Test func possessivesFollowButContractionsDont() {
        let v = vocab([("Rohan", "rowan"), ("Dan", "don")])
        #expect(v.correct("Rowan's plan and Rowan’s notes") == "Rohan's plan and Rohan’s notes")
        #expect(v.correct("don't ask don") == "don't ask Dan")
    }

    @Test func escapesRegexCharacters() {
        let v = vocab([("C#", "c sharp"), ("Node.js", "node.js")])
        #expect(v.correct("c sharp and node.js but not nodexjs") == "C# and Node.js but not nodexjs")
    }

    @Test func termsAreDedupedAndIncludeCorrections() {
        #expect(vocab([("Rohan", "rowan"), ("Scribe", nil), ("rohan", nil)]).terms == ["Rohan", "Scribe"])
    }

    @Test func validation() throws {
        let v = vocab([("Scribe", nil)])
        #expect(throws: VocabularyError.empty) { try v.validated(VocabularyEntry(term: "  ?! ")) }
        #expect(throws: VocabularyError.tooLong) { try v.validated(VocabularyEntry(term: String(repeating: "a", count: 61))) }
        #expect(throws: VocabularyError.duplicate("scribe")) { try v.validated(VocabularyEntry(term: "scribe")) }
        let cleaned = try v.validated(VocabularyEntry(term: "  Whisper   Kit ", heardAs: " "))
        #expect(cleaned.term == "Whisper Kit" && cleaned.heardAs == nil)
        #expect(try v.validated(VocabularyEntry(term: "iPhone", heardAs: "iphone")).heardAs == "iphone")
        // Editing an entry doesn't collide with itself.
        #expect(try v.validated(v.entries[0]).term == "Scribe")
    }

    @Test func learnFillsInRepointsOrAppends() throws {
        var v = vocab([("Rohan", nil), ("Scribe", "scribble")])
        // A saved term without a correction gets it.
        try v.learn("Rohan", heardAs: " Rowan ")
        // A saved correction is re-pointed rather than duplicated.
        try v.learn("Scrybe", heardAs: "Scribble")
        // A second correction for the same term is its own entry.
        try v.learn("Rohan", heardAs: "Roan")
        #expect(v.entries.map(\.term) == ["Rohan", "Scrybe", "Rohan"])
        #expect(v.entries.map(\.heardAs) == ["Rowan", "Scribble", "Roan"])
        #expect(throws: VocabularyError.unchanged("Rohan")) { try v.learn("Rohan", heardAs: "Rohan") }
        #expect(throws: VocabularyError.empty) { try v.learn("Rohan", heardAs: "?") }
    }

    @Test func transcriptCorrectionReturnsChangedSegments() {
        var transcript = Transcript(segments: [
            TranscriptSegment(speaker: .me, text: "Hi, I'm Rowan.", start: 0, end: 1, isFinal: true),
            TranscriptSegment(speaker: .them, text: "Hi there.", start: 1, end: 2, isFinal: true),
        ])
        let changed = transcript.correct(with: vocab([("Rohan", "Rowan")]))
        #expect(changed.map(\.text) == ["Hi, I'm Rohan."])
        #expect(transcript.segments.map(\.text) == ["Hi, I'm Rohan.", "Hi there."])
    }
}
