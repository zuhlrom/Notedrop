import Foundation
import WhisperKit
import Observation

/// Thin wrapper around WhisperKit so the rest of the app doesn't have to
/// worry about model lifecycle, downloads or progress reporting.
///
/// The model is loaded lazily on first use and reused for the lifetime of
/// the app. Default model is `base` for a good speed/quality/disk-size
/// trade-off (multilingual, ~150 MB on device).
@Observable
final class TranscriptionService {
    static let shared = TranscriptionService()

    enum Status: Equatable {
        case idle
        case loadingModel(String)
        case downloadingModel(progress: Double)
        case transcribing
        case done
        case failed(String)
    }

    private(set) var status: Status = .idle
    var modelName: String = "base"      // change to "small", "medium" or
                                        // "large-v3-v20240930_626MB" for
                                        // higher Swiss-German quality.

    private var pipe: WhisperKit?
    private let loadLock = NSLock()

    func transcribe(audioURL: URL,
                    languageCode: String? = nil) async throws -> TranscriptionResult {
        try await ensurePipeReady()

        guard let pipe else {
            throw TranscriptionError.modelUnavailable
        }

        await MainActor.run { status = .transcribing }

        let options = DecodingOptions(
            verbose: false,
            task: .transcribe,
            language: languageCode,             // nil → auto-detect
            temperature: 0.0,
            sampleLength: 224,
            usePrefillPrompt: true,
            skipSpecialTokens: true,
            withoutTimestamps: false,
            wordTimestamps: false
        )

        let results = try await pipe.transcribe(audioPath: audioURL.path,
                                                decodeOptions: options)

        // WhisperKit returns an array (one entry per chunk). Flatten.
        let segments = results.flatMap { $0.segments }
        let text = results.map { $0.text }.joined(separator: " ")
        let detected = results.first?.language

        await MainActor.run { status = .done }

        return TranscriptionResult(
            text: text.trimmingCharacters(in: .whitespacesAndNewlines),
            segments: segments.map { Segment(start: Double($0.start),
                                             end: Double($0.end),
                                             text: $0.text.trimmingCharacters(in: .whitespacesAndNewlines)) },
            detectedLanguage: detected
        )
    }

    // MARK: - Pipe lifecycle

    private func ensurePipeReady() async throws {
        loadLock.lock()
        let needsLoad = (pipe == nil)
        loadLock.unlock()
        guard needsLoad else { return }

        await MainActor.run { status = .loadingModel(modelName) }

        do {
            let config = WhisperKitConfig(
                model: modelName,
                computeOptions: ModelComputeOptions(
                    audioEncoderCompute: .cpuAndNeuralEngine,
                    textDecoderCompute: .cpuAndNeuralEngine
                ),
                verbose: false,
                logLevel: .error,
                prewarm: true,
                load: true,
                download: true
            )
            let pipe = try await WhisperKit(config)
            self.pipe = pipe
        } catch {
            await MainActor.run { status = .failed(error.localizedDescription) }
            throw error
        }
    }
}

enum TranscriptionError: LocalizedError {
    case modelUnavailable
    var errorDescription: String? {
        switch self {
        case .modelUnavailable: return "Whisper model is not available."
        }
    }
}

struct TranscriptionResult {
    let text: String
    let segments: [Segment]
    let detectedLanguage: String?
}

struct Segment: Hashable, Codable {
    let start: Double
    let end: Double
    let text: String
}
