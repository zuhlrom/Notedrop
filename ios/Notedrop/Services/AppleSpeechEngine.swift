import AVFoundation
import Foundation
import Speech

/// File transcription with Apple's on-device SpeechAnalyzer (iOS 26+).
///
/// The model is a system asset shared between apps: it adds nothing to the
/// app download, is updated by the OS and runs outside the app's memory.
/// It needs an explicit locale — there is no language auto-detection.
@available(iOS 26.0, *)
enum AppleSpeechEngine {
    enum EngineError: LocalizedError {
        case unsupportedLocale(String)
        case unavailable

        var errorDescription: String? {
            switch self {
            case .unsupportedLocale(let id): return "Apple Speech does not support \(id)."
            case .unavailable:               return "Apple Speech is not available on this device."
            }
        }
    }

    struct Result {
        let segments: [TranscriptSegment]
        let languageCode: String?
        let localeIdentifier: String
    }

    static var isAvailable: Bool { SpeechTranscriber.isAvailable }

    static func transcribe(audioURL: URL,
                           locale requested: Locale,
                           onAssetProgress: @escaping @Sendable (Double) -> Void,
                           onStart: @escaping @Sendable () -> Void) async throws -> Result {
        guard isAvailable else { throw EngineError.unavailable }
        guard let locale = await SpeechTranscriber.supportedLocale(equivalentTo: requested) else {
            throw EngineError.unsupportedLocale(requested.identifier)
        }

        let transcriber = SpeechTranscriber(locale: locale, preset: .transcription)

        if let request = try await AssetInventory.assetInstallationRequest(supporting: [transcriber]) {
            let observation = request.progress.observe(\.fractionCompleted, options: [.initial, .new]) { progress, _ in
                onAssetProgress(progress.fractionCompleted)
            }
            defer { observation.invalidate() }
            try await request.downloadAndInstall()
        }

        onStart()

        let collector = Task { () throws -> [TranscriptSegment] in
            var segments: [TranscriptSegment] = []
            for try await result in transcriber.results where result.isFinal {
                let text = String(result.text.characters).trimmingCharacters(in: .whitespacesAndNewlines)
                guard !text.isEmpty else { continue }
                segments.append(TranscriptSegment(start: result.range.start.seconds,
                                                  end: result.range.end.seconds,
                                                  text: text))
            }
            return segments
        }

        let file = try AVAudioFile(forReading: audioURL)
        let analyzer = SpeechAnalyzer(modules: [transcriber])
        do {
            if let lastSample = try await analyzer.analyzeSequence(from: file) {
                try await analyzer.finalizeAndFinish(through: lastSample)
            } else {
                await analyzer.cancelAndFinishNow()
            }
        } catch {
            collector.cancel()
            throw error
        }

        return Result(segments: try await collector.value,
                      languageCode: locale.language.languageCode?.identifier,
                      localeIdentifier: locale.identifier)
    }
}
