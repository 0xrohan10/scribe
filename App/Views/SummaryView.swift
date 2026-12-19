import AppKit
import Core
import SwiftUI

struct SummaryView: View {
    let app: AppModel
    let meeting: Meeting
    let transcript: Transcript
    @State private var showTickets = false
    @State private var links: [(identifier: String, url: URL)] = []
    @State private var linkError = false
    let summary: MeetingSummary?
    let isLoading: Bool
    /// Applies a suggested spelling. Without one, misheard words can only be dismissed.
    var fix: ((UncertainTerm) -> Void)?
    var dismiss: ((UncertainTerm) -> Void)?
    @State private var copied = false
    /// Animates sections after a new summary appears. Existing summaries appear without an entrance animation.
    @State private var revealed = true

    var body: some View {
        ScrollView {
            ZStack(alignment: .top) {
                if let summary, !isLoading {
                    VStack(alignment: .leading, spacing: 20) {
                        HStack(alignment: .firstTextBaseline) {
                            Text("Overview").font(Theme.sectionTitle)
                            Spacer()
                            Button(copied ? "Copied" : "Copy Markdown", systemImage: copied ? "checkmark" : "doc.on.doc") {
                                NSPasteboard.general.clearContents()
                                NSPasteboard.general.setString(summary.markdown, forType: .string)
                                copied = true
                                Task {
                                    try? await Task.sleep(for: .seconds(1.5))
                                    copied = false
                                }
                            }
                            .buttonStyle(.borderless)
                            .labelStyle(.iconOnly)
                            .help(copied ? "Copied" : "Copy Markdown")
                            .contentTransition(.symbolEffect(.replace))
                            .motion(Motion.quick, value: copied)
                        }
                        .rise(isShown: revealed)
                        Text(summary.overview)
                            .font(.system(size: 13))
                            .lineSpacing(3)
                            .accessibilityIdentifier("summary.overview")
                            .padding(.top, -12)
                        .rise(isShown: revealed, delay: 0.05)
                        VStack(alignment: .leading, spacing: 8) {
                            Button("Create Linear tickets", systemImage: "plus.rectangle.on.rectangle") {
                                showTickets = true
                            }
                            .accessibilityIdentifier("linear.open")
                            .buttonStyle(.borderless)
                            ForEach(links, id: \.url) { issue in
                                Link(issue.identifier, destination: issue.url)
                            }
                            if linkError { Text("Couldn't load Linear links.").foregroundStyle(.secondary) }
                        }
                        .sheet(isPresented: $showTickets) {
                            LinearTicketSheet(app: app, meeting: meeting, transcript: transcript, summary: summary)
                        }
                        .task(id: showTickets ? nil : meeting.id) {
                            guard !showTickets else { return }
                            links = []
                            do {
                                let saved = try await app.linearLinks.load(meetingID: meeting.id)
                                guard !Task.isCancelled else { return }
                                links = saved
                                linkError = false
                            } catch { linkError = true }
                        }
                        Section("Flagged", items: summary.flagged, icon: "star.fill", tint: Theme.flag)
                            .rise(isShown: revealed, delay: 0.1)
                        Section("Decisions", items: summary.decisions, icon: "checkmark.seal")
                            .rise(isShown: revealed, delay: 0.15)
                        Section(
                            "Action items",
                            items: summary.actionLabels,
                            icon: "checklist"
                        )
                        .rise(isShown: revealed, delay: 0.2)
                        Section("Open questions", items: summary.openQuestions, icon: "questionmark.circle")
                            .rise(isShown: revealed, delay: 0.25)
                        UncertainTermsSection(terms: summary.uncertainTerms, fix: fix, dismiss: dismiss)
                            .rise(isShown: revealed, delay: 0.3)
                    }
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityElement(children: .contain)
                    .accessibilityIdentifier("summary")
                    // While the sections stagger in, the column itself only fades.
                    .transition(revealed ? .rise : .opacity)
                    // Once the sections are on screen, so they animate from hidden.
                    .onAppear { revealed = true }
                } else {
                    VStack(spacing: 12) {
                        if isLoading { ProgressView().controlSize(.small) }
                        Text(isLoading ? "Summarizing…" : "No summary yet.").font(.system(size: 15)).foregroundStyle(Theme.secondary)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.top, 80)
                    .transition(.opacity)
                }
            }
            .frame(maxWidth: 720)
            .padding(.horizontal, 28)
            .padding(.vertical, 12)
            .frame(maxWidth: .infinity)
            .motion(value: isLoading || summary == nil)
        }
        .onChange(of: isLoading, initial: true) { _, loading in
            if loading { revealed = false }
        }
    }
}

extension MeetingSummary {
    var actionLabels: [String] {
        actionItems.map { item in
            [item.owner.map { "\($0): " }, item.task, item.due.map { " (due \($0))" }].compactMap { $0 }.joined()
        }
    }
}

private struct Section: View {
    let title: String
    let items: [String]
    let icon: String
    var tint: Color = Theme.secondary

    init(_ title: String, items: [String], icon: String, tint: Color = Theme.secondary) {
        self.title = title
        self.items = items
        self.icon = icon
        self.tint = tint
    }

    var body: some View {
        if !items.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                Label {
                    Text(title).font(Theme.sectionTitle)
                } icon: {
                    Image(systemName: icon).foregroundStyle(tint)
                }
                ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        Text("•").foregroundStyle(Theme.highlight)
                        Text(item).font(.system(size: 13)).lineSpacing(3)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
    }
}

/// Words the model thinks were misheard, each with its guess and a way to accept or dismiss it.
private struct UncertainTermsSection: View {
    let terms: [UncertainTerm]
    let fix: ((UncertainTerm) -> Void)?
    let dismiss: ((UncertainTerm) -> Void)?

    var body: some View {
        if !terms.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                Label {
                    Text("Possibly misheard").font(.system(size: 15, weight: .semibold))
                } icon: {
                    Image(systemName: "ear.trianglebadge.exclamationmark").foregroundStyle(Theme.secondary)
                }
                ForEach(terms, id: \.self) { term in
                    CorrectionRow(term: term, fix: fix, dismiss: dismiss)
                        .transition(.opacity)
                }
                if fix != nil {
                    Text("Fix replaces all matches in this transcript and saves the spelling to your vocabulary.")
                        .font(.caption).foregroundStyle(Theme.secondary)
                }
            }
            .motion(Motion.quick, value: terms)
        }
    }
}

struct CorrectionRow: View {
    let term: UncertainTerm
    let fix: ((UncertainTerm) -> Void)?
    let dismiss: ((UncertainTerm) -> Void)?
    @State private var edit: String?

    private var correction: UncertainTerm? {
        var vocabulary = Vocabulary()
        guard let entry = try? vocabulary.learn(edit ?? term.suggestion, heardAs: term.heard) else { return nil }
        return UncertainTerm(heard: term.heard, suggestion: entry.term)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text("“\(term.heard)”").foregroundStyle(Theme.secondary)
                if let fix {
                    Image(systemName: "arrow.right").font(.system(size: 11)).foregroundStyle(Theme.tertiary)
                    TextField("Enter replacement", text: Binding(get: { edit ?? term.suggestion }, set: { edit = $0 }))
                        .accessibilityLabel("Replacement for \(term.heard)")
                    Button("Fix") { if let correction { fix(correction) } }
                        .buttonStyle(QuietButtonStyle())
                        .disabled(correction == nil)
                } else {
                    Text(term.suggestion)
                    Spacer()
                }
                if let dismiss {
                    Button("Dismiss", systemImage: "xmark") { dismiss(term) }
                        .labelStyle(.iconOnly)
                        .buttonStyle(.borderless)
                        .foregroundStyle(Theme.secondary)
                }
            }
            if let explanation = term.explanation {
                Text(explanation).font(.callout).foregroundStyle(Theme.secondary)
            }
        }
        .font(.system(size: 14))
    }
}
