#if DEBUG
import Core
import Fixtures
import Foundation
import Persistence
import Settings

/// `Scribe --ui-testing <dir>` reviews a synthetic saved meeting with an offline LLM.
@MainActor
enum UITestingMode {
    static let directory: URL? = {
        let args = CommandLine.arguments
        guard let i = args.firstIndex(of: "--ui-testing"), i + 1 < args.count else { return nil }
        return URL(filePath: args[i + 1], directoryHint: .isDirectory)
    }()

    static func makeModel(in dir: URL) -> AppModel {
        let database: ScribeDatabase
        do {
            database = try ScribeDatabase(url: dir.appending(path: "scribe.sqlite"))
        } catch {
            fatalError("UI testing: couldn't open the database in \(dir.path): \(error)")
        }
        let model = AppModel(uiTesting: AppSettings(), secrets: NoSecrets(), database: database, llm: EchoLLM())
        Task {
            do {
                if try await database.meetings.recent(limit: 1).isEmpty {
                    _ = try await seedRoadmapMeeting(in: database)
                }
                await model.refreshRecent()
            } catch {
                model.lastError = "Couldn't load the UI test fixture: \(error.localizedDescription)"
            }
        }
        return model
    }

    static func seedRoadmapMeeting(in db: ScribeDatabase) async throws -> Meeting {
        let start = Date(timeIntervalSince1970: 1_750_000_000)
        let meeting = Meeting(title: "Q4 roadmap review", app: .zoom, startedAt: start, endedAt: start.addingTimeInterval(60))
        try await db.meetings.save(meeting)
        try await db.transcripts.upsert([
            TranscriptSegment(speaker: .them, text: "Thanks everyone for joining. Let's review the billing migration.", start: 0, end: 8, isFinal: true,
                              speakerID: "guest-1", speakerName: "Alex"),
            TranscriptSegment(speaker: .me, text: "We'll run a dry run before we move subscriptions.", start: 10, end: 17, isFinal: true),
            TranscriptSegment(speaker: .them, text: "Let's ask legal for the DPA timeline this week.", start: 20, end: 27, isFinal: true,
                              speakerID: "guest-1", speakerName: "Alex"),
        ], meetingID: meeting.id)
        return meeting
    }
}

actor TestLinearService: LinearService {
    private var count = 0

    func workspace() -> LinearWorkspace {
        LinearWorkspace(name: "Offline test", teams: [.init(id: "test", name: "Engineering")])
    }

    func projects(teamID: String) -> [LinearOption] {
        [.init(id: "billing", name: "Billing")]
    }

    func create(id: UUID, title: String, description: String, teamID: String, projectID: String?) -> LinearIssue {
        count += 1
        return LinearIssue(identifier: "TEST-\(count)", url: URL(string: "https://example.invalid/\(count)")!)
    }
}

private struct NoSecrets: SecretStore {
    func secret(for key: String) -> String? { nil }
    func setSecret(_ value: String?, for key: String) throws {}
}
#endif
