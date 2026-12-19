import Core
import Foundation
import Intelligence
import Persistence
import Testing

struct LinearBatchTests {
    @Test func privateStorageReplacesAndRemovesKey() throws {
        let dir = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = LinearKeyStore(directory: dir)
        try store.save(UUID().uuidString)
        let replacement = UUID().uuidString
        try store.save(" \(replacement)\n")
        #expect(throws: CocoaError.self) { try store.save("invalid\ninput") }
        #expect(try LinearKeyStore(directory: dir).load() == replacement)
        let files = try FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)
        try #require(files.count == 1)
        let manager = FileManager.default
        #expect(try manager.attributesOfItem(atPath: files[0].path)[.posixPermissions] as? Int == 0o600)
        #expect(try manager.attributesOfItem(atPath: dir.path)[.posixPermissions] as? Int == 0o700)
        #expect(try dir.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup == true)
        try store.remove()
        #expect(!store.isConfigured)
    }

    @MainActor @Test func partialFailureKeepsOnlyUnconfirmedDrafts() async throws {
        let db = try ScribeDatabase.inMemory()
        let links = LinearLinks(database: db)
        let meeting = Meeting(title: "Review")
        try await db.meetings.save(meeting)
        let service = PartialFailure()
        let batch = LinearBatch()
        batch.teamID = "a"
        await batch.loadProjects(using: service)
        batch.projectID = "a-project"
        batch.teamID = "b"
        await batch.loadProjects(using: service)
        #expect(batch.projectID == nil)
        #expect(batch.projects.map(\.id) == ["b-project"])
        batch.phase = .reviewing
        batch.drafts = ["First", "Second"].map { LinearDraft(title: $0, description: "Notes") }
        let originalIDs = batch.drafts.map(\.id)
        await batch.submit(using: service, meetingID: meeting.id, links: links)
        #expect(batch.drafts.map(\.title) == ["Second"])
        #expect(batch.canCreate)
        #expect(try await links.load(meetingID: meeting.id).map(\.identifier) == ["B-1"])
        await batch.submit(using: service, meetingID: meeting.id, links: links)
        #expect(batch.phase == .finished)
        #expect(await service.submitted == [originalIDs[0], originalIDs[1], originalIDs[1]])
        #expect(try await links.load(meetingID: meeting.id).map(\.identifier) == ["B-1", "B-3"])
        try await db.meetings.delete(id: meeting.id)
        #expect(try await links.load(meetingID: meeting.id).isEmpty)
    }
}

private actor PartialFailure: LinearService {
    var submitted: [UUID] = []
    func workspace() -> LinearWorkspace { LinearWorkspace(name: "Test", teams: []) }
    func projects(teamID: String) -> [LinearOption] { [.init(id: "\(teamID)-project", name: "Project")] }
    func create(id: UUID, title: String, description: String, teamID: String, projectID: String?) throws -> LinearIssue {
        submitted.append(id)
        let attempts = submitted.count
        if attempts == 2 { throw URLError(.timedOut) }
        return LinearIssue(identifier: "B-\(attempts)", url: URL(string: "https://linear.app/test/issue/B-\(attempts)")!)
    }
}
