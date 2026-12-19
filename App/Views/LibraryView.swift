import Core
import SwiftUI

/// Search and date-grouped meetings beside the selected meeting.
struct LibraryView: View {
    let app: AppModel
    @Bindable var library: LibraryModel
    @FocusState private var searchFocused: Bool
    @State private var editingTags: UUID?
    @State private var reviewingFolders = false

    var body: some View {
        let entries = library.visibleEntries
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(title).font(Theme.listTitle).lineLimit(1)
                Spacer()
                if library.isSearching { ProgressView().controlSize(.small) }
                Button("Organize", systemImage: "folder.badge.plus") { reviewingFolders = true }
                    .labelStyle(.iconOnly).buttonStyle(.borderless)
                    .help("Organize unfiled meetings or review suggested folders")
            }
            .padding(.horizontal, 18)
            .padding(.top, 6)
            searchField.padding(.horizontal, 16)
            ScrollViewReader { proxy in
                ScrollView {
                    if let error = library.searchError {
                        Text(error).foregroundStyle(Theme.recording).padding(.top, 24)
                    } else if entries.isEmpty && !library.isSearching {
                        Text(library.searchTerm.isEmpty
                             ? "No meetings here yet. Drag meetings onto a folder in the sidebar to file them."
                             : "No matching meetings. Try another search or clear the search field.")
                            .foregroundStyle(Theme.secondary)
                            .padding(.top, 24)
                    }
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(Array(entries.enumerated()), id: \.element.id) { index, entry in
                            let date = entry.meeting.startedAt
                            if index == 0 || !Calendar.current.isDate(date, inSameDayAs: entries[index - 1].meeting.startedAt) {
                                Text(dayLabel(date))
                                    .font(.system(size: 12, weight: .semibold))
                                    .foregroundStyle(Theme.secondary)
                                    .padding(.leading, 10).padding(.top, 12).padding(.bottom, 5)
                            }
                            card(entry).id(entry.id)
                        }
                    }
                    .padding(.bottom, 16)
                    .accessibilityElement(children: .contain)
                    .accessibilityIdentifier("library.meetings")
                }
                .padding(.horizontal, 10)
                .id(library.searchTerm)
                .id(library.selection)
                .onAppear {
                    if app.route == .meeting, let id = app.shown?.id { proxy.scrollTo(id) }
                }
            }
        }
        .task(id: library.searchRequest) { await library.search() }
        .sheet(isPresented: $reviewingFolders) { FolderReview(library: library) }
    }

    private var searchField: some View {
        HStack(spacing: 6) {
            Button("Find meetings", systemImage: "magnifyingglass") { searchFocused = true }
                .labelStyle(.iconOnly)
                .keyboardShortcut("f", modifiers: .command)
                .help("Find meetings (⌘F)")
            TextField("Search meetings", text: $library.query)
                .textFieldStyle(.plain)
                .focused($searchFocused)
                .accessibilityIdentifier("library.search")
                .onExitCommand { library.query = "" }
            if !library.query.isEmpty {
                Button("Clear search", systemImage: "xmark.circle.fill") {
                    library.query = ""
                    searchFocused = true
                }
                .labelStyle(.iconOnly)
            }
        }
        .buttonStyle(.plain)
        .font(.system(size: 12))
        .padding(7)
        .background(Theme.text.opacity(0.055), in: RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(searchFocused ? Theme.highlight : .clear))
    }

    private func card(_ entry: LibraryEntry) -> some View {
        MeetingCard(
            entry: entry, folder: library.folder(id: entry.folderID),
            selected: app.route == .meeting && app.shown?.id == entry.id
        ) {
            app.openPast(entry.meeting)
        }
        .draggable(entry.id.uuidString)
        .popover(isPresented: Binding(get: { editingTags == entry.id }, set: { if !$0 { editingTags = nil } }), arrowEdge: .bottom) {
            OrganizeBar(meetingID: entry.id, library: library).padding(12).frame(width: 420)
        }
        .contextMenu {
            Button("Open") { app.openPast(entry.meeting) }
            Menu("Move to Folder") { FolderMenuItems(meetingID: entry.id, library: library) }
            Button("Edit Tags…") { editingTags = entry.id }
            Divider()
            Button("Delete…", role: .destructive) { app.deleteMeeting(entry.meeting) }
        }
    }

    private var title: String {
        switch library.selection ?? .all {
        case .all: "Meetings"
        case .unfiled: "Unfiled"
        case .folder(let id): library.folder(id: id)?.name ?? "Folder"
        case .tag(let name): "#\(name)"
        }
    }

    private func dayLabel(_ date: Date) -> String {
        if Calendar.current.isDateInToday(date) { return "Today" }
        if Calendar.current.isDateInYesterday(date) { return "Yesterday" }
        return date.formatted(date: .abbreviated, time: .omitted)
    }
}

private struct FolderReview: View {
    let library: LibraryModel
    @Environment(\.dismiss) private var dismiss
    @State private var suggestions: [FolderSuggestion] = []
    @State private var busy = true
    @State private var error: String?
    @State private var filed: Int?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Organize meetings").font(Theme.listTitle)
            Text("Auto-organize checks all unfiled meetings against existing folders and creates folders for recurring groups. Or review individual suggestions below.")
                .foregroundStyle(Theme.secondary).fixedSize(horizontal: false, vertical: true)
            HStack {
                Button("Auto-organize unfiled meetings") {
                    busy = true
                    Task {
                        do {
                            filed = try await library.organizeUnfiled()
                            await refresh()
                        } catch {
                            self.error = error.localizedDescription
                            busy = false
                        }
                    }
                }
                .disabled(busy)
                if let filed {
                    Text(filed == 0 ? "No clear matches." : "Filed \(filed) meeting\(filed == 1 ? "" : "s").")
                }
            }
            if let error { Text(error).foregroundStyle(Theme.recording) }
            if busy {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if suggestions.isEmpty {
                Text("No groups of related unfiled meetings found.")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        ForEach(suggestions) { suggestion in
                            FolderGroup(suggestion: suggestion) { name, ids in
                                busy = true
                                Task {
                                    do {
                                        try await library.fileMeetings(ids, inNewFolder: name)
                                        await refresh()
                                    } catch {
                                        self.error = error.localizedDescription
                                        busy = false
                                    }
                                }
                            }
                            Divider()
                        }
                    }
                }
            }
            HStack {
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
            }
        }
        .padding(24).frame(width: 520, height: 460)
        .task { await refresh() }
    }

    private func refresh() async {
        error = nil
        do { suggestions = try await library.folderSuggestions() }
        catch { self.error = error.localizedDescription }
        busy = false
    }
}

private struct FolderGroup: View {
    let suggestion: FolderSuggestion
    let create: (String, Set<UUID>) -> Void
    @State private var name: String
    @State private var selected: Set<UUID>

    init(suggestion: FolderSuggestion, create: @escaping (String, Set<UUID>) -> Void) {
        self.suggestion = suggestion
        self.create = create
        _name = State(initialValue: suggestion.name)
        _selected = State(initialValue: Set(suggestion.meetings.map(\.id)))
    }

    var body: some View {
        HStack {
            TextField("Folder name", text: $name)
            Button("Create & file (\(selected.count))") { create(name, selected) }
                .disabled(selected.isEmpty || name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
        ForEach(suggestion.meetings) { meeting in
            Toggle(isOn: Binding(get: { selected.contains(meeting.id) }, set: { included in
                if included { selected.insert(meeting.id) } else { selected.remove(meeting.id) }
            })) {
                HStack {
                    Text(meeting.title).lineLimit(1)
                    Spacer()
                    Text(meeting.startedAt, style: .date).foregroundStyle(Theme.secondary)
                }
            }.toggleStyle(.checkbox)
        }
    }
}

/// The empty library with a link to import settings.
struct Greeting: View {
    let app: AppModel
    /// Animates the mark, greeting, description, and button in sequence on first appearance.
    @State private var appeared = false

    var body: some View {
        VStack(spacing: 18) {
            Image("ScribeMark")
                .resizable()
                .frame(width: 34, height: 34)
                .accessibilityHidden(true)
                .foregroundStyle(Theme.secondary)
                .rise(isShown: appeared)
            Text(greeting).font(Theme.pageTitle)
                .rise(isShown: appeared, delay: 0.06)
            Text(app.settings.hexImportEnabledSince == nil ? "Turn on Hex import in Settings to add new meetings to your library." : "New meetings appear here after they finish in Hex.")
                .font(.system(size: 14))
                .foregroundStyle(Theme.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 380)
                .rise(isShown: appeared, delay: 0.12)
            Button("Import settings", systemImage: "gearshape") { app.showSettings() }
                .buttonStyle(CapsuleButtonStyle())
                .padding(.top, 6)
                .rise(isShown: appeared, delay: 0.18)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(.bottom, 60)
        .onAppear { appeared = true }
    }

    private var greeting: String {
        switch Calendar.current.component(.hour, from: .now) {
        case 5..<12: "Good morning"
        case 12..<18: "Good afternoon"
        default: "Good evening"
        }
    }
}

private struct MeetingCard: View {
    let entry: LibraryEntry
    let folder: Folder?
    let selected: Bool
    let open: () -> Void
    @State private var isHovered = false

    var body: some View {
        Button(action: open) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    Text(entry.meeting.title).font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(selected ? Color.white : Theme.text)
                    Spacer(minLength: 0)
                    Text(entry.meeting.startedAt, style: .time).fixedSize()
                }
                Text(entry.summaryPreview ?? source)
                Text(([folder?.name ?? "Unfiled"] + entry.tags.map { "#\($0)" }).joined(separator: "   "))
            }
            .font(.system(size: 11))
            .lineLimit(1)
            .foregroundStyle(selected ? Color.white.opacity(0.9) : Theme.secondary)
            .padding(.horizontal, 10)
            .padding(.vertical, 9)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(selected ? Theme.selection : isHovered ? Theme.hover : .clear, in: RoundedRectangle(cornerRadius: 9))
            .overlay(alignment: .bottom) {
                if !selected && !isHovered { Divider().padding(.horizontal, 10) }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(PressableStyle())
        .accessibilityIdentifier("library.open")
        .help("\(entry.meeting.title) · \(source)")
        .onHover { isHovered = $0 }
        .motion(Motion.press, value: isHovered)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("library.meeting")
    }

    private var source: String {
        let meeting = entry.meeting
        let duration = meeting.endedAt.map { $0.timeIntervalSince(meeting.startedAt).clockString }
        return [meeting.app?.displayName ?? "Meeting", duration].compactMap { $0 }.joined(separator: " · ")
    }
}

/// Folder menu plus tag chips and an add-tag field for one meeting.
struct OrganizeBar: View {
    let meetingID: UUID
    let library: LibraryModel
    @State private var newTag = ""

    var body: some View {
        let entry = library.entry(for: meetingID)
        HStack(spacing: 6) {
            Menu {
                FolderMenuItems(meetingID: meetingID, library: library)
            } label: {
                Label(library.folder(id: entry?.folderID)?.name ?? "No folder", systemImage: "folder")
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .tint(Theme.secondary)
            .accessibilityIdentifier("organize.folder")

            ForEach(entry?.tags ?? [], id: \.self) { tag in
                TagChip(name: tag) { Task { await library.removeTag(tag, from: meetingID) } }
                    .accessibilityElement(children: .contain)
                    .accessibilityIdentifier("tag")
                    .transition(.scale(scale: 0.9).combined(with: .opacity))
            }
            TextField("Add tag", text: $newTag)
                .textFieldStyle(.plain)
                .frame(minWidth: 70, maxWidth: 140)
                .accessibilityIdentifier("organize.addTag")
                .onSubmit {
                    let tag = newTag
                    newTag = ""
                    Task { await library.addTag(tag, to: meetingID) }
                }
            Spacer(minLength: 0)
        }
        .disabled(entry == nil)
        .font(.system(size: 12))
        .foregroundStyle(Theme.secondary)
        .motion(Motion.quick, value: entry?.tags ?? [])
    }
}

/// "None" plus every folder; picking one files the meeting there.
struct FolderMenuItems: View {
    let meetingID: UUID
    let library: LibraryModel

    var body: some View {
        Button("None") { Task { await library.move(meetingID, to: nil) } }
        Divider()
        ForEach(library.folders) { folder in
            Button(folder.name) { Task { await library.move(meetingID, to: folder.id) } }
        }
    }
}

struct TagChip: View {
    let name: String
    var onRemove: (() -> Void)?

    var body: some View {
        HStack(spacing: 3) {
            Text("#\(name)")
            if let onRemove {
                Button(action: onRemove) { Image(systemName: "xmark").font(.system(size: 8, weight: .bold)) }
                    .buttonStyle(.plain)
                    .help("Remove tag")
            }
        }
        .font(.system(size: 11))
        .foregroundStyle(Theme.secondary)
        .padding(.horizontal, 7)
        .padding(.vertical, 2)
        .background(Theme.bubble, in: Capsule())
    }
}
