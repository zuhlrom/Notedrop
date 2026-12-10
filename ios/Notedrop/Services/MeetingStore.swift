import Foundation
import Observation

/// Single source of truth for the meeting library.
///
/// Storage location is decided once on launch:
///   * if the user has the app's iCloud container available, we use it
///     (so meetings sync to all their devices and show up in Files →
///     iCloud Drive → Notedrop);
///   * otherwise we fall back to the local Documents folder, which is
///     still surfaced in Files via UIFileSharingEnabled.
@Observable
final class MeetingStore {
    static let shared = MeetingStore()

    private(set) var meetings: [Meeting] = []
    let rootURL: URL
    let isUsingiCloud: Bool

    private init() {
        let fm = FileManager.default
        if let cloud = fm.url(forUbiquityContainerIdentifier: nil)?
            .appendingPathComponent("Documents", isDirectory: true) {
            try? fm.createDirectory(at: cloud, withIntermediateDirectories: true)
            self.rootURL = cloud
            self.isUsingiCloud = true
        } else {
            let docs = fm.urls(for: .documentDirectory, in: .userDomainMask)[0]
            self.rootURL = docs
            self.isUsingiCloud = false
        }
        reload()
    }

    // MARK: - Folder helpers

    func folder(for id: String) -> URL {
        rootURL.appendingPathComponent(id, isDirectory: true)
    }

    /// Final audio file. Falls back to the in-progress CAF if conversion
    /// hasn't happened (yet).
    func audioURL(for id: String) -> URL {
        let m4a = folder(for: id).appendingPathComponent("audio.m4a")
        let caf = recordingURL(for: id)
        if !FileManager.default.fileExists(atPath: m4a.path), FileManager.default.fileExists(atPath: caf.path) {
            return caf
        }
        return m4a
    }
    func m4aURL(for id: String) -> URL { folder(for: id).appendingPathComponent("audio.m4a") }
    /// Where the recorder writes while a meeting is in progress.
    func recordingURL(for id: String) -> URL { folder(for: id).appendingPathComponent("audio.caf") }
    func transcriptURL(for id: String) -> URL { folder(for: id).appendingPathComponent("transcript.txt") }
    func summaryURL(for id: String) -> URL { folder(for: id).appendingPathComponent("summary.md") }
    func metaURL(for id: String) -> URL { folder(for: id).appendingPathComponent("meta.json") }

    // MARK: - CRUD

    func meeting(id: String) -> Meeting? {
        meetings.first { $0.id == id }
    }

    func reload() {
        let fm = FileManager.default
        guard let entries = try? fm.contentsOfDirectory(at: rootURL,
                                                        includingPropertiesForKeys: [.isDirectoryKey],
                                                        options: [.skipsHiddenFiles]) else {
            meetings = []
            return
        }
        var list: [Meeting] = []
        for entry in entries {
            let meta = entry.appendingPathComponent("meta.json")
            guard fm.fileExists(atPath: meta.path),
                  let data = try? Data(contentsOf: meta),
                  let m = try? JSONDecoder.iso.decode(Meeting.self, from: data)
            else { continue }
            list.append(m)
        }
        meetings = list.sorted { ($0.finishedAt ?? $0.createdAt) > ($1.finishedAt ?? $1.createdAt) }
    }

    func save(_ meeting: Meeting) {
        let folder = folder(for: meeting.id)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        do {
            let data = try JSONEncoder.iso.encode(meeting)
            try data.write(to: metaURL(for: meeting.id), options: .atomic)
        } catch {
            print("MeetingStore: save failed for \(meeting.id): \(error)")
        }
        if let idx = meetings.firstIndex(where: { $0.id == meeting.id }) {
            meetings[idx] = meeting
        } else {
            meetings.insert(meeting, at: 0)
        }
        meetings.sort { ($0.finishedAt ?? $0.createdAt) > ($1.finishedAt ?? $1.createdAt) }
    }

    func delete(_ meeting: Meeting) {
        try? FileManager.default.removeItem(at: folder(for: meeting.id))
        meetings.removeAll { $0.id == meeting.id }
    }

    // MARK: - Recovery

    /// Meetings whose recording never finished because the app was killed
    /// (crash, memory pressure, force-quit). The CAF audio is still readable:
    /// finalize it so the meeting can be transcribed.
    func recoverInterruptedRecordings(except activeID: String?) async {
        for var meeting in meetings where meeting.finishedAt == nil && meeting.id != activeID {
            let caf = recordingURL(for: meeting.id)
            guard FileManager.default.fileExists(atPath: caf.path) else {
                if FileManager.default.fileExists(atPath: m4aURL(for: meeting.id).path) {
                    // Interrupted under version 0.1 (M4A recording); keep it, it may be partly readable.
                    meeting.finishedAt = meeting.createdAt
                    meeting.transcriptionError = "Recording was interrupted."
                    save(meeting)
                } else {
                    delete(meeting)     // nothing was captured
                }
                continue
            }
            let duration = AudioFinalizer.duration(of: caf)
            let modified = (try? caf.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
            _ = await AudioFinalizer.convertToM4A(caf: caf, m4a: m4aURL(for: meeting.id))
            meeting.durationSeconds = duration
            meeting.finishedAt = modified ?? Date()
            meeting.transcriptionError = "Recording was interrupted. Tap Transcribe to process what was captured."
            save(meeting)
        }
    }

    // MARK: - Convenience accessors

    func transcript(for meeting: Meeting) -> String {
        (try? String(contentsOf: transcriptURL(for: meeting.id), encoding: .utf8)) ?? ""
    }

    func summary(for meeting: Meeting) -> String {
        (try? String(contentsOf: summaryURL(for: meeting.id), encoding: .utf8)) ?? ""
    }

    /// iCloud may have evicted the local copy of an older recording.
    /// Requests the download and waits (up to `timeout`) for it to arrive.
    func ensureDownloaded(_ url: URL, timeout: TimeInterval = 120) async -> Bool {
        guard isUsingiCloud else { return FileManager.default.fileExists(atPath: url.path) }
        let key = URLResourceKey.ubiquitousItemDownloadingStatusKey
        func isCurrent() -> Bool {
            var u = url
            u.removeAllCachedResourceValues()
            let status = (try? u.resourceValues(forKeys: [key]))?.ubiquitousItemDownloadingStatus
            return status == nil ? FileManager.default.fileExists(atPath: url.path) : status == .current
        }
        if isCurrent() { return true }
        try? FileManager.default.startDownloadingUbiquitousItem(at: url)
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            try? await Task.sleep(nanoseconds: 500_000_000)
            if isCurrent() { return true }
        }
        return false
    }
}

// Codable date handling consistent with the Mac/web companion app.
extension JSONEncoder {
    static let iso: JSONEncoder = {
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        e.dateEncodingStrategy = .iso8601
        return e
    }()
}
extension JSONDecoder {
    static let iso: JSONDecoder = {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }()
}
