import Core
import Foundation
import Observation

struct TagCount: Identifiable, Hashable {
    let name: String
    let count: Int
    var id: String { name.lowercased() }
}

/// Folders, tags and every meeting, shared by the Library window and the meeting window's organize bar.
@MainActor @Observable
final class LibraryModel {
    private(set) var folders: [Folder] = []
    /// Every meeting, newest first. Filters run in memory.
    private(set) var entries: [LibraryEntry] = []
    private(set) var tags: [TagCount] = []
    private var folderCounts: [UUID: Int] = [:]
    var selection: LibraryFilter? = .all
    var lastError: String?
    var query = ""
    private var revision = 0
    private(set) var searchError: String?
    private var matchedIDs = Set<UUID>()
    private var completedSearch: SearchRequest?

    struct SearchRequest: Equatable {
        let term: String
        let revision: Int
    }
    var searchTerm: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }
    var searchRequest: SearchRequest { SearchRequest(term: searchTerm, revision: revision) }
    var isSearching: Bool { !searchTerm.isEmpty && completedSearch != searchRequest }

    @ObservationIgnored private let repository: any LibraryRepository

    init(repository: any LibraryRepository) {
        self.repository = repository
    }

    var visibleEntries: [LibraryEntry] {
        guard !isSearching else { return [] }
        let filter = selection ?? .all
        let searching = !searchTerm.isEmpty
        if filter == .all && !searching { return entries }
        return entries.filter { filter.matches($0) && (!searching || matchedIDs.contains($0.id)) }
    }

    func search() async {
        let request = searchRequest
        searchError = nil
        guard !request.term.isEmpty else {
            completedSearch = nil
            matchedIDs = []
            return
        }
        do {
            try await Task.sleep(for: .milliseconds(200))
            let ids = try await repository.matchingMeetingIDs(request.term)
            guard !Task.isCancelled, searchRequest == request else { return }
            matchedIDs = ids
        } catch {
            guard !Task.isCancelled, searchRequest == request else { return }
            matchedIDs = []
            searchError = error.localizedDescription
        }
        completedSearch = request
    }

    private func updateCounts() {
        var folders: [UUID: Int] = [:]
        var counts: [String: (name: String, count: Int)] = [:]
        for entry in entries {
            if let id = entry.folderID { folders[id, default: 0] += 1 }
            for tag in entry.tags {
                counts[tag.lowercased(), default: (tag, 0)].count += 1
            }
        }
        folderCounts = folders
        tags = counts.values.map { TagCount(name: $0.name, count: $0.count) }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    func entry(for meetingID: UUID) -> LibraryEntry? {
        entries.first { $0.id == meetingID }
    }

    func folder(id: UUID?) -> Folder? {
        id.flatMap { id in folders.first { $0.id == id } }
    }

    func count(in folder: Folder) -> Int {
        folderCounts[folder.id, default: 0]
    }

    func reload() async {
        do {
            let folders = try await repository.folders()
            entries = try await repository.entries()
            self.folders = folders
            updateCounts()
            revision += 1
        } catch {
            lastError = error.localizedDescription
        }
    }

    @discardableResult
    func createFolder(named name: String) async -> Folder? {
        var created: Folder?
        await perform { created = try await self.repository.createFolder(named: name) }
        return created
    }

    func folderSuggestions() async throws -> [FolderSuggestion] {
        try await repository.folderSuggestions()
    }

    func organizeUnfiled() async throws -> Int {
        let count = try await repository.organizeUnfiled()
        await reload()
        return count
    }

    func fileMeetings(_ ids: Set<UUID>, inNewFolder name: String) async throws {
        _ = try await repository.createFolder(named: name, filing: ids)
        await reload()
    }

    func renameFolder(_ folder: Folder, to name: String) async {
        await perform { try await self.repository.renameFolder(id: folder.id, to: name) }
    }

    func deleteFolder(_ folder: Folder) async {
        await perform { try await self.repository.deleteFolder(id: folder.id) }
        if selection == .folder(folder.id) { selection = .all }
    }

    func move(_ meetingID: UUID, to folderID: UUID?) async {
        await perform { try await self.repository.move(meetingID: meetingID, toFolder: folderID) }
    }

    func addTag(_ tag: String, to meetingID: UUID) async {
        guard let entry = entry(for: meetingID) else { return }
        await perform { try await self.repository.setTags(entry.tags + [tag], meetingID: meetingID) }
    }

    func removeTag(_ tag: String, from meetingID: UUID) async {
        guard let entry = entry(for: meetingID) else { return }
        await perform { try await self.repository.setTags(entry.tags.filter { $0 != tag }, meetingID: meetingID) }
    }

    private func perform(_ operation: @escaping () async throws -> Void) async {
        do {
            try await operation()
            await reload()
        } catch {
            lastError = error.localizedDescription
        }
    }
}
