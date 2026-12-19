import SwiftUI

struct MenuBarContent: View {
    let model: AppModel

    var body: some View {
        if let error = model.lastError {
            Text(error)
            Button("Dismiss") { model.lastError = nil }
            Divider()
        }

        Button("Open Scribe") { model.showLibrary() }
            .keyboardShortcut("o")
        Menu("Recent Meetings") {
            if model.recentMeetings.isEmpty { Text("None yet") }
            ForEach(model.recentMeetings) { meeting in
                Button(meeting.title) { model.openPast(meeting) }
            }
        }
        Button("Settings…") { model.showSettings() }
            .keyboardShortcut(",")
        Divider()
        Button("Quit Scribe") { NSApp.terminate(nil) }
            .keyboardShortcut("q")
    }
}
