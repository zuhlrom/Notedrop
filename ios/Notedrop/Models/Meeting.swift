import Foundation

/// Persistent record of a single meeting on disk.
///
/// Each meeting lives in its own folder under the app's Documents/ (or
/// the iCloud container if the user has iCloud Drive enabled):
///
///   <root>/<id>/
///     meta.json       – this struct
///     audio.m4a       – original recording
///     transcript.txt  – plain text transcript (one line per segment)
///     summary.md      – LLM brief (Phase 2; absent on Phase 1)
///
struct Meeting: Identifiable, Codable, Hashable {
    var id: String
    var title: String
    var createdAt: Date
    var finishedAt: Date?
    var durationSeconds: Double
    var languageCode: String?           // e.g. "de", "en" — auto-detected
    var languageDisplay: String?        // human label
    var hasTranscript: Bool
    var hasSummary: Bool
    var whisperModel: String?
    var summaryError: String?
}
