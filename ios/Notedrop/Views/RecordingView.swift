import SwiftUI

/// The big record button + live status. Owns the per-meeting flow:
/// record → transcribe → summarise → save.
struct RecordingView: View {
    @State private var recorder = AudioRecorder()
    @State private var transcription = TranscriptionService.shared
    @State private var summarization = SummarizationService.shared
    @State private var processor = MeetingProcessor.shared
    @State private var settings = AppSettings.shared
    @State private var store = MeetingStore.shared

    @State private var currentMeetingID: String?
    @State private var errorMessage: String?

    var body: some View {
        VStack(spacing: 14) {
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
            languageMenu

            if let msg = statusMessage {
                VStack(spacing: 6) {
                    Text(msg)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                    if let progress = statusProgress {
                        ProgressView(value: progress).frame(maxWidth: 220)
                    }
                }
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
        .padding(.vertical, 14)
    }

    // MARK: - Subviews

    @ViewBuilder
    private var statusBadge: some View {
        switch recorder.state {
        case .recording:
            Label("REC", systemImage: "circle.fill")
                .foregroundStyle(.red)
                .font(.caption.weight(.bold))
        case .interrupted:
            Label("PAUSED", systemImage: "pause.circle.fill")
                .foregroundStyle(.orange)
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
                    .fill(isRecording ? Color.red : Color.blue)
                    .frame(width: 96, height: 96)
                    .shadow(color: (isRecording ? Color.red : Color.blue).opacity(0.4),
                            radius: 16, y: 4)
                Image(systemName: isRecording ? "stop.fill" : "mic.fill")
                    .font(.system(size: 36, weight: .bold))
                    .foregroundStyle(.white)
            }
        }
        .disabled(!isRecording && processor.isBusy)
        .opacity(!isRecording && processor.isBusy ? 0.5 : 1)
        .accessibilityLabel(isRecording ? "Stop recording" : "Start recording")
    }

    /// The meeting language often changes from one meeting to the next, so
    /// it is one tap away instead of buried in Settings.
    private var languageMenu: some View {
        Menu {
            Picker("Language", selection: $settings.language) {
                ForEach(MeetingLanguage.allCases) { language in
                    Text(language.displayName).tag(language)
                }
            }
        } label: {
            Label(settings.language.displayName, systemImage: "globe")
                .font(.footnote.weight(.medium))
        }
        .disabled(isRecording || processor.isBusy)
    }

    private var statusMessage: String? {
        if isRecording {
            switch transcription.status {
            case .downloadingModel(_, let p):
                return "Downloading speech model in the background… \(Int(p * 100))%"
            case .loadingModel:
                return "Preparing speech model in the background…"
            default:
                return nil
            }
        }
        guard processor.isBusy else { return nil }
        switch transcription.status {
        case .downloadingModel(_, let p):
            return "Downloading speech model… \(Int(p * 100))%"
        case .loadingModel:
            return "Preparing speech model…"
        case .preparingSpeechAssets(let p):
            return p.map { "Installing Apple speech model… \(Int($0 * 100))%" } ?? "Preparing Apple speech model…"
        case .transcribing(let p):
            return p.map { "Transcribing on-device… \(Int($0 * 100))%" } ?? "Transcribing on-device…"
        case .failed(let message):
            return "Transcription failed: \(message)"
        case .idle:
            if case .running(let step, let total, let label) = summarization.status {
                return total > 1 ? "\(label) (\(step)/\(total))" : label
            }
            return "Saving…"
        }
    }

    private var statusProgress: Double? {
        switch transcription.status {
        case .downloadingModel(_, let p): return p
        case .transcribing(let p) where processor.isBusy: return p
        case .preparingSpeechAssets(let p) where processor.isBusy: return p
        default: return nil
        }
    }

    private var isRecording: Bool {
        switch recorder.state {
        case .recording, .interrupted: return true
        default: return false
        }
    }

    // MARK: - Actions

    private func toggle() {
        if isRecording {
            Task { await stop() }
        } else {
            Task { await start() }
        }
    }

    private func start() async {
        errorMessage = nil
        let id = String(UUID().uuidString.prefix(12)).lowercased()
        currentMeetingID = id

        let meeting = Meeting(
            id: id,
            title: defaultTitle(now: Date()),
            createdAt: Date(),
            finishedAt: nil,
            durationSeconds: 0,
            languageCode: nil,
            languageDisplay: nil,
            hasTranscript: false,
            hasSummary: false,
            whisperModel: nil,
            summaryError: nil,
            languageChoice: settings.language
        )
        store.save(meeting)

        guard await recorder.start(writingTo: store.recordingURL(for: id)) else {
            switch recorder.state {
            case .denied:
                errorMessage = "Microphone permission was denied. Enable it in Settings → Notedrop."
            case .failed(let msg):
                errorMessage = msg
            default:
                errorMessage = "Could not start recording."
            }
            store.delete(meeting)
            currentMeetingID = nil
            return
        }

        // Download/load the Whisper model while the meeting runs, so the
        // transcript is ready sooner after Stop.
        if usesWhisper {
            transcription.preloadWhisperModel(settings.whisperModel.rawValue)
        }
    }

    private func stop() async {
        let duration = recorder.stop()
        guard let id = currentMeetingID, var meeting = store.meeting(id: id) else { return }

        _ = await AudioFinalizer.convertToM4A(caf: store.recordingURL(for: id), m4a: store.m4aURL(for: id))
        meeting.durationSeconds = duration
        meeting.finishedAt = Date()
        store.save(meeting)

        await processor.process(meetingID: id)
        if let error = processor.lastError { errorMessage = error }
    }

    // MARK: - Helpers

    private var usesWhisper: Bool {
        guard settings.engine == .appleSpeech else { return true }
        if #available(iOS 26.0, *) { return !AppleSpeechEngine.isAvailable }
        return true
    }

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
}
