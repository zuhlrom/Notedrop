import SwiftUI

/// The big record button + live status. Owns the per-meeting flow:
/// record → transcribe → (placeholder) summarise → save.
struct RecordingView: View {
    @State private var recorder = AudioRecorder()
    @State private var transcription = TranscriptionService.shared
    @State private var summarization = SummarizationService.shared
    @State private var store = MeetingStore.shared

    @State private var currentMeetingID: String?
    @State private var isProcessing = false
    @State private var errorMessage: String?

    var body: some View {
        VStack(spacing: 16) {
            HStack {
                Image(systemName: store.isUsingiCloud ? "icloud.fill" : "internaldrive")
                    .foregroundStyle(.secondary)
                Text(store.isUsingiCloud ? "Saving to iCloud Drive" : "Saving on this device")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                statusBadge
            }
            .padding(.horizontal)

            timerView
            levelMeter
            recordButton

            if let msg = currentStatusMessage {
                Text(msg)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal)
            }

            if let errorMessage {
                Text(errorMessage)
                    .font(.callout)
                    .foregroundStyle(.red)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal)
            }
        }
        .padding(.vertical, 16)
    }

    // MARK: - Subviews

    @ViewBuilder
    private var statusBadge: some View {
        switch recorder.state {
        case .recording:
            Label("REC", systemImage: "circle.fill")
                .foregroundStyle(.red)
                .font(.caption.weight(.bold))
        default:
            EmptyView()
        }
    }

    private var timerView: some View {
        Text(formatTime(recorder.elapsed))
            .font(.system(size: 44, weight: .semibold, design: .rounded))
            .monospacedDigit()
            .foregroundStyle(.primary)
    }

    private var levelMeter: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(Color.secondary.opacity(0.15))
                Capsule()
                    .fill(LinearGradient(colors: [.blue, .purple],
                                         startPoint: .leading, endPoint: .trailing))
                    .frame(width: geo.size.width * CGFloat(min(1.0, max(0.02, Double(recorder.level)))))
                    .animation(.easeOut(duration: 0.08), value: recorder.level)
            }
        }
        .frame(height: 6)
        .padding(.horizontal)
    }

    private var recordButton: some View {
        Button(action: toggle) {
            ZStack {
                Circle()
                    .fill(recorder.state.isRecording ? Color.red : Color.blue)
                    .frame(width: 96, height: 96)
                    .shadow(color: (recorder.state.isRecording ? Color.red : Color.blue).opacity(0.4),
                            radius: 16, y: 4)
                Image(systemName: recorder.state.isRecording ? "stop.fill" : "mic.fill")
                    .font(.system(size: 36, weight: .bold))
                    .foregroundStyle(.white)
            }
        }
        .disabled(isProcessing)
        .accessibilityLabel(recorder.state.isRecording ? "Stop recording" : "Start recording")
    }

    private var currentStatusMessage: String? {
        if isProcessing {
            switch transcription.status {
            case .loadingModel(let name):
                return "Preparing transcription model (\(name))…"
            case .downloadingModel(let p):
                return "Downloading model… \(Int(p * 100))%"
            case .transcribing:
                return "Transcribing on-device…"
            case .done:
                if case .running(let s, let t, let label) = summarization.status {
                    return "\(label) (\(s)/\(t))"
                }
                return "Saving…"
            case .failed(let m):
                return "Transcription failed: \(m)"
            case .idle:
                return "Working…"
            }
        }
        return nil
    }

    // MARK: - Actions

    private func toggle() {
        if recorder.state.isRecording {
            Task { await stop() }
        } else {
            Task { await start() }
        }
    }

    private func start() async {
        errorMessage = nil
        let id = UUID().uuidString.prefix(12).lowercased()
        let url = store.audioURL(for: String(id))
        currentMeetingID = String(id)

        let m = Meeting(
            id: String(id),
            title: defaultTitle(now: Date()),
            createdAt: Date(),
            finishedAt: nil,
            durationSeconds: 0,
            languageCode: nil,
            languageDisplay: nil,
            hasTranscript: false,
            hasSummary: false,
            whisperModel: TranscriptionService.shared.modelName,
            summaryError: nil
        )
        store.save(m)

        if await recorder.start(writingTo: url) == nil {
            switch recorder.state {
            case .denied:
                errorMessage = "Microphone permission was denied. Enable it in Settings → Notedrop."
            case .failed(let msg):
                errorMessage = msg
            default:
                errorMessage = "Could not start recording."
            }
            store.delete(m)
        }
    }

    private func stop() async {
        let elapsed = recorder.elapsed
        recorder.stop()
        guard let id = currentMeetingID,
              var meeting = store.meetings.first(where: { $0.id == id }) else { return }

        meeting.durationSeconds = elapsed
        meeting.finishedAt = Date()
        store.save(meeting)

        isProcessing = true
        defer { isProcessing = false }

        do {
            let result = try await transcription.transcribe(audioURL: store.audioURL(for: id))
            try result.text.write(to: store.transcriptURL(for: id), atomically: true, encoding: .utf8)
            meeting.hasTranscript = true
            meeting.languageCode = result.detectedLanguage
            meeting.languageDisplay = languageName(result.detectedLanguage)
            store.save(meeting)

            let brief = await summarization.summarize(transcript: result.text,
                                                      languageCode: result.detectedLanguage)
            try brief.write(to: store.summaryURL(for: id), atomically: true, encoding: .utf8)
            meeting.hasSummary = true
            // Pull a real title from the brief's H1 if present.
            if let title = firstHeading(in: brief) { meeting.title = title }
            store.save(meeting)
        } catch {
            errorMessage = "Transcription failed: \(error.localizedDescription)"
        }
    }

    // MARK: - Helpers

    private func formatTime(_ t: TimeInterval) -> String {
        let total = Int(t)
        let h = total / 3600
        let m = (total % 3600) / 60
        let s = total % 60
        return h > 0 ? String(format: "%d:%02d:%02d", h, m, s)
                     : String(format: "%02d:%02d", m, s)
    }

    private func defaultTitle(now: Date) -> String {
        let f = DateFormatter()
        f.dateStyle = .medium; f.timeStyle = .short
        return "Meeting · " + f.string(from: now)
    }

    private func languageName(_ code: String?) -> String? {
        guard let code else { return nil }
        return Locale.current.localizedString(forLanguageCode: code)?.capitalized ?? code.uppercased()
    }

    private func firstHeading(in markdown: String) -> String? {
        for line in markdown.split(separator: "\n") {
            let s = line.trimmingCharacters(in: .whitespaces)
            if s.hasPrefix("# ") { return String(s.dropFirst(2)).trimmingCharacters(in: .whitespaces) }
        }
        return nil
    }
}

private extension AudioRecorder.State {
    var isRecording: Bool {
        if case .recording = self { return true }
        return false
    }
}
