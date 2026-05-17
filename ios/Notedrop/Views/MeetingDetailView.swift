import SwiftUI

struct MeetingDetailView: View {
    let meeting: Meeting
    @State private var store = MeetingStore.shared
    @State private var showShare = false
    @State private var shareItems: [Any] = []

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                header
                if !summary.isEmpty {
                    section(title: "Brief") {
                        // Best-effort markdown rendering. Full GFM tables
                        // come in a later pass; AttributedString gets us
                        // headings, bold, lists.
                        if let attr = try? AttributedString(markdown: summary,
                                                            options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)) {
                            Text(attr).textSelection(.enabled)
                        } else {
                            Text(summary).textSelection(.enabled)
                        }
                    }
                } else {
                    Text("Summary not generated yet.")
                        .foregroundStyle(.secondary)
                }
                section(title: "Transcript") {
                    Text(transcript.isEmpty ? "Transcript missing." : transcript)
                        .font(.callout)
                        .foregroundStyle(.primary)
                        .textSelection(.enabled)
                }
            }
            .padding()
        }
        .navigationTitle(meeting.title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                Menu {
                    Button("Share Transcript", systemImage: "doc.text") {
                        share([store.transcriptURL(for: meeting.id)])
                    }
                    .disabled(!meeting.hasTranscript)
                    Button("Share Summary", systemImage: "doc.richtext") {
                        share([store.summaryURL(for: meeting.id)])
                    }
                    .disabled(!meeting.hasSummary)
                    Button("Share Audio", systemImage: "waveform") {
                        share([store.audioURL(for: meeting.id)])
                    }
                    Divider()
                    Button("Show in Files", systemImage: "folder") {
                        share([store.folder(for: meeting.id)])
                    }
                } label: {
                    Image(systemName: "square.and.arrow.up")
                }
            }
        }
        .sheet(isPresented: $showShare) {
            ShareSheet(activityItems: shareItems)
        }
    }

    private var transcript: String { store.transcript(for: meeting) }
    private var summary: String { store.summary(for: meeting) }

    @ViewBuilder
    private func section<C: View>(title: String, @ViewBuilder content: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title.uppercased())
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
            content()
        }
    }

    @ViewBuilder
    private var header: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                Label(formatDate(meeting.finishedAt ?? meeting.createdAt), systemImage: "calendar")
                Label(formatDuration(meeting.durationSeconds), systemImage: "clock")
                if let lang = meeting.languageDisplay {
                    Label(lang, systemImage: "globe")
                }
            }
            .font(.caption)
            .foregroundStyle(.secondary)
        }
    }

    private func share(_ items: [Any]) {
        shareItems = items
        showShare = true
    }

    private func formatDate(_ d: Date) -> String {
        let f = DateFormatter()
        f.dateStyle = .medium; f.timeStyle = .short
        return f.string(from: d)
    }

    private func formatDuration(_ t: TimeInterval) -> String {
        guard t > 0 else { return "—" }
        let m = Int(t) / 60
        if m < 60 { return "\(m) min" }
        return "\(m / 60)h \(m % 60)m"
    }
}

struct ShareSheet: UIViewControllerRepresentable {
    let activityItems: [Any]
    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: activityItems, applicationActivities: nil)
    }
    func updateUIViewController(_ vc: UIActivityViewController, context: Context) {}
}
