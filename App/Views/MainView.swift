import Core
import SwiftUI

/// The main window's sidebar and selected page.
struct MainView: View {
    let app: AppModel
    @State private var showPanel = false
    @State private var showSidebar = true

    var body: some View {
        HStack(spacing: 0) {
            if showSidebar {
                Sidebar(app: app, library: app.library, showSidebar: $showSidebar)
                    .frame(width: 212)
                Divider().ignoresSafeArea()
            } else {
                Button("Show sidebar", systemImage: "sidebar.left") { showSidebar = true }
                    .buttonStyle(.borderless).labelStyle(.iconOnly)
                    .padding(10).frame(maxHeight: .infinity, alignment: .top)
            }
            if (app.route == .library || (app.route == .meeting && !showPanel)), !app.library.entries.isEmpty {
                LibraryView(app: app, library: app.library)
                    .frame(width: 306)
                    .background(Theme.list.ignoresSafeArea())
                Divider().ignoresSafeArea()
            }
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Theme.background.ignoresSafeArea())
        }
        .background(Theme.sidebar.ignoresSafeArea())
        .foregroundStyle(Theme.text)
        .tint(Theme.highlight)
        .frame(minWidth: 980, minHeight: 600)
        .onChange(of: app.route) { showPanel = false }
        .onChange(of: app.shown?.id, initial: true) { showPanel = app.shown?.focusedNote != nil }
        .alert(
            "Couldn't update the library",
            isPresented: Binding(get: { app.library.lastError != nil }, set: { if !$0 { app.library.lastError = nil } })
        ) {
            Button("OK") {}
        } message: {
            Text(app.library.lastError ?? "")
        }
    }

    private var content: some View {
        ZStack {
            switch app.route {
            case .library:
                if app.library.entries.isEmpty {
                    Greeting(app: app)
                } else {
                    ContentUnavailableView("Select a meeting", systemImage: "tray")
                }
            case .libraryQuestions:
                LibraryQuestionsView(app: app, model: app.libraryQuestions).transition(.opacity)
            case .todos:
                TodosView(app: app, model: app.todos).transition(.opacity)
            case .upcoming:
                UpcomingView(app: app, model: app.calendars).transition(.opacity)
            case .meeting:
                if let vm = app.shown {
                    MeetingView(vm: vm, app: app, showPanel: $showPanel).id(vm.id).transition(.opacity)
                }
            case .settings:
                SettingsView(model: app).transition(.opacity)
            }
        }
        .motion(value: [String(describing: app.route), app.shown?.id.uuidString ?? ""])
    }
}

struct Sidebar: View {
    let app: AppModel
    @Bindable var library: LibraryModel
    @Binding var showSidebar: Bool
    /// True while a new folder is being named inline.
    @State private var isNamingFolder = false
    @State private var folderDraft = ""
    @State private var renaming: Folder?
    @State private var renameDraft = ""
    /// The row a dragged meeting is over.
    @State private var dropTarget: LibraryFilter?
    @FocusState private var namingFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                ScribeLogo()
                Spacer()
                Button("Hide sidebar", systemImage: "sidebar.left") { showSidebar = false }
                    .buttonStyle(.borderless).labelStyle(.iconOnly)
            }
                .padding(.horizontal, 16)
                .padding(.top, 6)
                .padding(.bottom, 14)
            ScrollView {
                VStack(alignment: .leading, spacing: 1) {
                    row("Meetings", icon: "tray.full", count: library.entries.count, filter: .all)
                        .accessibilityIdentifier("sidebar.all")
                    SidebarRow(title: "Todos", icon: "checklist", count: app.todos.openCount, isSelected: app.route == .todos) { app.showTodos() }
                        .accessibilityIdentifier("sidebar.todos")
                    SidebarRow(title: "Upcoming", icon: "calendar", isSelected: app.route == .upcoming) { app.route = .upcoming }
                        .accessibilityIdentifier("sidebar.upcoming")
                    SidebarRow(title: "Ask your meetings", icon: "text.bubble", isSelected: app.route == .libraryQuestions) { app.showLibraryQuestions() }
                        .accessibilityIdentifier("sidebar.askMeetings")
                    row("Unfiled", icon: "tray", filter: .unfiled)
                        .dropDestination(for: String.self, action: { ids, _ in file(ids, into: nil) }, isTargeted: targeting(.unfiled))

                    SectionHeader(title: "Folders") {
                        Button("New Folder", systemImage: "plus") {
                            folderDraft = ""
                            isNamingFolder = true
                            namingFocused = true
                        }
                        .labelStyle(.iconOnly)
                        .accessibilityIdentifier("sidebar.newFolder")
                    }
                    ForEach(library.folders) { folder in
                        row(folder.name, icon: "folder", count: library.count(in: folder), filter: .folder(folder.id))
                            .dropDestination(for: String.self, action: { ids, _ in file(ids, into: folder.id) }, isTargeted: targeting(.folder(folder.id)))
                            .contextMenu {
                                Button("Rename…") {
                                    renameDraft = folder.name
                                    renaming = folder
                                }
                                Button("Delete Folder", role: .destructive) { Task { await library.deleteFolder(folder) } }
                            }
                            .transition(.rise)
                    }
                    if isNamingFolder { folderNameField.transition(.rise) }

                    if !library.tags.isEmpty {
                        SectionHeader(title: "Tags")
                        ForEach(library.tags) { tag in
                            row(tag.name, icon: "number", count: tag.count, filter: .tag(tag.name)).transition(.rise)
                        }
                    }

                    if app.route != .library && app.route != .meeting && app.route != .settings && !library.entries.isEmpty {
                        SectionHeader(title: "Recents")
                        ForEach(library.entries.prefix(20)) { entry in
                            recentRow(entry.meeting).transition(.rise)
                        }
                    }
                }
                .padding(.horizontal, 10)
                .padding(.bottom, 12)
                .motion(Motion.quick, value: library.folders.map(\.id) + library.entries.prefix(20).map(\.id))
                .motion(Motion.quick, value: isNamingFolder)
            }
            .scrollIndicators(.never)

            Rectangle().fill(Theme.border).frame(height: 1)
            SidebarRow(title: "Settings", icon: "gearshape", isSelected: app.route == .settings) { app.showSettings() }
                .padding(10)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("sidebar")
        .alert("Rename Folder", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
            TextField("Name", text: $renameDraft)
            Button("Rename") {
                if let folder = renaming { Task { await library.renameFolder(folder, to: renameDraft) } }
            }
            Button("Cancel", role: .cancel) {}
        }
    }

    private var folderNameField: some View {
        HStack(spacing: 8) {
            Image(systemName: "folder").frame(width: 18).foregroundStyle(Theme.secondary)
            TextField("Folder name", text: $folderDraft)
                .textFieldStyle(.plain)
                .focused($namingFocused)
                .accessibilityIdentifier("sidebar.folderName")
                .onSubmit {
                    let name = folderDraft
                    isNamingFolder = false
                    guard !name.trimmingCharacters(in: .whitespaces).isEmpty else { return }
                    Task { if let folder = await library.createFolder(named: name) { app.showLibrary(.folder(folder.id)) } }
                }
                .onExitCommand { isNamingFolder = false }
        }
        .font(.system(size: 13))
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(Theme.surface, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Theme.highlight.opacity(0.5)))
    }

    private func row(_ title: String, icon: String, count: Int? = nil, filter: LibraryFilter) -> some View {
        SidebarRow(
            title: title, icon: icon, count: count, isSelected: (app.route == .library || app.route == .meeting) && library.selection == filter,
            isTargeted: dropTarget == filter
        ) {
            app.showLibrary(filter)
        }
    }

    private func recentRow(_ meeting: Meeting) -> some View {
        SidebarRow(title: meeting.title, isSelected: app.route == .meeting && app.shown?.id == meeting.id) {
            app.openPast(meeting)
        }
        .accessibilityIdentifier("sidebar.recent")
    }

    /// Meetings are dragged as their UUID strings.
    private func file(_ ids: [String], into folderID: UUID?) -> Bool {
        let meetingIDs = ids.compactMap(UUID.init(uuidString:))
        guard !meetingIDs.isEmpty else { return false }
        Task { for id in meetingIDs { await library.move(id, to: folderID) } }
        return true
    }

    /// Tracks which row a drag is over, so only that row highlights.
    private func targeting(_ filter: LibraryFilter) -> (Bool) -> Void {
        { isOver in
            if isOver { dropTarget = filter } else if dropTarget == filter { dropTarget = nil }
        }
    }
}

private struct SidebarRow: View {
    let title: String
    var icon: String?
    var count: Int?
    let isSelected: Bool
    /// A dragged meeting is over this row and would be filed here on drop.
    var isTargeted = false
    let action: () -> Void
    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                if let icon {
                    Image(systemName: icon).frame(width: 18).foregroundStyle(Theme.highlight)
                }
                Text(title).lineLimit(1).truncationMode(.tail)
                    .foregroundStyle(isSelected ? Theme.highlight : Theme.text)
                Spacer(minLength: 4)
                if let count, count > 0 {
                    Text("\(count)").font(.system(size: 11).monospacedDigit()).foregroundStyle(Theme.tertiary)
                        .contentTransition(.numericText(value: Double(count)))
                }
            }
            .font(.system(size: 13, weight: isSelected ? .medium : .regular))
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(
                isTargeted || isSelected ? Theme.highlight.opacity(0.12) : isHovered ? Theme.highlight.opacity(0.05) : .clear,
                in: RoundedRectangle(cornerRadius: 8, style: .continuous)
            )
            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Theme.highlight.opacity(isTargeted ? 0.5 : 0)))
            .contentShape(Rectangle())
        }
        .buttonStyle(PressableStyle())
        .onHover { isHovered = $0 }
        .motion(Motion.press, value: isHovered)
        .motion(Motion.press, value: isTargeted)
        .motion(Motion.quick, value: count)
    }
}

private struct SectionHeader<Accessory: View>: View {
    let title: String
    @ViewBuilder var accessory: Accessory

    var body: some View {
        HStack {
            Text(title).font(.system(size: 11, weight: .medium)).foregroundStyle(Theme.tertiary)
            Spacer()
            accessory.buttonStyle(.borderless).foregroundStyle(Theme.secondary)
        }
        .padding(.horizontal, 10)
        .padding(.top, 16)
        .padding(.bottom, 4)
    }
}

extension SectionHeader where Accessory == EmptyView {
    init(title: String) {
        self.init(title: title) { EmptyView() }
    }
}
