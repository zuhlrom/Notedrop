import Foundation
import Observation

/// On-device summarization.
///
/// Produces a "Quick brief" from the transcript using a deterministic
/// extractive algorithm: opening sentences for the recap, an
/// action-marker scan for action items, and closing sentences for next
/// steps. Runs in milliseconds, fully offline, and never sends text
/// anywhere.
///
/// (A larger generative summarisation pipeline can be plugged into
/// `summarize(...)` later by swapping the body of that method.)
@Observable
final class SummarizationService {
    static let shared = SummarizationService()

    enum Status: Equatable {
        case idle
        case running(step: Int, total: Int, label: String)
        case done
        case failed(String)
    }

    private(set) var status: Status = .idle

    /// Returns the markdown brief (same structure as the Mac app).
    func summarize(transcript: String,
                   languageCode: String?) async -> String {
        await MainActor.run { status = .running(step: 0, total: 1, label: "Composing brief") }
        let brief = ExtractiveBrief.make(from: transcript, languageCode: languageCode)
        await MainActor.run { status = .done }
        return brief
    }
}

/// Rule-based extractive summariser. Fast, deterministic, on-device.
enum ExtractiveBrief {
    static func make(from transcript: String, languageCode: String?) -> String {
        let isGerman = (languageCode?.hasPrefix("de") ?? false)
        let h = isGerman ? GermanHeadings() : EnglishHeadings()

        // Sentence split (very rough).
        let sentences = transcript
            .replacingOccurrences(of: "\n", with: " ")
            .split(whereSeparator: { ".!?".contains($0) })
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }

        let totalWords = transcript.split(separator: " ").count
        let firstFew = sentences.prefix(4)
        let lastFew = Array(sentences.suffix(2))

        // Crude action-item detection: sentences containing typical signal
        // words. Good enough for the placeholder; Phase 2 will replace it.
        let actionMarkers = isGerman
            ? ["wir werden", "ich werde", "soll", "muss", "kümmert sich", "übernimmt", "todo", "aufgabe", "bis"]
            : ["we will", "i will", "should", "let's", "todo", "action", "follow up", "by next", "by friday", "owner"]
        let actions = sentences.filter { sentence in
            let lower = sentence.lowercased()
            return actionMarkers.contains(where: { lower.contains($0) })
        }.prefix(8)

        var md = """
        # \(h.title)

        ## \(h.content)
        """
        for s in firstFew { md += "\n- \(s)." }
        if firstFew.count < sentences.count {
            md += "\n- … (\(totalWords) " + h.wordsTotal + ")"
        }

        if !actions.isEmpty {
            md += "\n\n## \(h.actions)\n\n| \(h.owner) | \(h.task) | \(h.due) |\n|---|---|---|"
            for a in actions {
                md += "\n| \(h.unassigned) | \(a). | — |"
            }
        }

        if !lastFew.isEmpty {
            md += "\n\n## \(h.nextSteps)"
            for (i, s) in lastFew.enumerated() {
                md += "\n\(i + 1). \(s)."
            }
        }

        md += "\n"
        return md
    }
}

private protocol BriefHeadings {
    var title: String { get }
    var content: String { get }
    var actions: String { get }
    var nextSteps: String { get }
    var owner: String { get }
    var task: String { get }
    var due: String { get }
    var unassigned: String { get }
    var wordsTotal: String { get }
}

private struct EnglishHeadings: BriefHeadings {
    let title = "Quick Brief"
    let content = "Highlights"
    let actions = "Action Items"
    let nextSteps = "Next Steps"
    let owner = "Owner"
    let task = "Task"
    let due = "Due"
    let unassigned = "Unassigned"
    let wordsTotal = "words total"
}

private struct GermanHeadings: BriefHeadings {
    let title = "Kurzbericht"
    let content = "Schwerpunkte"
    let actions = "Aufgaben"
    let nextSteps = "Nächste Schritte"
    let owner = "Verantwortlich"
    let task = "Aufgabe"
    let due = "Frist"
    let unassigned = "Nicht zugewiesen"
    let wordsTotal = "Wörter insgesamt"
}
