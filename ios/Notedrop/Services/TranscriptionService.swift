import Foundation
import Observation
@preconcurrency import WhisperKit

/// Speech-to-text for recorded meetings.
///
/// Two engines:
///   * Whisper via WhisperKit (default) — multilingual, auto language
///     detection, model downloaded once and cached for offline use.
///   * Apple's SpeechTranscriber (iOS 26+) — system model, no app download,
///     but needs a fixed locale.
///
/// The Whisper model can be prepared ahead of time (`prepareWhisperModel`),
/// which the recorder does as soon as a recording starts so the download
/// and load overlap with the meeting instead of happening after it.
@MainActor
@Observable
final class TranscriptionService {
    static let shared = TranscriptionService()

    enum Status: Equatable {
        case idle
        case downloadingModel(name: String, progress: Double)
        case loadingModel(String)
        case preparingSpeechAssets(progress: Double?)
        case transcribing(progress: Double?)
        case failed(String)
    }

    private(set) var status: Status = .idle
    private(set) var loadedModel: String?

    private var pipe: WhisperKit?
    private var prepareTask: Task<WhisperKit, Error>?
    private var preparingModel: String?

    private init() {
        Self.removeLegacyModelCache()
    }

    /// Largest model in our list that WhisperKit considers supported on this device.
    nonisolated static func defaultWhisperModel() -> WhisperModelOption {
        let supported = WhisperKit.recommendedModels().supported
        for option in [WhisperModelOption.largeV3Turbo, .small]
        where supported.contains(where: { $0.hasSuffix(option.rawValue) }) {
            return option
        }
        return .base
    }

    func isModelDownloaded(_ model: WhisperModelOption) -> Bool {
        Self.cachedModelFolder(for: model.rawValue) != nil
    }

    // MARK: - Transcription

    func transcribe(audioURL: URL,
                    language: MeetingLanguage,
                    duration: TimeInterval) async throws -> Transcript {
        let settings = AppSettings.shared
        do {
            if settings.engine == .appleSpeech, #available(iOS 26.0, *), AppleSpeechEngine.isAvailable {
                do {
                    let result = try await transcribeWithAppleSpeech(audioURL: audioURL, language: language)
                    status = .idle
                    return result
                } catch AppleSpeechEngine.EngineError.unsupportedLocale {
                    // Fall through to Whisper, which covers far more languages.
                }
            }
            let result = try await transcribeWithWhisper(audioURL: audioURL,
                                                         language: language,
                                                         model: settings.whisperModel.rawValue,
                                                         duration: duration)
            status = .idle
            return result
        } catch {
            status = .failed(error.localizedDescription)
            throw error
        }
    }

    @available(iOS 26.0, *)
    private func transcribeWithAppleSpeech(audioURL: URL, language: MeetingLanguage) async throws -> Transcript {
        status = .preparingSpeechAssets(progress: nil)
        let result = try await AppleSpeechEngine.transcribe(
            audioURL: audioURL,
            locale: language.speechLocale,
            onAssetProgress: { [weak self] p in
                Task { @MainActor in self?.status = .preparingSpeechAssets(progress: p) }
            },
            onStart: { [weak self] in
                Task { @MainActor in self?.status = .transcribing(progress: nil) }
            }
        )
        return Transcript(segments: TranscriptCleaner.clean(result.segments),
                          detectedLanguage: result.languageCode,
                          engineLabel: "Apple Speech (\(result.localeIdentifier))")
    }

    private func transcribeWithWhisper(audioURL: URL,
                                       language: MeetingLanguage,
                                       model: String,
                                       duration: TimeInterval) async throws -> Transcript {
        let pipe = try await prepareWhisperModel(model)
        status = .transcribing(progress: 0)

        // Detect once up front and lock the language for the whole meeting,
        // so a noisy window can't flip the transcript into another language.
        var languageCode = language.whisperCode
        if languageCode == nil {
            languageCode = await detectLanguage(pipe: pipe, audioPath: audioURL.path, duration: duration)
        }

        pipe.segmentDiscoveryCallback = { [weak self] segments in
            guard duration > 0, let end = segments.map(\.end).max() else { return }
            let fraction = min(0.99, Double(end) / duration)
            Task { @MainActor in
                guard let self, case .transcribing(let current) = self.status else { return }
                if fraction > (current ?? 0) { self.status = .transcribing(progress: fraction) }
            }
        }
        defer { pipe.segmentDiscoveryCallback = nil }

        let options = DecodingOptions(
            verbose: false,
            task: .transcribe,
            language: languageCode,
            temperature: 0.0,
            temperatureFallbackCount: 3,
            sampleLength: 224,
            usePrefillPrompt: true,
            detectLanguage: languageCode == nil,
            skipSpecialTokens: true,
            withoutTimestamps: false,
            wordTimestamps: false,
            chunkingStrategy: .vad          // split at silences, decode windows in parallel
        )
        // Stream the file from disk instead of decoding hours of audio into RAM.
        let audioOptions = AudioInputOptions(audioLoadingMode: .incremental)

        let results = try await pipe.transcribe(audioPath: audioURL.path,
                                                audioInputOptions: audioOptions,
                                                decodeOptions: options)

        let segments = results
            .flatMap(\.segments)
            .sorted { $0.start < $1.start }
            .map { TranscriptSegment(start: Double($0.start), end: Double($0.end), text: $0.text) }

        return Transcript(segments: TranscriptCleaner.clean(segments),
                          detectedLanguage: languageCode ?? results.first?.language,
                          engineLabel: "Whisper \(model)")
    }

    /// Majority vote over up to three 30 s windows spread across the recording.
    /// Meetings often open with silence or small talk; one window isn't enough.
    private func detectLanguage(pipe: WhisperKit, audioPath: String, duration: TimeInterval) async -> String? {
        let starts: [Double] = duration > 120 ? [0, duration * 0.35, duration * 0.7] : [0]
        var votes: [String: Int] = [:]
        var order: [String] = []
        for start in starts {
            let end = duration > 0 ? min(start + 30, duration) : start + 30
            guard let buffer = try? AudioProcessor.loadAudio(fromPath: audioPath, startTime: start, endTime: end) else {
                continue
            }
            let samples = AudioProcessor.convertBufferToArray(buffer: buffer)
            guard !samples.isEmpty, let result = try? await pipe.detectLangauge(audioArray: samples) else { continue }
            if votes[result.language] == nil { order.append(result.language) }
            votes[result.language, default: 0] += 1
        }
        return order.max { (votes[$0] ?? 0) < (votes[$1] ?? 0) }
    }

    // MARK: - Model lifecycle

    /// Starts preparing the model in the background; progress shows up in `status`.
    func preloadWhisperModel(_ model: String) {
        Task { _ = try? await prepareWhisperModel(model) }
    }

    /// Downloads (once) and loads the Whisper model. Safe to call repeatedly
    /// and concurrently; callers share one in-flight preparation.
    @discardableResult
    func prepareWhisperModel(_ model: String) async throws -> WhisperKit {
        if let pipe, loadedModel == model { return pipe }
        if let prepareTask, preparingModel == model { return try await prepareTask.value }

        let task = Task { try await self.loadWhisper(model: model) }
        prepareTask = task
        preparingModel = model
        defer {
            if preparingModel == model {
                prepareTask = nil
                preparingModel = nil
            }
        }
        do {
            let newPipe = try await task.value
            pipe = newPipe
            loadedModel = model
            if case .loadingModel = status { status = .idle }
            return newPipe
        } catch {
            status = .failed(error.localizedDescription)
            throw error
        }
    }

    private func loadWhisper(model: String) async throws -> WhisperKit {
        // Release the previous model before loading another one.
        pipe = nil
        loadedModel = nil

        let folder: URL
        if let cached = Self.cachedModelFolder(for: model) {
            folder = cached
        } else {
            status = .downloadingModel(name: model, progress: 0)
            folder = try await WhisperKit.download(
                variant: model,
                downloadBase: Self.modelsDirectory,
                progressCallback: { [weak self] progress in
                    let fraction = progress.fractionCompleted
                    Task { @MainActor in
                        self?.status = .downloadingModel(name: model, progress: fraction)
                    }
                }
            )
            Self.rememberModelFolder(folder, for: model)
        }

        status = .loadingModel(model)
        let config = WhisperKitConfig(
            model: model,
            downloadBase: Self.modelsDirectory,
            modelFolder: folder.path,
            tokenizerFolder: Self.modelsDirectory,
            computeOptions: ModelComputeOptions(
                audioEncoderCompute: .cpuAndNeuralEngine,
                textDecoderCompute: .cpuAndNeuralEngine
            ),
            verbose: false,
            logLevel: .error,
            prewarm: true,
            load: true,
            download: false
        )
        return try await WhisperKit(config)
    }

    // MARK: - Model cache

    /// Application Support (not Documents) so the ~600 MB model doesn't show
    /// up in the Files app or the user's iCloud Drive, and is excluded from
    /// device backups.
    private static let modelsDirectory: URL = {
        let fm = FileManager.default
        var dir = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("WhisperModels", isDirectory: true)
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? dir.setResourceValues(values)
        return dir
    }()

    /// Stored relative to `modelsDirectory`: the app container path changes
    /// between installs and updates.
    private static func rememberModelFolder(_ folder: URL, for model: String) {
        let base = modelsDirectory.standardizedFileURL.path
        let path = folder.standardizedFileURL.path
        guard path.hasPrefix(base) else { return }
        let relative = String(path.dropFirst(base.count)).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        UserDefaults.standard.set(relative, forKey: "whisper.modelFolder.\(model)")
    }

    private static func cachedModelFolder(for model: String) -> URL? {
        guard let relative = UserDefaults.standard.string(forKey: "whisper.modelFolder.\(model)") else { return nil }
        let folder = modelsDirectory.appendingPathComponent(relative, isDirectory: true)
        let fm = FileManager.default
        let required = ["AudioEncoder.mlmodelc", "TextDecoder.mlmodelc", "MelSpectrogram.mlmodelc"]
        guard required.allSatisfy({ fm.fileExists(atPath: folder.appendingPathComponent($0).path) }) else {
            return nil
        }
        return folder
    }

    /// Version 0.1 let WhisperKit download into Documents/huggingface, which
    /// is visible in the Files app. It is re-downloaded into the new location.
    private static func removeLegacyModelCache() {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let legacy = docs.appendingPathComponent("huggingface", isDirectory: true)
        if FileManager.default.fileExists(atPath: legacy.path) {
            try? FileManager.default.removeItem(at: legacy)
        }
    }
}

struct Transcript {
    let segments: [TranscriptSegment]
    let detectedLanguage: String?
    let engineLabel: String

    /// Single string for the summarizer.
    var text: String { segments.map(\.text).joined(separator: " ") }
    /// One line per segment for transcript.txt.
    var fileText: String { segments.map(\.text).joined(separator: "\n") }
}

struct TranscriptSegment: Hashable, Codable {
    let start: Double
    let end: Double
    let text: String
}

/// Removes typical Whisper artefacts before anything is saved or summarized.
enum TranscriptCleaner {
    /// Phrases Whisper emits on silence/music because they are common in its
    /// subtitle training data. Only dropped when the segment is short.
    private static let hallucinationMarkers = [
        "amara.org", "untertitel im auftrag", "untertitelung", "untertitel von",
        "vielen dank fürs zuschauen", "danke fürs zuschauen",
        "thanks for watching", "thank you for watching", "please subscribe",
        "sous-titres réalisés", "sous-titrage", "ondertiteld door", "ondertiteling",
        "sottotitoli creati", "subtítulos realizados",
    ]

    static func clean(_ segments: [TranscriptSegment]) -> [TranscriptSegment] {
        var out: [TranscriptSegment] = []
        var lastText = ""
        for segment in segments {
            let text = segment.text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
            guard !text.isEmpty, !isNonSpeechTag(text), !isHallucination(text) else { continue }
            if text.caseInsensitiveCompare(lastText) == .orderedSame { continue }
            out.append(TranscriptSegment(start: segment.start, end: segment.end, text: text))
            lastText = text
        }
        return out
    }

    /// "[Music]", "(applause)", "*Musik*", "[BLANK_AUDIO]" …
    private static func isNonSpeechTag(_ text: String) -> Bool {
        let pairs: [(Character, Character)] = [("[", "]"), ("(", ")"), ("*", "*"), ("♪", "♪")]
        guard let first = text.first, let last = text.last else { return true }
        return pairs.contains { $0.0 == first && $0.1 == last }
    }

    private static func isHallucination(_ text: String) -> Bool {
        let lower = text.lowercased()
        let wordCount = lower.split(separator: " ").count
        return wordCount <= 12 && hallucinationMarkers.contains { lower.contains($0) }
    }
}
