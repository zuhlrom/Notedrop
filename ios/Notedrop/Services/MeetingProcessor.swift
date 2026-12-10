import Foundation
import Observation
import UIKit

/// Turns a recorded meeting into transcript + brief and persists each step.
/// Used after a recording stops and for "Transcribe again" / "Regenerate
/// brief" on existing meetings. One meeting is processed at a time.
@MainActor
@Observable
final class MeetingProcessor {
    static let shared = MeetingProcessor()

    private(set) var activeMeetingID: String?
    private(set) var lastError: String?

    var isBusy: Bool { activeMeetingID != nil }

    /// - Parameter transcribe: false re-uses the saved transcript and only regenerates the brief.
    func process(meetingID: String, transcribe: Bool = true) async {
        let store = MeetingStore.shared
        guard activeMeetingID == nil, var meeting = store.meeting(id: meetingID) else { return }

        activeMeetingID = meetingID
        lastError = nil
        // Long transcriptions need the app in the foreground: iOS restricts
        // Neural Engine work and Apple Intelligence requests in the background.
        UIApplication.shared.isIdleTimerDisabled = true
        defer {
            activeMeetingID = nil
            UIApplication.shared.isIdleTimerDisabled = false
        }

        let choice = meeting.languageChoice ?? AppSettings.shared.language
        var transcriptText: String

        if transcribe || !meeting.hasTranscript {
            let audio = store.audioURL(for: meetingID)
            guard await store.ensureDownloaded(audio) else {
                fail(&meeting, transcription: "The recording isn't available on this device yet (iCloud download pending).")
                return
            }
            if meeting.durationSeconds <= 0 {
                meeting.durationSeconds = AudioFinalizer.duration(of: audio)
            }
            do {
                let transcript = try await TranscriptionService.shared.transcribe(
                    audioURL: audio,
                    language: choice,
                    duration: meeting.durationSeconds
                )
                try transcript.fileText.write(to: store.transcriptURL(for: meetingID), atomically: true, encoding: .utf8)
                meeting.hasTranscript = true
                meeting.transcriptionError = nil
                meeting.whisperModel = transcript.engineLabel
                meeting.languageCode = transcript.detectedLanguage
                meeting.languageDisplay = Self.languageName(choice: choice, code: transcript.detectedLanguage)
                store.save(meeting)
                transcriptText = transcript.text
            } catch {
                fail(&meeting, transcription: "Transcription failed: \(error.localizedDescription)")
                return
            }
        } else {
            transcriptText = store.transcript(for: meeting)
        }

        guard !transcriptText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            try? FileManager.default.removeItem(at: store.summaryURL(for: meetingID))
            meeting.hasSummary = false
            meeting.summaryError = "No speech was detected in this recording."
            store.save(meeting)
            lastError = meeting.summaryError
            return
        }

        let language = BriefLanguage.resolve(choice: choice, detectedCode: meeting.languageCode)
        let output = await SummarizationService.shared.summarize(transcript: transcriptText, language: language)
        do {
            try output.markdown.write(to: store.summaryURL(for: meetingID), atomically: true, encoding: .utf8)
            meeting.hasSummary = true
            meeting.summaryEngine = output.engine
            meeting.summaryError = output.fallbackReason
            if let title = output.title, !title.isEmpty { meeting.title = title }
        } catch {
            meeting.summaryError = error.localizedDescription
            lastError = error.localizedDescription
        }
        store.save(meeting)
    }

    private func fail(_ meeting: inout Meeting, transcription message: String) {
        meeting.transcriptionError = message
        MeetingStore.shared.save(meeting)
        lastError = message
    }

    static func languageName(choice: MeetingLanguage, code: String?) -> String? {
        if choice != .auto { return choice.displayName }
        guard let code else { return nil }
        return Locale.current.localizedString(forLanguageCode: code)?.capitalized ?? code.uppercased()
    }
}
