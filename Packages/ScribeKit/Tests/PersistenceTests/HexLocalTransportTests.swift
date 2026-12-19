import Darwin
import Foundation
import Testing

@testable import Persistence

@Suite struct HexLocalTransportTests {
    @Test func authenticatedFinishedEventImportsIntoScribeLibrary() async throws {
        let token = "hex_" + String(repeating: "b", count: 64)
        let listener = socket(AF_INET, SOCK_STREAM, 0)
        try #require(listener >= 0)
        defer { close(listener) }
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        var length = socklen_t(address.sin_len)
        try withUnsafeMutablePointer(to: &address) { pointer in
            try pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                try #require(bind(listener, $0, length) == 0)
                try #require(getsockname(listener, $0, &length) == 0)
            }
        }
        try #require(listen(listener, 1) == 0)
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let discovery = directory.appending(path: "local-api.json")
        let document = """
            {"port":\(UInt16(bigEndian: address.sin_port)),"apiVersion":"2","pid":\(getpid()),"token":"\(token)"}
            """
        try Data(document.utf8).write(to: discovery)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: discovery.path)
        DispatchQueue.global().async {
            var descriptor = pollfd(fd: listener, events: Int16(POLLIN), revents: 0)
            guard poll(&descriptor, 1, 5000) == 1 else { return }
            let client = accept(listener, nil, nil)
            guard client >= 0 else { return }
            defer { close(client) }
            var timeout = timeval(tv_sec: 5, tv_usec: 0)
            setsockopt(client, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout.size(ofValue: timeout)))
            var request = Data()
            var byte: UInt8 = 0
            while !request.suffix(4).elementsEqual("\r\n\r\n".utf8) {
                guard request.count < 16384, read(client, &byte, 1) == 1 else { return }
                request.append(byte)
            }
            let headers = String(decoding: request, as: UTF8.self).components(separatedBy: "\r\n")
            guard headers.first == "GET /meetings/events HTTP/1.1",
                  headers.contains(where: { $0.lowercased() == "authorization: bearer \(token)" }) else { return }
            let response = "HTTP/1.1 200 OK\r\nContent-Type: text/event-stream\r\nConnection: close\r\n\r\n"
                + ": keep-alive\n\ndata: {\"type\":\"meeting.finished\",\"id\":\"1730700000000-42\"}\n\n"
            var enabled: Int32 = 1
            setsockopt(client, SOL_SOCKET, SO_NOSIGPIPE, &enabled, socklen_t(MemoryLayout.size(ofValue: enabled)))
            _ = response.withCString { write(client, $0, response.utf8.count) }
        }
        // The first list sees no meeting. Only the event can cause the second list and exact-ID show.
        let executable = directory.appending(path: "fixture-cli")
        let script = #"""
            #!/bin/sh
            meeting='{"id":"1730700000000-42","timestamp_ms":1730700000000,"duration_ms":2000,"title":"Fixture call","status":"complete","transcript_source":"final"}'
            case "$*" in
              "meetings list --since 1730700000000 --limit 200 --json")
                if [ ! -f "$0.listed" ]; then
                  : > "$0.listed"
                  meeting=''
                fi
                printf '{"version":1,"skipped":[],"truncated":false,"meetings":[%s]}' "$meeting" ;;
              "meetings show 1730700000000-42 --json")
                printf '{"version":1,"meeting":%s,"entries":[{"source":"system","start_ms":123,"end_ms":1678,"text":"Synthetic words"}]}' "$meeting" ;;
              *) exit 1 ;;
            esac
            """#
        try Data(script.utf8).write(to: executable)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: executable.path)
        let transport = HexLocalTransport(executableURL: executable, discoveryFile: discovery)
        let url = directory.appending(path: "scribe.sqlite")
        let importer = try HexMeetingImporter(database: ScribeDatabase(url: url), source: transport)
        try await importer.synchronize(enabledSince: 1_730_700_000_000, onImport: {})

        let reopened = try ScribeDatabase(url: url)
        let library = try await reopened.library.entries()
        #expect(library.count == 1)
        let meeting = try #require(library.first?.meeting)
        #expect(meeting.title == "Fixture call")
        let turns = try await reopened.transcripts.segments(meetingID: meeting.id)
        #expect(turns.map(\.text) == ["Synthetic words"])
        #expect(turns.first?.start == 0.123 && turns.first?.end == 1.678)
        #expect(try await reopened.hasHexReceipt(id: "1730700000000-42"))
        #expect(try await reopened.summaries.summary(meetingID: meeting.id) == nil)
    }

    @Test func listAndShowUseReadOnlyCLIAndRejectPrefixMatches() async throws {
        let executable = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: executable) }
        let script = #"""
            #!/bin/sh
            case "$*" in
              "meetings list --since 00000000000 --limit 200 --json --until 1790000000000")
                [ "$#" -eq 9 ] && printf '{"version":1,"meetings":[]}' ;;
              "meetings show 1730700000000-4242 --json"|"meetings show 1730700000000-42 --json")
                [ "$#" -eq 4 ] && printf '{"meeting":{"id":"1730700000000-4242"}}' ;;
              *) printf 'synthetic diagnostic' >&2; exit 7 ;;
            esac
            """#
        try Data(script.utf8).write(to: executable)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: executable.path)
        let transport = HexLocalTransport(executableURL: executable)
        let list = try await transport.list(since: 0, until: 1_790_000_000_000)
        #expect(String(decoding: list, as: UTF8.self) == #"{"version":1,"meetings":[]}"#)
        let show = try await transport.show(id: "1730700000000-4242")
        #expect(String(decoding: show, as: UTF8.self) == #"{"meeting":{"id":"1730700000000-4242"}}"#)
        await #expect(throws: (any Error).self) { try await transport.show(id: "1730700000000-42") }
        await #expect(throws: (any Error).self) { try await transport.list(since: 0, until: nil) }
    }

    @Test func subscriptionChecksHeadersBeforeCatchUpAndCanCancelBeforeIteration() async throws {
        func subscribe(_ path: String) async throws -> HexSubscription {
            let config = URLSessionConfiguration.ephemeral
            config.protocolClasses = [FixtureEventProtocol.self]
            let url = URL(string: "http://127.0.0.1/\(path)")!
            return try await HexLocalTransport.subscribe(request: URLRequest(url: url), session: URLSession(configuration: config))
        }
        await #expect(throws: (any Error).self) { try await subscribe("busy") }
        let live = try await subscribe("live")
        live.cancel()
        var iterator = live.events.makeAsyncIterator()
        do {
            let next = try await iterator.next()
            #expect(next == nil)
        } catch { /* Cancellation can finish the stream with a transport error. */ }
    }

    @Test func acceptsOnlyFinishedEventsWithMeetingIDs() throws {
        func parse(_ line: String) throws -> String? {
            try HexLocalTransport.finishedMeetingID(line: Data(line.utf8))
        }
        #expect(try parse(": keep-alive") == nil)
        #expect(try parse(#"data: {"type":"meeting.starting"}"#) == nil)
        #expect(try parse("data: {\"type\":\"meeting.finished\",\"id\":\"1730700000000-4242\"}\r")
                == "1730700000000-4242")
        for value in ["latest", "173070", "../1730700000000-4242", "--json", "1730700000000-４"] {
            #expect(throws: (any Error).self) {
                try parse("data: {\"type\":\"meeting.finished\",\"id\":\"\(value)\"}")
            }
        }
    }

    @Test func discoveryUsesOnlyPrivateRegularFileAndFixedEndpoint() throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let fixture = directory.appending(path: "fixture.json")
        let token = "hex_" + String(repeating: "a", count: 64)
        let document = """
            {"url":"https://invalid.example","port":1234,"apiVersion":"2","pid":\(getpid()),"token":"\(token)"}
            """
        try Data(document.utf8).write(to: fixture)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: fixture.path)
        let request = try HexLocalTransport.subscriptionRequest(discoveryFile: fixture)
        #expect(request.url?.absoluteString == "http://127.0.0.1:1234/meetings/events")
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer \(token)")
        let link = directory.appending(path: "link.json")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: fixture)
        #expect(throws: (any Error).self) { try HexLocalTransport.subscriptionRequest(discoveryFile: link) }
        for badVersion in ["2", "\"1\""] {
            let invalid = document.replacingOccurrences(of: #""apiVersion":"2""#, with: "\"apiVersion\":\(badVersion)")
            try Data(invalid.utf8).write(to: fixture)
            #expect(throws: (any Error).self) { try HexLocalTransport.subscriptionRequest(discoveryFile: fixture) }
        }
        try Data(document.utf8).write(to: fixture)
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: fixture.path)
        #expect(throws: (any Error).self) { try HexLocalTransport.subscriptionRequest(discoveryFile: fixture) }
    }
}

private final class FixtureEventProtocol: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let url = request.url!
        let response = HTTPURLResponse(url: url, statusCode: url.path == "/busy" ? 409 : 200,
                                       httpVersion: "HTTP/1.1", headerFields: ["Content-Type": "text/event-stream"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(": keep-alive\n\n".utf8))
        // The fixture stays open until the subscriber cancels.
    }
    override func stopLoading() {}
}
