import Core
import GoogleCalendar
import SwiftUI

struct CalendarSettingsSection: View {
    @Bindable var model: CalendarModel
    @State private var clientID = ""
    @State private var clientSecret = ""
    @State private var savedSecret = ""
    @State private var loadedConfiguration = false
    @State private var disconnecting: CalendarModel.Connection?

    private var trimmedID: String { clientID.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var trimmedSecret: String { clientSecret.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        Section {
            Text("Choose which calendars appear in Upcoming. Scribe has read-only access.")
                .font(.system(size: 12)).foregroundStyle(Theme.secondary)
            if model.connections.isEmpty {
                Group {
                    TextField("Desktop client ID", text: $clientID)
                        .textFieldStyle(.roundedBorder)
                        .accessibilityIdentifier("calendars.clientID")
                    SecureField("Desktop client secret", text: $clientSecret)
                        .textFieldStyle(.roundedBorder)
                        .accessibilityIdentifier("calendars.clientSecret")
                    Text("Use the ID and secret from the same Desktop OAuth client. Enable the Google Calendar API for its project.")
                        .font(.system(size: 12)).foregroundStyle(Theme.secondary)
                    Button("Save configuration") {
                        do {
                            try model.saveConfiguration(clientID: clientID, clientSecret: clientSecret)
                            savedSecret = trimmedSecret
                        }
                        catch { model.lastError = error.localizedDescription }
                    }
                    .disabled(model.isBusy || trimmedID.isEmpty || trimmedSecret.isEmpty)
                }
                .disabled(model.isBusy)
            }
            ForEach(model.connections) { connection in
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Text(connection.account.email).font(.system(size: 13, weight: .medium))
                        Spacer()
                        Button("Disconnect…", role: .destructive) { disconnecting = connection }
                            .disabled(model.isBusy)
                    }
                    ForEach(connection.calendars) { calendar in
                        Toggle(calendar.summary, isOn: Binding(
                            get: { model.connections.first { $0.id == connection.id }?.selectedIDs.contains(calendar.id) == true },
                            set: { enabled in
                                model.select(calendar.id, accountID: connection.id, enabled: enabled)
                                Task { await model.refresh() }
                            }))
                            .disabled(model.isBusy)
                    }
                    if let error = model.accountErrors[connection.id] {
                        Text(error).font(.system(size: 12)).foregroundStyle(Theme.recording)
                        Text("Use Add Google account to sign in again.")
                            .font(.system(size: 12)).foregroundStyle(Theme.secondary)
                    }
                }
                .padding(.vertical, 4)
            }
            HStack {
                Button("Add Google account", systemImage: "plus") { model.connect() }
                    .disabled(model.clientID.isEmpty || model.isBusy || (model.connections.isEmpty &&
                        (trimmedID != model.clientID || savedSecret.isEmpty || trimmedSecret != savedSecret)))
                    .accessibilityIdentifier("calendars.connect")
                if model.isBusy { ProgressView().controlSize(.small) }
                if model.isConnecting {
                    Text("Complete sign-in in your browser.").font(.system(size: 12)).foregroundStyle(Theme.secondary)
                    Button("Cancel") { model.cancelConnection() }
                } else if !model.connections.isEmpty {
                    Spacer()
                    Button("Refresh calendars") { Task { await model.refresh() } }.disabled(model.isBusy)
                }
            }
            if let error = model.lastError {
                Text(error).font(.system(size: 12)).foregroundStyle(Theme.recording)
            }
        } header: {
            Label("Google Calendar", systemImage: "calendar")
        }
        .onAppear {
            guard !loadedConfiguration else { return }
            loadedConfiguration = true
            clientID = model.clientID
            clientSecret = model.clientSecret
            savedSecret = trimmedSecret
        }
        .task { await model.refresh() }
        .alert("Disconnect Google account?", isPresented: Binding(
            get: { disconnecting != nil }, set: { if !$0 { disconnecting = nil } })) {
            Button("Disconnect", role: .destructive) {
                if let connection = disconnecting { model.disconnect(connection.id) }
                disconnecting = nil
            }
            Button("Cancel", role: .cancel) { disconnecting = nil }
        } message: {
            Text("Scribe will remove this account's local credentials and events. Saved meetings and notes stay unchanged. You can also remove Scribe's access in your Google account settings.")
        }
    }
}

struct UpcomingView: View {
    let app: AppModel
    @Bindable var model: CalendarModel
    @State private var linking: GoogleCalendarEvent?

    var body: some View {
        let now = Date.now
        let events = model.visibleEvents(at: now)
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(model.showingRecent ? "Recent meetings" : "Upcoming").font(Theme.pageTitle)
                    Text(model.showingRecent ? "Link meetings from the past seven days to saved transcripts." :
                            "Next seven days. Find finished meetings in Recent.")
                        .font(.system(size: 13)).foregroundStyle(Theme.secondary)
                }
                Spacer()
                PillTabs(selection: $model.showingRecent, options: [(false, "Upcoming"), (true, "Recent")])
                if model.isBusy { ProgressView().controlSize(.small) }
                Button("Refresh", systemImage: "arrow.clockwise") { Task { await model.refresh() } }
                    .disabled(model.isBusy || model.connections.isEmpty)
                    .accessibilityIdentifier("calendars.refresh")
            }
            .padding(.bottom, 24)

            if model.connections.isEmpty {
                empty("Connect Google Calendar", detail: "Add one or more Google accounts in Settings, then choose your calendars.")
            } else {
                if !model.accountErrors.isEmpty {
                    HStack {
                        Label("Some calendars could not refresh.", systemImage: "exclamationmark.triangle")
                        Spacer()
                        Button("Review accounts") { app.showSettings() }
                    }
                    .font(.system(size: 13)).foregroundStyle(Theme.secondary).padding(.bottom, 16)
                }
                if events.isEmpty && !model.isBusy {
                    if model.accountErrors.isEmpty {
                        empty(model.showingRecent ? "No recent meetings" : "No upcoming meetings",
                              detail: "There are no timed events in your selected calendars for this period. All-day and declined events are not shown.")
                    } else {
                        empty("Calendar access needs attention", detail: "Open calendar settings to check your accounts, then try refreshing again.")
                    }
                } else {
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 0) {
                            ForEach(events) { event in
                                eventRow(event, now: now)
                                Rectangle().fill(Theme.border).frame(height: 1)
                            }
                        }
                        .accessibilityIdentifier("calendars.events")
                    }
                }
            }
            if let date = model.lastRefresh, !model.connections.isEmpty {
                Text("Last checked \(date.formatted(date: .omitted, time: .shortened))")
                    .font(.system(size: 12)).foregroundStyle(Theme.tertiary).padding(.top, 12)
            }
        }
        .padding(40)
        .frame(maxWidth: 840)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .sheet(item: $linking) { event in
            TranscriptPicker(event: event, library: app.library) { meeting in
                model.linkTranscript(meeting.id, to: event)
                linking = nil
                app.openPast(meeting, showTranscript: true)
            }
        }
        .task {
            while !Task.isCancelled {
                await model.refresh()
                do { try await Task.sleep(for: .seconds(60)) }
                catch { return }
            }
        }
    }

    private func empty(_ title: String, detail: String) -> some View {
        VStack(spacing: 12) {
            Text(title).font(.system(size: 17, weight: .medium))
            Text(detail).font(.system(size: 13)).foregroundStyle(Theme.secondary)
                .multilineTextAlignment(.center).frame(maxWidth: 380)
            Button("Calendar settings") { app.showSettings() }.buttonStyle(QuietButtonStyle())
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func eventRow(_ event: GoogleCalendarEvent, now: Date) -> some View {
        HStack(alignment: .center, spacing: 20) {
            VStack(alignment: .leading, spacing: 4) {
                Text(event.start.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day()))
                    .font(.system(size: 12)).foregroundStyle(Theme.secondary)
                Text(event.start.formatted(date: .omitted, time: .shortened))
                    .font(.system(size: 15, weight: .medium)).monospacedDigit()
            }
            .frame(width: 110, alignment: .leading)
            VStack(alignment: .leading, spacing: 4) {
                Text(event.title).font(.system(size: 15, weight: .medium)).lineLimit(2)
                Text("\(model.calendarName(for: event)) · \(model.accountEmail(for: event))")
                    .font(.system(size: 12)).foregroundStyle(Theme.secondary).lineLimit(1)
            }
            Spacer(minLength: 0)
            if let id = model.linkedMeetingID(for: event),
               let entry = app.library.entries.first(where: { $0.id == id && $0.hasTranscript }) {
                Button("Open transcript") { app.openPast(entry.meeting, showTranscript: true) }
                    .help(entry.meeting.title)
                Menu {
                    Button("Change transcript…") { linking = event }
                    Button("Unlink transcript") { model.linkTranscript(nil, to: event) }
                } label: {
                    Label("Transcript options", systemImage: "ellipsis.circle").labelStyle(.iconOnly)
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
            } else if event.start <= now {
                Button("Link transcript…") { linking = event }
            }
        }
        .padding(.vertical, 18)
    }
}

private struct TranscriptPicker: View {
    let event: GoogleCalendarEvent
    let library: LibraryModel
    let link: (Meeting) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var selection: UUID?

    var body: some View {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let matches = library.entries.filter {
            $0.hasTranscript && (term.isEmpty || $0.meeting.title.localizedCaseInsensitiveContains(term))
        }
        let selected = matches.first { $0.id == selection }
        VStack(alignment: .leading, spacing: 14) {
            Text("Link transcript").font(Theme.listTitle)
            Text(event.title).font(.headline)
            Text(event.start.formatted(date: .abbreviated, time: .shortened))
                .foregroundStyle(Theme.secondary)
            TextField("Search saved meetings by title", text: $query)
            List(matches, selection: $selection) { entry in
                VStack(alignment: .leading, spacing: 4) {
                    Text(entry.meeting.title)
                    Text(entry.meeting.startedAt.formatted(date: .abbreviated, time: .shortened))
                        .font(.caption).foregroundStyle(.secondary)
                }
                .padding(.vertical, 4)
            }
            .overlay {
                if matches.isEmpty {
                    Text(term.isEmpty ? "No saved transcripts. Check Settings → Hex and wait for Scribe to import the meeting." :
                            "No saved meeting titles match your search.")
                        .foregroundStyle(Theme.secondary).multilineTextAlignment(.center).padding()
                }
            }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Link and open") {
                    if let selected { link(selected.meeting) }
                }
                .disabled(selected == nil)
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(24)
        .frame(width: 480, height: 480)
    }
}
