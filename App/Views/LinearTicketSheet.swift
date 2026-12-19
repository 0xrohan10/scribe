import Core
import Intelligence
import SwiftUI

struct LinearTicketSheet: View {
    let app: AppModel
    let meeting: Meeting
    let transcript: Transcript
    let summary: MeetingSummary
    @Environment(\.dismiss) private var dismiss
    @State private var selection: Set<Int> = []
    @State private var batch = LinearBatch()
    @State private var connection: (service: any LinearService, workspace: LinearWorkspace)?

    private var bullets: [(section: String, text: String)] {
        [("Flagged", summary.flagged), ("Decisions", summary.decisions),
         ("Action items", summary.actionLabels), ("Open questions", summary.openQuestions)]
            .flatMap { section, items in items.map { (section, $0) } }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(batch.phase == .finished ? "Tickets created" : "Create Linear tickets").font(.title2.bold())
            if let workspace = connection?.workspace {
                Text("Workspace: \(workspace.name)").font(.headline)
            }
            Divider()
            if !batch.created.isEmpty {
                ScrollView(.horizontal) {
                    HStack {
                        ForEach(batch.created, id: \.url) { Link($0.identifier, destination: $0.url) }
                    }
                }
            }
            if !batch.unsaved.isEmpty {
                Text("Couldn't save these links to the meeting: \(batch.unsaved.joined(separator: ", ")).")
            }
            switch batch.phase {
            case .selecting:
                if connection != nil { selectionList }
                else if batch.error == nil { ProgressView("Connecting to Linear…") }
            case .generating:
                ProgressView("Generating drafts…")
            case .reviewing, .creating:
                review.disabled(batch.phase == .creating)
            case .finished:
                Text(batch.unsaved.isEmpty ? "Open a ticket above or find it later in the meeting summary." :
                        "Open the tickets above before closing this window.")
            }
            if let error = batch.error { Text(error).foregroundStyle(.red).textSelection(.enabled) }
            Spacer(minLength: 0)
            Divider()
            HStack {
                Button(batch.created.isEmpty ? "Cancel" : "Done") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                    .disabled(batch.phase == .creating)
                Spacer()
                if batch.phase == .selecting, connection != nil {
                    Button("Generate drafts") {
                        batch.phase = .generating
                        batch.error = nil
                    }
                    .disabled(selection.isEmpty)
                    .buttonStyle(.borderedProminent)
                    .accessibilityIdentifier("linear.generate")
                } else if batch.phase == .reviewing, let service = connection?.service {
                    Button(batch.drafts.count == 1 ? "Create 1 ticket" : "Create \(batch.drafts.count) tickets") {
                        Task { await batch.submit(using: service, meetingID: meeting.id, links: app.linearLinks) }
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(!batch.canCreate)
                    .accessibilityIdentifier("linear.create")
                } else if batch.phase == .creating {
                    ProgressView().controlSize(.small)
                    Text("Creating tickets…")
                }
            }
        }
        .padding(22)
        .frame(width: 600, height: 560)
        .interactiveDismissDisabled(batch.phase == .creating)
        .task { await connect() }
        .task(id: batch.phase) {
            guard batch.phase == .generating else { return }
            do {
                guard let llm = app.makeLLM() else { throw CocoaError(.featureUnsupported) }
                let selected = bullets.enumerated().compactMap { selection.contains($0.offset) ? $0.element.text : nil }
                batch.drafts = try await LinearDraftGenerator(llm: llm)
                    .drafts(bullets: selected, meeting: meeting, transcript: transcript)
                batch.phase = .reviewing
            } catch {
                batch.error = "Couldn't generate drafts. Check your AI settings and the meeting transcript, then try again."
                batch.phase = .selecting
            }
        }
    }

    private var selectionList: some View {
        let bullets = self.bullets
        return VStack(alignment: .leading, spacing: 12) {
            Text("Choose one bullet per ticket. Your AI provider will use the transcript to draft each ticket. You can edit the drafts before sending them to Linear.")
                .foregroundStyle(.secondary)
            if bullets.isEmpty { Text("This summary has no bullets to select.") }
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(bullets.indices, id: \.self) { index in
                        let bullet = bullets[index]
                        if index == 0 || bullets[index - 1].section != bullet.section {
                            Text(bullet.section).font(.headline).padding(.top, 6)
                        }
                        Toggle(bullet.text, isOn: Binding(
                            get: { selection.contains(index) },
                            set: { if $0 { selection.insert(index) } else { selection.remove(index) } }))
                            .toggleStyle(.checkbox)
                            .accessibilityIdentifier("linear.bullet.\(index)")
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    private var review: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Picker("Team", selection: $batch.teamID) {
                    Text("Choose team").tag(String?.none)
                    ForEach(connection?.workspace.teams ?? []) { Text($0.name).tag(Optional($0.id)) }
                }
                Picker("Project", selection: $batch.projectID) {
                    Text("None").tag(String?.none)
                    ForEach(batch.projects) { Text($0.name).tag(Optional($0.id)) }
                }
                .disabled(batch.loadingProjects || batch.teamID == nil)
            }
            .disabled(!batch.created.isEmpty)
            .task(id: batch.teamID) {
                if let service = connection?.service { await batch.loadProjects(using: service) }
            }
            if let error = batch.projectError { Text(error).foregroundStyle(.secondary) }
            Text("Review the quotes and speaker names before sharing them with this team. Tickets will be unassigned.")
                .foregroundStyle(.secondary)
            ScrollView {
                VStack(spacing: 12) {
                    ForEach($batch.drafts) { $draft in
                        VStack(alignment: .leading) {
                            TextField("Ticket title", text: $draft.title).font(.headline)
                            TextEditor(text: $draft.description)
                                .font(.body).frame(height: 150).border(.separator)
                                .accessibilityLabel("Ticket description")
                        }
                    }
                }
                .padding(3)
            }
        }
    }

    private func connect() async {
        do {
            let client = try app.makeLinearService()
            let result = try await client.workspace()
            guard !result.teams.isEmpty else {
                batch.error = "No accessible teams in \(result.name). Check the key's team permissions."
                return
            }
            connection = (client, result)
            if result.teams.count == 1 { batch.teamID = result.teams[0].id }
        } catch {
            batch.error = app.linearKey.isConfigured ? "Couldn't connect to Linear. Check the key in Settings and your connection." :
                "Add your personal API key in Settings under Linear."
        }
    }
}
