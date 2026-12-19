import Core
import Intelligence
import SwiftUI

/// Shows a meeting's header, transcript or summary, note input, and side panel for notes and questions.
struct MeetingView: View {
    @Bindable var vm: MeetingViewModel
    let app: AppModel
    @Binding var showPanel: Bool
    @State private var showNotes = false
    @State private var organizing = false
    @State private var newTodo: TodoItem?

    var body: some View {
        VStack(spacing: 0) {
            header
            if vm.meeting.guestCoverageIssueAt != nil {
                Label(
                    "Guest transcript may be incomplete. Verify decisions and commitments that depend on what guests said.",
                    systemImage: "exclamationmark.triangle.fill"
                )
                .font(.system(size: 12, weight: .medium))
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 28)
                .padding(.vertical, 10)
                .background(Theme.flag.opacity(0.1))
                .accessibilityIdentifier("meeting.guestCoverage")
            }
            if !vm.warnings.isEmpty {
                warnings.transition(.move(edge: .top).combined(with: .opacity))
            }
            Rectangle().fill(Theme.border).frame(height: 1)
            HStack(spacing: 0) {
                centerColumn
                if showPanel {
                    Rectangle().fill(Theme.border).frame(width: 1)
                    SidePanel(vm: vm)
                        .frame(width: 298)
                        .transition(.move(edge: .trailing).combined(with: .opacity))
                }
            }
        }
        .motion(value: showPanel)
        .motion(Motion.quick, value: vm.warnings)
        .onChange(of: vm.focusedNote?.id) {
            if vm.focusedNote != nil {
                showNotes = false
                vm.showSummary = false
            }
        }
        .onChange(of: vm.showSummary) {
            if vm.showSummary { vm.focusedNote = nil }
        }
        .sheet(item: $newTodo) { TodoEditor(item: $0, model: app.todos) }
    }

    private var hasSummary: Bool { vm.summary != nil || vm.isRegenerating }

    private var header: some View {
        VStack(alignment: .leading, spacing: 0) {
            actions
            Divider()
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 8) {
                    TextField("Title", text: $vm.titleDraft)
                        .textFieldStyle(.plain)
                        .font(Theme.pageTitle)
                        .accessibilityIdentifier("meeting.title")
                        .onSubmit { saveTitle() }
                    if vm.canSaveTitle || vm.isSavingTitle {
                        Button(vm.isSavingTitle ? "Saving…" : "Save") { saveTitle() }
                            .disabled(!vm.canSaveTitle)
                            .accessibilityIdentifier("meeting.title.save")
                    }
                }
                HStack(spacing: 10) {
                    Text(vm.meeting.startedAt.formatted(date: .abbreviated, time: .shortened))
                    if let end = vm.meeting.endedAt {
                        Text("·")
                        Text(end.timeIntervalSince(vm.meeting.startedAt).clockString)
                    }
                    Spacer(minLength: 0)
                    Menu {
                        Picker("Template", selection: Binding(get: { vm.meeting.templateID }, set: { vm.setTemplate($0) })) {
                            ForEach(SummaryTemplates.all) { Text($0.name).tag($0.id) }
                        }
                        .pickerStyle(.inline)
                    } label: {
                        Label(SummaryTemplates.all.first { $0.id == vm.meeting.templateID }?.name ?? "General", systemImage: "doc.text")
                    }
                    .menuStyle(.borderlessButton)
                    .fixedSize()
                    .font(.system(size: 12))
                    .tint(Theme.secondary)
                    .accessibilityIdentifier("meeting.template")
                }
                .font(.system(size: 11)).foregroundStyle(Theme.secondary)
                if organizing {
                    ScrollView(.horizontal) {
                        OrganizeBar(meetingID: vm.id, library: app.library)
                            .padding(.vertical, 4)
                    }
                    .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(.horizontal, 28)
            .padding(.top, 18)
            .padding(.bottom, 12)
        }
    }

    private var actions: some View {
        HStack(spacing: 16) {
            Button(vm.summary == nil ? "Summarize" : "Regenerate", systemImage: "sparkles") {
                showNotes = false
                vm.showSummary = true
                Task { await vm.regenerateSummary(); await app.refreshRecent() }
            }
            .disabled(!vm.canSummarize)
            .accessibilityIdentifier("meeting.summarize")
            Spacer()
            Button("Folder and tags", systemImage: "folder") { organizing.toggle() }
                .labelStyle(.iconOnly)
                .help("Change folder and tags")
                .accessibilityIdentifier("meeting.organize")
                .foregroundStyle(organizing ? Theme.highlight : Theme.secondary)
            Button("Delete", systemImage: "trash") { app.deleteMeeting(vm.meeting) }
                .labelStyle(.iconOnly)
                .disabled(vm.isRegenerating)
                .help("Delete this meeting")
                .accessibilityIdentifier("meeting.delete")
            Button("Add a todo from this meeting", systemImage: "plus.circle") {
                app.todos.lastError = nil
                newTodo = TodoItem(title: "", owner: "Me", meetingID: vm.meeting.id, meetingTitle: vm.meeting.title)
            }
            .labelStyle(.iconOnly)
            .help("Add a todo linked to this meeting")
            .accessibilityIdentifier("meeting.addTodo")
            Button(showPanel ? "Hide Notes and Questions" : "Show Notes and Questions", systemImage: "sidebar.right") {
                showNotes = false
                showPanel.toggle()
            }
                .labelStyle(.iconOnly)
                .help(showPanel ? "Hide notes and questions" : "Show notes and questions")
                .accessibilityIdentifier("meeting.panel")
        }
        .buttonStyle(.borderless)
        .padding(.horizontal, 20)
        .padding(.vertical, 9)
    }

    private func saveTitle() {
        Task {
            await vm.saveTitle()
            await app.refreshRecent()
        }
    }

    private var warnings: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Theme.flag)
            VStack(alignment: .leading, spacing: 4) {
                ForEach(Array(vm.warnings.enumerated()), id: \.offset) { _, warning in Text(warning) }
            }
            .font(.system(size: 12))
            Spacer()
            Button("Dismiss", systemImage: "xmark") { vm.warnings.removeAll() }
                .labelStyle(.iconOnly)
                .buttonStyle(.borderless)
        }
        .padding(.horizontal, 28)
        .padding(.vertical, 10)
        .background(Theme.flag.opacity(0.1))
    }

    private enum Pane { case summary, transcript, notes }

    private var pane: Pane {
        if showNotes { return .notes }
        return hasSummary && vm.showSummary ? .summary : .transcript
    }

    private func select(_ pane: Pane) {
        showNotes = pane == .notes
        vm.showSummary = pane == .summary
        if showNotes { vm.focusedNote = nil }
    }

    private var centerColumn: some View {
        VStack(alignment: .leading, spacing: 0) {
            if hasSummary || !showPanel {
                Picker("Meeting view", selection: Binding(get: { pane }, set: select)) {
                    if hasSummary { Text("Summary").tag(Pane.summary) }
                    Text("Transcript").tag(Pane.transcript)
                    if !showPanel { Text("Notes").tag(Pane.notes) }
                }
                .pickerStyle(.segmented).labelsHidden()
                .frame(width: hasSummary && !showPanel ? 264 : 184)
                .accessibilityIdentifier("meeting.pane")
                .padding(.horizontal, 28)
                .padding(.vertical, 10)
            }
            ZStack {
                switch pane {
                case .notes:
                    NotesList(vm: vm).padding(.horizontal, 8)
                case .summary:
                    SummaryView(
                        app: app, meeting: vm.meeting, transcript: vm.transcript,
                        summary: vm.summary, isLoading: vm.isRegenerating,
                        fix: vm.canCorrect ? { term in Task { await vm.fix(term) } } : nil,
                        dismiss: { term in Task { await vm.dismiss(term) } }
                    )
                    .transition(.rise)
                case .transcript:
                    TranscriptView(vm: vm).transition(.rise)
                }
            }
            .frame(maxHeight: .infinity)
            // The transcript scrolls under the composer and fades out behind it.
            .safeAreaInset(edge: .bottom, spacing: 0) {
                if pane != .summary {
                    NoteComposer(vm: vm)
                        .frame(maxWidth: 720)
                        .padding(.horizontal, 28)
                        .padding(.vertical, 12)
                        .background(LinearGradient(colors: [Theme.background.opacity(0), Theme.background], startPoint: .top, endPoint: .init(x: 0.5, y: 0.35)))
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }
            }
        }
        .frame(maxWidth: .infinity)
        .motion(value: [hasSummary, vm.showSummary])
    }
}

/// Two or three options in a capsule, the selection sliding between them.
struct PillTabs<Value: Hashable>: View {
    @Binding var selection: Value
    let options: [(Value, String)]
    @Namespace private var namespace

    var body: some View {
        HStack(spacing: 2) {
            ForEach(options, id: \.0) { value, title in
                Button { selection = value } label: {
                    Text(title)
                        .font(.system(size: 12, weight: selection == value ? .medium : .regular))
                        .foregroundStyle(selection == value ? Theme.text : Theme.secondary)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 5)
                        .background {
                            if selection == value {
                                Capsule().fill(Theme.surface).shadow(color: .black.opacity(0.06), radius: 2, y: 1)
                                    .matchedGeometryEffect(id: "selection", in: namespace)
                            }
                        }
                        .contentShape(Capsule())
                }
                .buttonStyle(PressableStyle())
            }
        }
        .padding(3)
        .background(Theme.bubble, in: Capsule())
        .motion(Motion.quick, value: selection)
        .accessibilityElement(children: .contain)
    }
}
