import Foundation
import Testing

struct LinearClientTests {
    private actor Mock {
        var requests: [URLRequest] = []
        private var replies: [String]
        private let status: Int

        init(_ replies: [String], status: Int = 200) {
            self.replies = replies
            self.status = status
        }

        nonisolated var client: LinearClient {
            LinearClient(apiKey: "test-secret") { try await self.send($0) }
        }

        private func send(_ request: URLRequest) throws -> (Data, URLResponse) {
            requests.append(request)
            guard !replies.isEmpty else {
                throw NSError(domain: "test-secret", code: 1)
            }
            let response = HTTPURLResponse(url: request.url!, statusCode: status,
                                           httpVersion: nil, headerFields: nil)!
            return (Data(replies.removeFirst().utf8), response)
        }
    }

    private func variables(_ request: URLRequest) throws -> [String: Any] {
        let body = try JSONSerialization.jsonObject(with: #require(request.httpBody)) as? [String: Any]
        return try #require(body?["variables"] as? [String: Any])
    }

    @Test func paginatesTeamsAndTeamProjects() async throws {
        let first = #"{"nodes":[{"id":"1","name":"One"}],"pageInfo":{"hasNextPage":true,"endCursor":"next"}}"#
        let last = #"{"nodes":[{"id":"2","name":"Two"}],"pageInfo":{"hasNextPage":false}}"#
        let mock = Mock([first, last].map {
            #"{"data":{"organization":{"name":"Acme"},"teams":\#($0)}}"#
        } + [first, last].map { #"{"data":{"team":{"projects":\#($0)}}}"# })
        let workspace = try await mock.client.workspace()
        let projects = try await mock.client.projects(teamID: "1")
        #expect(workspace.name == "Acme")
        #expect(workspace.teams == [LinearOption(id: "1", name: "One"), LinearOption(id: "2", name: "Two")])
        #expect(projects == workspace.teams)
        let requests = await mock.requests
        #expect(try requests.map { try variables($0)["after"] as? String } == [nil, "next", nil, "next"])
        #expect(try requests.suffix(2).map { try variables($0)["teamID"] as? String } == ["1", "1"])
    }

    @Test(arguments: [nil, "project"])
    func createsIssue(projectID: String?) async throws {
        let mock = Mock([#"{"data":{"issueCreate":{"success":true,"issue":{"identifier":"A-1","url":"https://linear.app/a/issue/A-1"}}}}"#])
        let id = UUID()
        let issue = try await mock.client.create(id: id, title: "A \"title\"", description: "Details",
                                                 teamID: "team", projectID: projectID)
        #expect(issue == LinearIssue(identifier: "A-1", url: URL(string: "https://linear.app/a/issue/A-1")!))
        let requests = await mock.requests
        let request = try #require(requests.first)
        #expect(request.url?.absoluteString == "https://api.linear.app/graphql")
        #expect(request.httpMethod == "POST")
        #expect(request.value(forHTTPHeaderField: "Authorization") == "test-secret")
        #expect(!String(decoding: request.httpBody!, as: UTF8.self).contains("test-secret"))
        var expected = ["id": id.uuidString, "teamId": "team", "title": "A \"title\"", "description": "Details"]
        expected["projectId"] = projectID
        #expect(try variables(request)["input"] as? [String: String] == expected)
    }

    @Test func failuresAreRedactedAndNeverRetried() async {
        let issue = #"{"identifier":"A-1","url":"https://linear.app/a/issue/A-1"}"#
        for mock in [
            Mock([]), Mock(["test-secret"], status: 401), Mock(["test-secret"], status: 429),
            Mock(["test-secret"]),
            Mock([#"{"data":{"issueCreate":{"success":false,"issue":\#(issue)}}}"#]),
            Mock([#"{"errors":[{"message":"test-secret"}],"data":{"issueCreate":{"success":true,"issue":\#(issue)}}}"#])
        ] {
            do {
                _ = try await mock.client.create(id: UUID(), title: "Title", description: "Details",
                                                 teamID: "team", projectID: nil)
                Issue.record("Expected issue creation to fail")
            } catch {
                #expect(!error.localizedDescription.contains("test-secret"))
                #expect(!String(reflecting: error).contains("test-secret"))
            }
            #expect(await mock.requests.count == 1)
        }
    }
}
