import SwiftUI

struct SettingsView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var settings = AppSettings.shared
    @State private var transcription = TranscriptionService.shared
    @State private var store = MeetingStore.shared

    var body: some View {
        NavigationStack {
            Form {
                engineSection
                if settings.engine == .whisper { modelSection }
                languageSection
                briefSection
                storageSection
            }
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }

    // MARK: - Sections

    private var engineSection: some View {
        Section {
            Picker("Engine", selection: $settings.engine) {
                ForEach(TranscriptionEngine.allCases) { engine in
                    Text(engine.title).tag(engine)
                }
            }
            .pickerStyle(.inline)
            .labelsHidden()
        } header: {
            Text("Transcription")
        } footer: {
            VStack(alignment: .leading, spacing: 6) {
                Text(settings.engine.detail)
                if settings.engine == .appleSpeech && !appleSpeechAvailable {
                    Text("Apple Speech isn't available on this device or iOS version — Whisper will be used instead.")
                        .foregroundStyle(.orange)
                }
            }
        }
    }

    private var modelSection: some View {
        Section {
            Picker("Model", selection: $settings.whisperModel) {
                ForEach(WhisperModelOption.allCases) { option in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(option.title)
                        Text(option.detail).font(.caption).foregroundStyle(.secondary)
                    }
                    .tag(option)
                }
            }
            .pickerStyle(.inline)
            .labelsHidden()

            modelDownloadRow
        } header: {
            Text("Whisper model")
        } footer: {
            Text("The model downloads once (Wi-Fi recommended) and then works offline. If it isn't downloaded yet, the download starts automatically when you begin recording.")
        }
    }

    @ViewBuilder
    private var modelDownloadRow: some View {
        let model = settings.whisperModel
        switch transcription.status {
        case .downloadingModel(let name, let progress) where name == model.rawValue:
            VStack(alignment: .leading, spacing: 6) {
                Text("Downloading \(model.title)… \(Int(progress * 100))%")
                ProgressView(value: progress)
            }
        case .loadingModel(let name) where name == model.rawValue:
            HStack {
                ProgressView()
                Text("Preparing \(model.title)…")
            }
        default:
            if transcription.loadedModel == model.rawValue || transcription.isModelDownloaded(model) {
                Label("Downloaded", systemImage: "checkmark.circle.fill")
                    .foregroundStyle(.green)
            } else {
                Button {
                    transcription.preloadWhisperModel(model.rawValue)
                } label: {
                    Label("Download now", systemImage: "arrow.down.circle")
                }
                if case .failed(let message) = transcription.status {
                    Text(message).font(.caption).foregroundStyle(.red)
                }
            }
        }
    }

    private var languageSection: some View {
        Section {
            Picker("Meeting language", selection: $settings.language) {
                ForEach(MeetingLanguage.allCases) { language in
                    Text(language.displayName).tag(language)
                }
            }
        } header: {
            Text("Language")
        } footer: {
            if let note = settings.language.note { Text(note) }
        }
    }

    private var briefSection: some View {
        let status = SummarizationService.aiStatusMessage()
        return Section {
            Toggle("Write brief with Apple Intelligence", isOn: $settings.useAISummary)
                .disabled(!status.available)
        } header: {
            Text("Meeting brief")
        } footer: {
            Text(status.message + " The brief lists content, decisions, action items with owners, next steps and open questions.")
        }
    }

    private var storageSection: some View {
        Section("Storage") {
            Label(store.isUsingiCloud ? "Meetings are saved to iCloud Drive → Notedrop"
                                      : "Meetings are saved on this device (Files → On My iPhone → Notedrop)",
                  systemImage: store.isUsingiCloud ? "icloud" : "internaldrive")
                .font(.callout)
            LabeledContent("Version", value: appVersion)
        }
    }

    // MARK: - Helpers

    private var appleSpeechAvailable: Bool {
        if #available(iOS 26.0, *) { return AppleSpeechEngine.isAvailable }
        return false
    }

    private var appVersion: String {
        let info = Bundle.main.infoDictionary
        let version = info?["CFBundleShortVersionString"] as? String ?? "?"
        let build = info?["CFBundleVersion"] as? String ?? "?"
        return "\(version) (\(build))"
    }
}
