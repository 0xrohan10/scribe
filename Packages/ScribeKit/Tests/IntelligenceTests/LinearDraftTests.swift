import Core
import Intelligence
import Testing

@Suite struct LinearDraftTests {
    private let meeting = Meeting(title: "Customer review")
    private let transcript = Transcript(segments: [
        .init(speaker: .me, text: "Can we add filters?", start: 2, end: 4, isFinal: true),
        .init(speaker: .them, text: "CSV drops the last row.", start: 65.5, end: 68, isFinal: true, speakerName: "Sam"),
    ])

    @Test func restoresBulletOrderAndUsesOnlyTranscriptCitations() async throws {
        let llm = DraftLLM(reply: """
            ```json
            {"drafts":[
              {"bulletIndex":1,"title":"Add filters","problem":"Too many rows.","requestedOutcome":"Filter rows.","segmentIndex":0},
              {"bulletIndex":0,"title":"Fix CSV","problem":"Row missing.","requestedOutcome":"Export all rows.","segmentIndex":1,"quote":"Invented"}
            ]}
            ```
            """)
        let drafts = try await LinearDraftGenerator(llm: llm).drafts(
            bullets: ["Fix export", "Filter rows"], meeting: meeting, transcript: transcript)
        try #require(drafts.map(\.title) == ["Fix CSV", "Add filters"])
        #expect(drafts[0].id != drafts[1].id)
        let body = drafts[0].description
        #expect(body.contains("Row missing."))
        #expect(body.contains("Export all rows."))
        #expect(body.contains(meeting.title))
        #expect(body.contains("> [1:05] Them (Sam): CSV drops the last row."))
        #expect(!body.contains("Invented"))
        #expect(drafts[1].description.contains("> [0:02] Me: Can we add filters?"))
    }

    @Test(arguments: ["-1", "2", "null"])
    func unsupportedSourceKeepsMeetingOnly(index: String) async throws {
        let llm = DraftLLM(reply: """
            {"drafts":[{"bulletIndex":0,"title":"Add sorting","problem":"Unsorted.","requestedOutcome":"Sort rows.","segmentIndex":\(index)}]}
            """)
        let drafts = try await LinearDraftGenerator(llm: llm).drafts(
            bullets: ["Sort rows"], meeting: meeting, transcript: transcript)
        let draft = try #require(drafts.first)
        #expect(draft.description.contains(meeting.title))
        #expect(!draft.description.contains(">"))
    }

    @Test func duplicateBulletIndicesFail() async {
        let issue = #"{"bulletIndex":0,"title":"Fix CSV","problem":"Missing row.","requestedOutcome":"Export all rows."}"#
        let llm = DraftLLM(reply: #"{"drafts":[\#(issue),\#(issue)]}"#)
        await #expect(throws: LLMError.self) {
            try await LinearDraftGenerator(llm: llm).drafts(
                bullets: ["Fix CSV", "Filter rows"], meeting: meeting, transcript: transcript)
        }
    }

    @Test func noBulletsSkipsCompletion() async throws {
        let drafts = try await LinearDraftGenerator(llm: DraftLLM(reply: nil)).drafts(
            bullets: [], meeting: meeting, transcript: transcript)
        #expect(drafts.isEmpty)
    }
}

private struct DraftLLM: LLMProvider {
    let id = "draft-test"
    let capabilities = LLMCapabilities()
    let reply: String?

    func complete(_ req: LLMRequest) -> AsyncThrowingStream<LLMDelta, Error> {
        AsyncThrowingStream { continuation in
            if let reply {
                continuation.yield(.text(reply))
            } else {
                Issue.record("An empty selection sent meeting data to the AI provider")
            }
            continuation.finish()
        }
    }
}
