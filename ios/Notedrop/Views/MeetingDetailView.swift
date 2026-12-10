import SwiftUI

struct MeetingDetailView: View {
    let meetingID: String
    @State private var store = MeetingStore.shared
    @State private var processor = MeetingProcessor.shared
    @State private var transcription = TranscriptionService.shared
    @State private var summarization = SummarizationService.shared
    @State private var showShare = false
    @State private var shareItems: [Any] = []
    @State private var transcriptExpanded = false

    var body: some View {
        if let meeting = store.meeting(id: meetingID) {
            content(meeting)
        } else {
            ContentUnavailableView("Meeting deleted", systemImage: "trash")
        }
    }

    private func content(_ meeting: Meeting) -> some View {
        // Read from disk once per render pass, not once per use.
        let summary = store.summary(for: meeting)
        let transcript = store.transcript(for: meeting)
        return ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                header(meeting)

                if isProcessing {
                    processingBanner
                } else if let problem = meeting.transcriptionError {
                    issueBanner(problem, actionTitle: "Transcribe") {
                        run(meeting, transcribe: true)
                    }
                }

                section(title: "Brief", trailing: meeting.summaryEngine) {
                    if !summary.isEmpty {
                        MarkdownView(markdown: summary)
                        if let note = meeting.summaryError {
                            Text(note).font(.caption).foregroundStyle(.secondary)
                        }
                    } else {
                        Text(meeting.summaryError ?? "Summary not generated yet.")
                            .foregroundStyle(.secondary)
                    }
                }

                section(title: "Transcript", trailing: meeting.whisperModel) {
                    if transcript.isEmpty {
                        Text("Transcript missing.").foregroundStyle(.secondary)
                    } else {
                        Text(transcript)
                            .font(.callout)
                            .lineLimit(transcriptExpanded ? nil : 12)
                            .textSelection(.enabled)
                        Button(transcriptExpanded ? "Show less" : "Show full transcript") {
                            transcriptExpanded.toggle()
                        }
                        .font(.footnote.weight(.medium))
                    }
                }
            }
            .padding()
        }
        .navigationTitle(meeting.title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                Menu {
                    Button("Transcribe Again", systemImage: "waveform.badge.magnifyingglass") {
                        run(meeting, transcribe: true)
                    }
                    .disabled(processor.isBusy)
                    Button("Regenerate Brief", systemImage: "sparkles") {
                        run(meeting, transcribe: false)
                    }
                    .disabled(processor.isBusy || !meeting.hasTranscript)
                } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .accessibilityLabel("Reprocess")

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

    // MARK: - Subviews

    private var isProcessing: Bool { processor.activeMeetingID == meetingID }

    private var processingBanner: some View {
        HStack(spacing: 10) {
            ProgressView()
            Text(processingText).font(.callout)
            Spacer()
        }
        .padding(12)
        .background(Color.blue.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))
    }

    private var processingText: String {
        switch transcription.status {
        case .downloadingModel(_, let p): return "Downloading speech model… \(Int(p * 100))%"
        case .loadingModel: return "Preparing speech model…"
        case .preparingSpeechAssets: return "Preparing Apple speech model…"
        case .transcribing(let p): return p.map { "Transcribing… \(Int($0 * 100))%" } ?? "Transcribing…"
        case .failed(let m): return m
        case .idle:
            if case .running(_, _, let label) = summarization.status { return label }
            return "Working…"
        }
    }

    private func issueBanner(_ message: String, actionTitle: String, action: @escaping () -> Void) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
            Text(message).font(.callout)
            Spacer(minLength: 8)
            Button(actionTitle, action: action)
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .disabled(processor.isBusy)
        }
        .padding(12)
        .background(Color.orange.opacity(0.1), in: RoundedRectangle(cornerRadius: 10))
    }

    @ViewBuilder
    private func section<C: View>(title: String, trailing: String?, @ViewBuilder content: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(title.uppercased())
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                if let trailing {
                    Text(trailing).font(.caption2).foregroundStyle(.tertiary).lineLimit(1)
                }
            }
            content()
        }
    }

    private func header(_ meeting: Meeting) -> some View {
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

    // MARK: - Actions

    private func run(_ meeting: Meeting, transcribe: Bool) {
        Task { await processor.process(meetingID: meeting.id, transcribe: transcribe) }
    }

    private func share(_ items: [Any]) {
        shareItems = items
        showShare = true
    }

    private func formatDate(_ d: Date) -> String {
        d.formatted(date: .abbreviated, time: .shortened)
    }

    private func formatDuration(_ t: TimeInterval) -> String {
        guard t > 0 else { return "—" }
        let m = Int(t) / 60
        if m < 1 { return "\(Int(t)) s" }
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
