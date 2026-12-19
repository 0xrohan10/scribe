#if DEBUG
import AppKit
import Core
import Intelligence
import Persistence
import Settings
import SwiftUI

/// `Scribe --screenshots <dir>` renders the main screens with demo data to PNGs, then quits.
/// Uses saved synthetic transcripts and an offline LLM.
@MainActor
enum ScreenshotMode {
    static let directory: URL? = {
        let args = CommandLine.arguments
        guard let i = args.firstIndex(of: "--screenshots"), i + 1 < args.count else { return nil }
        return URL(filePath: args[i + 1], directoryHint: .isDirectory)
    }()

    /// Shared by the preview model and the demo meetings, so the library sees them.
    private static let database = try! ScribeDatabase.inMemory()

    static func makeModel() -> AppModel {
        var settings = AppSettings()
        settings.webSearchProviderID = "parallel"
        settings.searchGateProviderID = "jev"
        return AppModel(preview: settings, secrets: DemoSecrets(), database: database)
    }

    static func run(model: AppModel, to dir: URL) async {
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let db = database
            let window = CGSize(width: 1280, height: 800)

            let roadmap = try await roadmapMeeting(db)
            let finished = try await finishedMeeting(db)
            await finished.ask("What does Acme Billing charge for usage-based plans?")
            try await organize(db, roadmap: roadmap.id, vendorCall: finished.id)
            await model.library.reload()
            model.libraryQuestions.ask("What did we decide about billing?") {
                MeetingLibraryQA(llm: DemoLibraryLLM(), search: db.meetingSearch)
            }
            while model.libraryQuestions.isAsking { await Task.yield() }
            try await db.todos.save(TodoItem(title: "Prepare questions for the next vendor call", notes: "Check the written quote and DPA.",
                                            owner: "Me", dueDate: Calendar.current.startOfDay(for: .now)))
            await model.todos.reload()

            let shots: [(String, MeetingViewModel?, Route)] = [
                ("1-saved-meeting", roadmap, .meeting), ("2-summary", finished, .meeting), ("3-note-highlight", finished, .meeting),
                ("4-settings", nil, .settings), ("5-library", finished, .meeting),
                ("6-ask-meetings", nil, .libraryQuestions),
                ("7-todos", nil, .todos),
            ]
            for (name, vm, route) in shots {
                if vm === finished {
                    finished.showSummary = name == "2-summary"
                    finished.focusedNote = name == "3-note-highlight" ? finished.notes.first { $0.flagged } : nil
                }
                model.display(vm, route: route)
                for (suffix, appearance) in [("", NSAppearance.Name.aqua), ("-dark", .darkAqua)] {
                    try await snapshot(MainView(app: model), size: window, appearance: appearance, to: dir.appending(path: "\(name)\(suffix).png"))
                }
            }
            print("Saved screenshots to \(dir.path)")
            exit(0)
        } catch {
            print("Screenshot failed: \(error)")
            exit(1)
        }
    }

    // MARK: Demo meetings

    private static func roadmapMeeting(_ db: ScribeDatabase) async throws -> MeetingViewModel {
        let meeting = try await UITestingMode.seedRoadmapMeeting(in: db)
        let vm = try await MeetingViewModel.review(
            meeting, transcripts: db.transcripts, noteRepository: db.notes, summaries: db.summaries,
            qa: QAEngine(llm: DemoLLM()), summarizer: nil, meetings: db.meetings)
        vm.updateDraft("! Billing migration is the main Q4 risk")
        await vm.commitDraft()
        vm.updateDraft("Ask legal about the DPA timeline")
        await vm.ask("What did they just say?")
        return vm
    }

    private static func finishedMeeting(_ db: ScribeDatabase) async throws -> MeetingViewModel {
        let meeting = Meeting(title: "Acme Billing — vendor call", app: .meet, startedAt: .now.addingTimeInterval(-3600), endedAt: .now.addingTimeInterval(-1800))
        try await db.meetings.save(meeting)
        let lines: [(Speaker, TimeInterval, String)] = [
            (.them, 4, "Thanks for making time. We'll walk through the migration plan and then pricing."),
            (.me, 12, "Great. Our main concern is moving existing subscriptions without double-charging anyone."),
            (.them, 21, "We run a dry-run import first, so you can diff every invoice before anything goes live."),
            (.me, 34, "How long did that take for customers our size?"),
            (.them, 41, "About two weeks end to end, mostly waiting on finance sign-off."),
            (.them, 58, "On pricing, usage-based plans are billed on volume, and there's a platform fee on top."),
            (.me, 71, "We'd need that in writing, and the budget for a second contractor isn't approved yet."),
            (.them, 83, "Understood. I'll send a quote and our standard DPA by Friday."),
            (.me, 95, "Perfect. Can we target the dry run for the week of the 10th?"),
            (.them, 101, "That works. Let's pencil in the 10th."),
        ]
        try await db.transcripts.upsert(
            lines.enumerated().map { i, line in
                let end = i + 1 < lines.count ? lines[i + 1].1 - 1 : line.1 + 5
                return TranscriptSegment(speaker: line.0, text: line.2, start: line.1, end: end, isFinal: true)
            }, meetingID: meeting.id)
        for (t, text, flagged) in [(22.0, "Dry-run import, diff invoices first", false), (72.0, "Contractor budget not approved", true), (84.0, "Quote + DPA from Acme by Friday", false)] {
            try await db.notes.save(Note(meetingID: meeting.id, text: text, timestamp: t, flagged: flagged))
        }
        try await db.summaries.save(
            MeetingSummary(
                meetingID: meeting.id, templateID: "sales",
                overview: "Acme walked through migrating existing subscriptions with a dry-run import and invoice diff. Pricing is volume-based plus a platform fee; a written quote is pending.",
                decisions: ["Run a dry-run import before going live", "Target the dry run for the week of the 10th"],
                actionItems: [
                    ActionItem(task: "Send a quote and standard DPA", owner: "Acme", due: "Friday"),
                    ActionItem(task: "Get finance sign-off on the migration plan", owner: "Me"),
                ],
                openQuestions: ["What's the platform fee at our volume?"],
                flagged: ["Budget for a second contractor isn't approved, so migration staffing is at risk"]))
        return try await MeetingViewModel.review(
            meeting, transcripts: db.transcripts, noteRepository: db.notes, summaries: db.summaries,
            qa: QAEngine(llm: DemoLLM()), summarizer: nil, meetings: db.meetings)
    }

    /// Folders, tags and a few older meetings so the library has something to show.
    private static func organize(_ db: ScribeDatabase, roadmap: UUID, vendorCall: UUID) async throws {
        let vendors = try await db.library.createFolder(named: "Vendors")
        let product = try await db.library.createFolder(named: "Product")
        let oneOnOnes = try await db.library.createFolder(named: "1:1s")
        try await db.library.move(meetingID: vendorCall, toFolder: vendors.id)
        try await db.library.setTags(["acme", "billing"], meetingID: vendorCall)
        try await db.library.move(meetingID: roadmap, toFolder: product.id)
        try await db.library.setTags(["roadmap", "q4"], meetingID: roadmap)
        let older: [(String, MeetingApp, Double, UUID?, [String])] = [
            ("Weekly sync with Priya", .teams, 2, oneOnOnes.id, ["career"]),
            ("Design review: onboarding", .zoom, 3, product.id, ["design", "q4"]),
            ("Candidate interview: backend", .meet, 5, nil, ["hiring"]),
        ]
        for (title, app, daysAgo, folder, tags) in older {
            let start = Date.now.addingTimeInterval(-daysAgo * 86_400)
            let meeting = Meeting(title: title, app: app, startedAt: start, endedAt: start.addingTimeInterval(1_800 + daysAgo * 300))
            try await db.meetings.save(meeting)
            try await db.library.move(meetingID: meeting.id, toFolder: folder)
            try await db.library.setTags(tags, meetingID: meeting.id)
        }
    }

    // MARK: Rendering

    private static func snapshot(_ view: some View, size: CGSize, appearance: NSAppearance.Name, to url: URL) async throws {
        let hosting = NSHostingView(rootView: view)
        hosting.frame = CGRect(origin: .zero, size: size)
        // Include the main window's title bar and buttons in screenshots.
        let window = NSWindow(
            contentRect: hosting.frame, styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        // One fixed appearance; offscreen rendering otherwise mixes light text into dark controls.
        window.appearance = NSAppearance(named: appearance)
        window.contentView = hosting
        window.setFrameOrigin(NSPoint(x: -20_000, y: -20_000))
        window.makeKeyAndOrderFront(nil)
        // Let event streams, async loads and layout settle.
        try await Task.sleep(for: .milliseconds(800))
        // Capture the title field without AppKit's active field editor.
        window.makeFirstResponder(nil)
        await Task.yield()
        guard let frame = hosting.superview else { throw CocoaError(.fileWriteUnknown) }
        frame.layoutSubtreeIfNeeded()
        guard let rep = frame.bitmapImageRepForCachingDisplay(in: frame.bounds) else { throw CocoaError(.fileWriteUnknown) }
        frame.cacheDisplay(in: frame.bounds, to: rep)
        try rep.representation(using: .png, properties: [:])?.write(to: url)
        window.close()
    }

}

private struct DemoSecrets: SecretStore {
    func secret(for key: String) -> String? { "demo-key" }
    func setSecret(_ value: String?, for key: String) throws {}
}

/// Quotes the real retrieved demo text so library screenshots exercise the retrieval path offline.
private struct DemoLibraryLLM: LLMProvider {
    let id = "demo-library"
    let capabilities = LLMCapabilities()

    func complete(_ req: LLMRequest) -> AsyncThrowingStream<LLMDelta, Error> {
        AsyncThrowingStream { out in
            do {
                struct Source: Decodable { let citation: Int; let quote: String }
                guard let system = req.system, let marker = system.range(of: "Retrieved sources (JSON):\n") else {
                    throw LLMError.api("Demo request has no retrieved sources.")
                }
                let sources = try JSONDecoder().decode([Source].self, from: Data(system[marker.upperBound...].utf8))
                out.yield(.text(sources.prefix(2).map { "“\($0.quote)” [\($0.citation)]" }.joined(separator: "\n\n")))
                out.finish()
            } catch { out.finish(throwing: error) }
        }
    }
}

/// Answers every question with the same canned, web-sourced reply.
private struct DemoLLM: LLMProvider {
    let id = "demo"
    let capabilities = LLMCapabilities(serverWebSearch: true)

    func complete(_ req: LLMRequest) -> AsyncThrowingStream<LLMDelta, Error> {
        AsyncThrowingStream { continuation in
            continuation.yield(.sources([WebSource(title: "Acme Billing — Pricing", url: URL(string: "https://example.com/acme/pricing")!)]))
            continuation.yield(
                .text(
                    "Acme's public pricing page lists usage-based plans as a percentage of billing volume plus a monthly platform fee. On the call they confirmed the same structure at [0:58] and promised a written quote by Friday [1:23]."
                ))
            continuation.yield(.done(stopReason: "end_turn"))
            continuation.finish()
        }
    }
}
#endif
