import Foundation

struct LinearOption: Identifiable, Hashable, Sendable, Decodable {
    let id: String
    let name: String
}

struct LinearWorkspace: Sendable {
    let name: String
    let teams: [LinearOption]
}

struct LinearIssue: Codable, Hashable, Sendable {
    let identifier: String
    let url: URL
}

struct LinearClient: Sendable {
    typealias Transport = @Sendable (URLRequest) async throws -> (Data, URLResponse)
    private let apiKey: String
    private let send: Transport

    init(apiKey: String, send: @escaping Transport = {
        try await session.data(for: $0, delegate: NoRedirects())
    }) {
        self.apiKey = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        self.send = send
    }

    func workspace() async throws -> LinearWorkspace {
        struct Result: Decodable {
            struct Organization: Decodable { let name: String }
            let organization: Organization
            let teams: Page
        }
        var name = ""
        let teams = try await pages { after in
            let result: Result = try await request("""
                query Workspace($after: String) {
                  organization { name }
                  teams(first: 50, after: $after) { \(Self.fields) }
                }
                """, variables: ["after": after])
            name = result.organization.name
            return result.teams
        }
        return LinearWorkspace(name: name, teams: teams)
    }

    func projects(teamID: String) async throws -> [LinearOption] {
        struct Result: Decodable {
            struct Team: Decodable { let projects: Page }
            let team: Team
        }
        return try await pages { after in
            let result: Result = try await request("""
                query Projects($teamID: String!, $after: String) {
                  team(id: $teamID) {
                    projects(first: 50, after: $after) { \(Self.fields) }
                  }
                }
                """, variables: ["teamID": teamID, "after": after])
            return result.team.projects
        }
    }

    func create(id: UUID, title: String, description: String, teamID: String,
                projectID: String?) async throws -> LinearIssue {
        struct Result: Decodable {
            struct Payload: Decodable {
                let success: Bool
                let issue: LinearIssue?
            }
            let issueCreate: Payload
        }
        var input = ["id": id.uuidString, "title": title, "description": description, "teamId": teamID]
        input["projectId"] = projectID
        let result: Result = try await request("""
            mutation CreateIssue($input: IssueCreateInput!) {
              issueCreate(input: $input) { success issue { identifier url } }
            }
            """, variables: ["input": input])
        guard result.issueCreate.success, let issue = result.issueCreate.issue,
              issue.url.scheme == "https", issue.url.host == "linear.app",
              issue.url.user == nil, issue.url.password == nil else { throw Failure.invalidResponse }
        return issue
    }

    private static let fields = "nodes { id name } pageInfo { hasNextPage endCursor }"
    private struct Page: Decodable {
        struct Info: Decodable {
            let hasNextPage: Bool
            let endCursor: String?
        }
        let nodes: [LinearOption]
        let pageInfo: Info
    }

    private func pages(_ load: (String?) async throws -> Page) async throws -> [LinearOption] {
        var options: [LinearOption] = []
        var seen = Set<String>()
        var after: String?
        while true {
            let page = try await load(after)
            options += page.nodes
            guard page.pageInfo.hasNextPage else { return options }
            guard let cursor = page.pageInfo.endCursor, !cursor.isEmpty,
                  seen.insert(cursor).inserted else { throw Failure.invalidResponse }
            after = cursor
        }
    }

    private struct Response<Value: Decodable>: Decodable {
        struct GraphQLError: Decodable {}
        let data: Value?
        let errors: [GraphQLError]?
    }

    private struct Body<Variables: Encodable>: Encodable {
        let query: String
        let variables: Variables
    }

    private func request<Value: Decodable>(_ query: String, variables: some Encodable) async throws -> Value {
        try Task.checkCancellation()
        guard !apiKey.isEmpty, !apiKey.contains(where: \.isNewline) else { throw Failure.authorization }
        var request = URLRequest(url: URL(string: "https://api.linear.app/graphql")!)
        request.httpMethod = "POST"
        request.setValue(apiKey, forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode(Body(query: query, variables: variables))
        let (data, response): (Data, URLResponse)
        do {
            (data, response) = try await send(request)
        } catch {
            if Task.isCancelled || error is CancellationError { throw CancellationError() }
            throw Failure.connection
        }
        guard let http = response as? HTTPURLResponse else { throw Failure.invalidResponse }
        if [401, 403].contains(http.statusCode) { throw Failure.authorization }
        guard (200..<300).contains(http.statusCode),
              let envelope = try? JSONDecoder().decode(Response<Value>.self, from: data),
              envelope.errors?.isEmpty != false, let value = envelope.data else { throw Failure.invalidResponse }
        return value
    }

    private enum Failure: LocalizedError {
        case authorization, connection, invalidResponse

        var errorDescription: String? {
            switch self {
            case .authorization: "Check your Linear API key and permissions."
            case .connection: "Could not connect to Linear."
            case .invalidResponse: "Linear did not confirm the request."
            }
        }
    }

    private static let session = URLSession(configuration: .ephemeral)
    private final class NoRedirects: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask,
                        willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest) async -> URLRequest? { nil }
    }
}
