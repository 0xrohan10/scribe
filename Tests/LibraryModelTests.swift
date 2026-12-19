import Core
import Foundation
import Persistence
import Testing

@MainActor
struct LibraryModelTests {
    @Test func sidebarCountsFollowMovesAndTagChanges() async throws {
        let db = try ScribeDatabase.inMemory()
        let model = LibraryModel(repository: db.library)
        let folder = try await db.library.createFolder(named: "Projects")
        let first = Meeting(title: "Kickoff", startedAt: .distantPast)
        let second = Meeting(title: "Review")
        try await db.meetings.save(first)
        try await db.meetings.save(second)
        try await db.library.setTags(["team"], meetingID: first.id)
        try await db.library.setTags(["Team"], meetingID: second.id)
        await model.reload()
        #expect(model.visibleEntries.map(\.id) == [second.id, first.id])
        #expect(model.tags == [TagCount(name: "Team", count: 2)])
        #expect(model.count(in: folder) == 0)

        await model.move(first.id, to: folder.id)
        model.selection = .folder(folder.id)
        #expect(model.visibleEntries.map(\.id) == [first.id])
        #expect(model.count(in: folder) == 1)
        await model.removeTag("Team", from: second.id)
        #expect(model.tags == [TagCount(name: "team", count: 1)])
        await model.move(first.id, to: nil)
        #expect(model.count(in: folder) == 0)
        #expect(model.visibleEntries.isEmpty)
    }
}
