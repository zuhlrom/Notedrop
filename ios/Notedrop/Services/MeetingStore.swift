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
        let f = rootURL.appendingPathComponent(id, isDirectory: true)
        try? FileManager.default.createDirectory(at: f, withIntermediateDirectories: true)
        return f
    }

    func audioURL(for id: String) -> URL { folder(for: id).appendingPathComponent("audio.m4a") }
    func transcriptURL(for id: String) -> URL { folder(for: id).appendingPathComponent("transcript.txt") }
    func summaryURL(for id: String) -> URL { folder(for: id).appendingPathComponent("summary.md") }
    func metaURL(for id: String) -> URL { folder(for: id).appendingPathComponent("meta.json") }

    // MARK: - CRUD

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
        let url = metaURL(for: meeting.id)
        do {
            let data = try JSONEncoder.iso.encode(meeting)
            try data.write(to: url, options: .atomic)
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
        let folder = folder(for: meeting.id)
        try? FileManager.default.removeItem(at: folder)
        meetings.removeAll { $0.id == meeting.id }
    }

    // MARK: - Convenience accessors

    func transcript(for meeting: Meeting) -> String {
        (try? String(contentsOf: transcriptURL(for: meeting.id), encoding: .utf8)) ?? ""
    }

    func summary(for meeting: Meeting) -> String {
        (try? String(contentsOf: summaryURL(for: meeting.id), encoding: .utf8)) ?? ""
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
