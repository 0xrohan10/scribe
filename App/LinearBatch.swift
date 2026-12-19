import Foundation
import Intelligence
import Observation
import Persistence

protocol LinearService: Sendable {
    func workspace() async throws -> LinearWorkspace
    func projects(teamID: String) async throws -> [LinearOption]
    func create(id: UUID, title: String, description: String, teamID: String, projectID: String?) async throws -> LinearIssue
}

extension LinearClient: LinearService {}

@MainActor @Observable
final class LinearBatch {
    enum Phase { case selecting, generating, reviewing, creating, finished }
    var phase = Phase.selecting
    var drafts: [LinearDraft] = []
    var teamID: String? {
        didSet {
            guard teamID != oldValue else { return }
            projectID = nil
            projects = []
            projectError = nil
            loadingProjects = teamID != nil
        }
    }
    var projectID: String?
    private(set) var projects: [LinearOption] = []
    private(set) var loadingProjects = false
    private(set) var projectError: String?
    private(set) var created: [LinearIssue] = []
    private(set) var unsaved: [String] = []
    var error: String?

    var canCreate: Bool {
        phase == .reviewing && teamID != nil && !loadingProjects && !drafts.isEmpty &&
            drafts.allSatisfy { !$0.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    }

    func loadProjects(using service: any LinearService) async {
        guard let teamID else { loadingProjects = false; return }
        loadingProjects = true
        defer { if self.teamID == teamID && !Task.isCancelled { loadingProjects = false } }
        do {
            let options = try await service.projects(teamID: teamID)
            guard self.teamID == teamID, !Task.isCancelled else { return }
            projects = options
        } catch {
            guard self.teamID == teamID, !Task.isCancelled else { return }
            projectError = "Couldn't load projects. You can still create tickets without a project."
        }
    }

    func submit(using service: any LinearService, meetingID: UUID, links: LinearLinks) async {
        guard canCreate, let teamID else { return }
        phase = .creating
        error = nil
        while let draft = drafts.first {
            do {
                let issue = try await service.create(id: draft.id, title: draft.title, description: draft.description,
                                                     teamID: teamID, projectID: projectID)
                created.append(issue)
                drafts.removeFirst()
                do {
                    try await links.save(meetingID: meetingID, identifier: issue.identifier, url: issue.url)
                } catch {
                    unsaved.append(issue.identifier)
                }
            } catch {
                self.error = "\(error.localizedDescription) Check Linear before retrying the remaining drafts."
                phase = .reviewing
                return
            }
        }
        phase = .finished
    }
}
