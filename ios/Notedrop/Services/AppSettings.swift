import Foundation
import Observation

enum TranscriptionEngine: String, CaseIterable, Identifiable {
    case whisper
    case appleSpeech

    var id: String { rawValue }

    var title: String {
        switch self {
        case .whisper:     return "Whisper (WhisperKit)"
        case .appleSpeech: return "Apple Speech"
        }
    }

    var detail: String {
        switch self {
        case .whisper:
            return "Best accuracy for Swiss German and mixed-language meetings. Detects the language automatically. One-time model download."
        case .appleSpeech:
            return "iOS 26+. No app download, very fast, runs outside the app's memory. Needs a fixed language — pick one below."
        }
    }
}

enum WhisperModelOption: String, CaseIterable, Identifiable {
    case largeV3Turbo = "large-v3-v20240930_626MB"
    case small = "small"
    case base = "base"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .largeV3Turbo: return "Large v3 Turbo"
        case .small:        return "Small"
        case .base:         return "Base"
        }
    }

    var detail: String {
        switch self {
        case .largeV3Turbo: return "626 MB · best multilingual accuracy (recommended)"
        case .small:        return "480 MB · good for clear speech"
        case .base:         return "150 MB · fastest, lowest accuracy"
        }
    }
}

/// User preferences, persisted in UserDefaults.
@Observable
final class AppSettings {
    static let shared = AppSettings()

    private let defaults = UserDefaults.standard

    var engine: TranscriptionEngine {
        didSet { defaults.set(engine.rawValue, forKey: Keys.engine) }
    }
    var whisperModel: WhisperModelOption {
        didSet { defaults.set(whisperModel.rawValue, forKey: Keys.whisperModel) }
    }
    var language: MeetingLanguage {
        didSet { defaults.set(language.rawValue, forKey: Keys.language) }
    }
    /// Use Apple Intelligence for the brief when the device supports it.
    var useAISummary: Bool {
        didSet { defaults.set(useAISummary, forKey: Keys.useAISummary) }
    }

    private init() {
        engine = defaults.string(forKey: Keys.engine).flatMap(TranscriptionEngine.init) ?? .whisper
        whisperModel = defaults.string(forKey: Keys.whisperModel).flatMap(WhisperModelOption.init)
            ?? TranscriptionService.defaultWhisperModel()
        language = defaults.string(forKey: Keys.language).flatMap(MeetingLanguage.init) ?? .auto
        useAISummary = defaults.object(forKey: Keys.useAISummary) as? Bool ?? true
    }

    private enum Keys {
        static let engine = "settings.engine"
        static let whisperModel = "settings.whisperModel"
        static let language = "settings.language"
        static let useAISummary = "settings.useAISummary"
    }
}
