import Core
import Foundation
import GRDB
import Testing
@testable import Persistence

@Test func upgradeKeepsMeetingsAndLinksAcrossReopen() async throws {
    let directory = URL.temporaryDirectory.appending(path: UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let file = directory.appending(path: "library.sqlite")
    let meeting = Meeting(title: "Existing meeting")
    do {
        let queue = try DatabaseQueue(path: file.path)
        try ScribeDatabase.migrator.migrate(queue, upTo: "v7-manual-unfiling")
        try await GRDBMeetingRepository(writer: queue).save(meeting)
    }
    let url = URL(string: "https://linear.app/test/issue/T-1")!
    do {
        let upgraded = try ScribeDatabase(url: file)
        let links = LinearLinks(database: upgraded)
        try await links.save(meetingID: meeting.id, identifier: "T-1", url: url)
        try await links.save(meetingID: meeting.id, identifier: "T-1", url: url)
        try await upgraded.summaries.save(MeetingSummary(meetingID: meeting.id, templateID: "general", overview: "Updated"))
    }
    let reopened = try ScribeDatabase(url: file)
    #expect(try await reopened.meetings.meeting(id: meeting.id)?.title == "Existing meeting")
    let saved = try await LinearLinks(database: reopened).load(meetingID: meeting.id)
    #expect(saved.map(\.identifier) == ["T-1"])
    #expect(saved.first?.url == url)
}
