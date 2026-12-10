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
///     summary.md      – meeting brief
///
/// New fields must stay optional so meta.json files written by older
/// versions keep decoding.
struct Meeting: Identifiable, Codable, Hashable {
    var id: String
    var title: String
    var createdAt: Date
    var finishedAt: Date?
    var durationSeconds: Double
    var languageCode: String?           // e.g. "de", "en" — detected or chosen
    var languageDisplay: String?        // human label
    var hasTranscript: Bool
    var hasSummary: Bool
    var whisperModel: String?           // engine/model that produced the transcript
    var summaryError: String?
    var languageChoice: MeetingLanguage?
    var summaryEngine: String?          // "Apple Intelligence" or "Quick brief"
    var transcriptionError: String?
}
