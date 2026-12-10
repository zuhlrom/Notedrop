import Foundation
import Observation
#if canImport(FoundationModels)
import FoundationModels
#endif

/// On-device meeting brief.
///
/// On Apple Intelligence devices (iOS 26+) the brief is written by Apple's
/// on-device foundation model using the same map-reduce approach as the
/// Mac app: each transcript chunk is reduced to structured notes, then the
/// notes are merged into one brief. Everywhere else — or if the model
/// declines or fails — a deterministic extractive brief is produced.
/// Nothing leaves the device either way.
@MainActor
@Observable
final class SummarizationService {
    static let shared = SummarizationService()

    enum Status: Equatable {
        case idle
        case running(step: Int, total: Int, label: String)
        case done
        case failed(String)
    }

    struct Output {
        let markdown: String
        let title: String?
        let engine: String
        /// Why the AI brief wasn't used, if it was attempted.
        let fallbackReason: String?
    }

    private(set) var status: Status = .idle

    func summarize(transcript: String, language: BriefLanguage) async -> Output {
        var fallbackReason: String?
        #if canImport(FoundationModels)
        if AppSettings.shared.useAISummary, #available(iOS 26.0, *) {
            switch AIBriefGenerator.readiness(for: language) {
            case .ready:
                do {
                    let generator = AIBriefGenerator(language: language) { [weak self] step, total, label in
                        Task { @MainActor in self?.status = .running(step: step, total: total, label: label) }
                    }
                    let brief = try await generator.generate(transcript: transcript)
                    status = .done
                    return Output(markdown: BriefRenderer.markdown(brief, headings: language.headings),
                                  title: brief.title,
                                  engine: "Apple Intelligence",
                                  fallbackReason: nil)
                } catch {
                    fallbackReason = error.localizedDescription
                }
            case .notReady(let reason):
                fallbackReason = reason
            }
        }
        #endif
        status = .running(step: 1, total: 1, label: "Composing brief")
        let brief = ExtractiveBrief.make(from: transcript, language: language)
        status = .done
        return Output(markdown: BriefRenderer.markdown(brief, headings: language.headings),
                      title: nil,
                      engine: "Quick brief",
                      fallbackReason: fallbackReason)
    }

    /// Short explanation for the settings screen.
    nonisolated static func aiStatusMessage() -> (available: Bool, message: String) {
        #if canImport(FoundationModels)
        if #available(iOS 26.0, *) {
            switch SystemLanguageModel.default.availability {
            case .available:
                return (true, "Apple Intelligence writes the brief on this iPhone.")
            case .unavailable(.deviceNotEligible):
                return (false, "This device doesn't support Apple Intelligence. A quick extractive brief is used instead.")
            case .unavailable(.appleIntelligenceNotEnabled):
                return (false, "Turn on Apple Intelligence in the Settings app to get AI-written briefs.")
            case .unavailable(.modelNotReady):
                return (false, "Apple Intelligence is still downloading its model. Try again later.")
            case .unavailable:
                return (false, "Apple Intelligence is currently unavailable.")
            }
        }
        #endif
        return (false, "AI-written briefs need iOS 26 with Apple Intelligence. A quick extractive brief is used instead.")
    }
}

// MARK: - Brief model and rendering

struct ActionItem: Hashable {
    var owner: String?
    var task: String
    var due: String?
}

struct BriefContent {
    var title: String?
    var content: [String] = []
    var decisions: [String] = []
    var actionItems: [ActionItem] = []
    var nextSteps: [String] = []
    var openQuestions: [String] = []
}

/// Same structure as the Mac app's brief so files from both look alike.
enum BriefRenderer {
    static func markdown(_ brief: BriefContent, headings h: BriefHeadings) -> String {
        var md = "# \(brief.title ?? h.fallbackTitle)\n"

        if !brief.content.isEmpty {
            md += "\n## \(h.content)\n"
            for line in brief.content { md += "- \(line)\n" }
        }
        if !brief.decisions.isEmpty {
            md += "\n## \(h.decisions)\n"
            for line in brief.decisions { md += "- \(line)\n" }
        }
        if !brief.actionItems.isEmpty {
            md += "\n## \(h.actionItems)\n\n| \(h.owner) | \(h.task) | \(h.due) |\n|---|---|---|\n"
            for item in brief.actionItems {
                let owner = item.owner.flatMap { $0.isEmpty ? nil : $0 } ?? h.unassigned
                let due = item.due.flatMap { $0.isEmpty ? nil : $0 } ?? "—"
                md += "| \(cell(owner)) | \(cell(item.task)) | \(cell(due)) |\n"
            }
        }
        if !brief.nextSteps.isEmpty {
            md += "\n## \(h.nextSteps)\n"
            for (i, line) in brief.nextSteps.enumerated() { md += "\(i + 1). \(line)\n" }
        }
        if !brief.openQuestions.isEmpty {
            md += "\n## \(h.openQuestions)\n"
            for line in brief.openQuestions { md += "- \(line)\n" }
        }
        return md
    }

    private static func cell(_ s: String) -> String {
        s.replacingOccurrences(of: "|", with: "/").replacingOccurrences(of: "\n", with: " ")
    }
}

// MARK: - Apple Intelligence brief

#if canImport(FoundationModels)
@available(iOS 26.0, *)
struct AIBriefGenerator {
    enum Readiness { case ready, notReady(String) }

    typealias ProgressHandler = @Sendable (_ step: Int, _ total: Int, _ label: String) -> Void

    let language: BriefLanguage
    let onProgress: ProgressHandler

    private let model = SystemLanguageModel(useCase: .general, guardrails: .permissiveContentTransformations)

    static func readiness(for language: BriefLanguage) -> Readiness {
        let model = SystemLanguageModel.default
        guard model.isAvailable else {
            return .notReady(SummarizationService.aiStatusMessage().message)
        }
        guard model.supportsLocale(Locale(identifier: language.code)) else {
            return .notReady("Apple Intelligence can't write briefs in \(language.promptName) yet.")
        }
        return .ready
    }

    init(language: BriefLanguage, onProgress: @escaping ProgressHandler) {
        self.language = language
        self.onProgress = onProgress
    }

    func generate(transcript: String) async throws -> BriefContent {
        let cleaned = Fillers.strip(transcript, fillers: language.fillers)
        guard !cleaned.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw BriefError.emptyTranscript
        }

        let chunks = TextChunker.chunk(cleaned, size: chunkChars, overlap: 300)

        // Short meeting: one call straight from transcript to brief.
        if chunks.count == 1 {
            onProgress(1, 1, "Writing brief")
            return try await finalBrief(from: "Transcript:\n\"\"\"\n\(chunks[0])\n\"\"\"")
        }

        // Map: transcript chunks → structured notes.
        let total = chunks.count + 1
        var notes: [BriefContent] = []
        for (i, chunk) in chunks.enumerated() {
            try Task.checkCancellation()
            onProgress(i + 1, total, "Reading part \(i + 1) of \(chunks.count)")
            if let n = try await chunkNotes(chunk, index: i + 1, total: chunks.count) {
                notes.append(n)
            }
        }
        guard !notes.isEmpty else { throw BriefError.nothingExtracted }

        // Reduce: merge batches of notes until they fit one prompt.
        var rendered = notes.enumerated().map { Self.render(notes: $0.element, part: $0.offset + 1) }
        while rendered.joined(separator: "\n\n").count > chunkChars, rendered.count > 1 {
            var merged: [String] = []
            for batch in Self.batches(rendered, maxChars: chunkChars) {
                if batch.count == 1 {
                    merged.append(batch[0])
                } else if let n = try await mergeNotes(batch.joined(separator: "\n\n")) {
                    merged.append(Self.render(notes: n, part: merged.count + 1))
                }
            }
            guard merged.count < rendered.count else { break }
            rendered = merged
        }

        onProgress(total, total, "Writing brief")
        return try await finalBrief(from: "Notes from consecutive parts of the meeting, in order:\n\n"
                                    + rendered.joined(separator: "\n\n"))
    }

    // MARK: Calls

    private func chunkNotes(_ chunk: String, index: Int, total: Int) async throws -> BriefContent? {
        let instructions = """
        You are a meticulous meeting analyst. You receive one part of a longer meeting transcript \
        in \(language.promptName). Extract notes from this part only and never invent content. \
        Be terse. Keep names exactly as spoken. Write every value in \(language.promptName).
        """
        let prompt = "Transcript part \(index) of \(total):\n\"\"\"\n\(chunk)\n\"\"\""
        do {
            let content = try await respond(instructions: instructions, prompt: prompt, schema: Self.notesSchema)
            return Self.parseNotes(content)
        } catch let error as LanguageModelSession.GenerationError {
            switch error {
            case .guardrailViolation, .refusal, .decodingFailure:
                return nil      // skip this part, keep the rest of the brief
            case .exceededContextWindowSize where chunk.count > 1500:
                let halves = TextChunker.chunk(chunk, size: chunk.count / 2 + 200, overlap: 100)
                var merged = BriefContent()
                for half in halves {
                    if let n = try await chunkNotes(half, index: index, total: total) { merged.append(n) }
                }
                return merged
            default:
                throw error
            }
        }
    }

    private func mergeNotes(_ text: String) async throws -> BriefContent? {
        let instructions = """
        You merge meeting notes. Combine the notes below into one set: remove duplicates, \
        keep every distinct decision, action item and owner. Write every value in \(language.promptName).
        """
        do {
            let content = try await respond(instructions: instructions, prompt: text, schema: Self.notesSchema)
            return Self.parseNotes(content)
        } catch LanguageModelSession.GenerationError.guardrailViolation {
            return nil
        }
    }

    private func finalBrief(from material: String) async throws -> BriefContent {
        let instructions = """
        You are a chief of staff writing the final brief of a meeting held in \(language.promptName). \
        Merge and deduplicate the material, prefer later statements when they conflict, and never \
        invent facts, names or dates. Write every value in \(language.promptName). \
        The title must name the actual subject (for example "Q3 roadmap planning"), never a generic \
        phrase like "Meeting summary".
        """
        let content = try await respond(instructions: instructions, prompt: material, schema: Self.briefSchema)
        var brief = Self.parseNotes(content)
        if let title = try? content.value(String.self, forProperty: "title") {
            let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: "#\"")))
            brief.title = trimmed.isEmpty ? nil : trimmed
        }
        brief.nextSteps = Self.strings(content, "nextSteps")
        return brief
    }

    /// A fresh session per call: sessions keep history, and the context
    /// window (4k tokens) is far too small to carry earlier chunks along.
    private func respond(instructions: String, prompt: String, schema: GenerationSchema) async throws -> GeneratedContent {
        let session = LanguageModelSession(model: model, instructions: instructions)
        let response = try await session.respond(
            to: prompt,
            schema: schema,
            options: GenerationOptions(sampling: .greedy, maximumResponseTokens: 900)
        )
        return response.content
    }

    // MARK: Budget

    /// Characters of transcript per call. Leaves room for instructions, the
    /// schema and the response inside the model's context window, assuming
    /// a conservative ~2.5 characters per token.
    private var chunkChars: Int {
        let contextTokens = model.contextSize
        return max(2_500, Int(Double(contextTokens - 1_700) * 2.5))
    }

    // MARK: Schemas

    private static let actionSchema = DynamicGenerationSchema(name: "ActionItem", properties: [
        .init(name: "owner", description: "Person responsible, exactly as named. Empty if nobody was named.",
              schema: DynamicGenerationSchema(type: String.self)),
        .init(name: "task", description: "The concrete task.",
              schema: DynamicGenerationSchema(type: String.self)),
        .init(name: "due", description: "Due date or timeframe as spoken. Empty if none.",
              schema: DynamicGenerationSchema(type: String.self)),
    ])

    private static func list(_ name: String, _ description: String, max: Int) -> DynamicGenerationSchema.Property {
        .init(name: name, description: description,
              schema: DynamicGenerationSchema(arrayOf: DynamicGenerationSchema(type: String.self), maximumElements: max))
    }

    private static let actionList = DynamicGenerationSchema.Property(
        name: "actionItems",
        description: "Tasks someone committed to or was assigned. Empty if none.",
        schema: DynamicGenerationSchema(arrayOf: DynamicGenerationSchema(referenceTo: "ActionItem"), maximumElements: 12)
    )

    private static let notesSchema: GenerationSchema = {
        let root = DynamicGenerationSchema(name: "MeetingNotes", properties: [
            list("keyPoints", "What was discussed, one short point each.", max: 8),
            list("decisions", "Decisions explicitly made. Empty if none.", max: 8),
            actionList,
            list("openQuestions", "Questions raised but not resolved. Empty if none.", max: 6),
        ])
        return try! GenerationSchema(root: root, dependencies: [actionSchema])
    }()

    private static let briefSchema: GenerationSchema = {
        let root = DynamicGenerationSchema(name: "MeetingBrief", properties: [
            .init(name: "title", description: "Specific title naming the subject, at most 8 words.",
                  schema: DynamicGenerationSchema(type: String.self)),
            list("keyPoints", "4 to 8 bullet recap of what was discussed (not action items).", max: 8),
            list("decisions", "Decisions made. Empty if none.", max: 10),
            actionList,
            list("nextSteps", "What happens next, in priority order.", max: 6),
            list("openQuestions", "Unresolved questions. Empty if none.", max: 6),
        ])
        return try! GenerationSchema(root: root, dependencies: [actionSchema])
    }()

    // MARK: Parsing

    private static func strings(_ content: GeneratedContent, _ key: String) -> [String] {
        ((try? content.value([String].self, forProperty: key)) ?? [])
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }

    private static func parseNotes(_ content: GeneratedContent) -> BriefContent {
        let items = (try? content.value([GeneratedContent].self, forProperty: "actionItems")) ?? []
        let actions: [ActionItem] = items.compactMap { item in
            guard let task = try? item.value(String.self, forProperty: "task"),
                  !task.trimmingCharacters(in: .whitespaces).isEmpty else { return nil }
            return ActionItem(owner: try? item.value(String.self, forProperty: "owner"),
                              task: task,
                              due: try? item.value(String.self, forProperty: "due"))
        }
        return BriefContent(content: strings(content, "keyPoints"),
                            decisions: strings(content, "decisions"),
                            actionItems: actions,
                            openQuestions: strings(content, "openQuestions"))
    }

    /// Compact plain-text rendering of notes for the next prompt (cheaper than JSON).
    private static func render(notes: BriefContent, part: Int) -> String {
        var lines = ["Part \(part):"]
        if !notes.content.isEmpty { lines.append("Discussed: " + notes.content.joined(separator: "; ")) }
        if !notes.decisions.isEmpty { lines.append("Decisions: " + notes.decisions.joined(separator: "; ")) }
        if !notes.actionItems.isEmpty {
            let actions = notes.actionItems.map { item in
                var s = "\(item.owner.flatMap { $0.isEmpty ? nil : $0 } ?? "?"): \(item.task)"
                if let due = item.due, !due.isEmpty { s += " (due \(due))" }
                return s
            }
            lines.append("Actions: " + actions.joined(separator: "; "))
        }
        if !notes.openQuestions.isEmpty { lines.append("Open: " + notes.openQuestions.joined(separator: "; ")) }
        return lines.joined(separator: "\n")
    }

    private static func batches(_ items: [String], maxChars: Int) -> [[String]] {
        var result: [[String]] = []
        var current: [String] = []
        var size = 0
        for item in items {
            if !current.isEmpty, size + item.count > maxChars {
                result.append(current)
                current = []
                size = 0
            }
            current.append(item)
            size += item.count + 2
        }
        if !current.isEmpty { result.append(current) }
        return result
    }
}

enum BriefError: LocalizedError {
    case emptyTranscript
    case nothingExtracted

    var errorDescription: String? {
        switch self {
        case .emptyTranscript:  return "The transcript is empty."
        case .nothingExtracted: return "Apple Intelligence couldn't extract notes from this transcript."
        }
    }
}
#endif

private extension BriefContent {
    mutating func append(_ other: BriefContent) {
        content += other.content
        decisions += other.decisions
        actionItems += other.actionItems
        openQuestions += other.openQuestions
    }
}

/// Sentence-aware chunking with a little overlap so thoughts that span a
/// boundary are seen in both chunks.
enum TextChunker {
    static func chunk(_ text: String, size: Int, overlap: Int) -> [String] {
        guard text.count > size else { return [text] }
        var sentences: [String] = []
        text.enumerateSubstrings(in: text.startIndex..., options: .bySentences) { s, _, _, _ in
            if let s = s?.trimmingCharacters(in: .whitespacesAndNewlines), !s.isEmpty { sentences.append(s) }
        }
        var chunks: [String] = []
        var buffer = ""
        for sentence in sentences {
            if buffer.count + sentence.count + 1 <= size {
                buffer = buffer.isEmpty ? sentence : buffer + " " + sentence
                continue
            }
            if !buffer.isEmpty {
                chunks.append(buffer)
                buffer = String(buffer.suffix(overlap))
            }
            if sentence.count > size {
                var rest = Substring(sentence)
                while rest.count > size {
                    chunks.append(String(rest.prefix(size)))
                    rest = rest.dropFirst(size)
                }
                buffer = String(rest)
            } else {
                buffer = buffer.isEmpty ? sentence : buffer + " " + sentence
            }
        }
        if !buffer.isEmpty { chunks.append(buffer) }
        return chunks
    }
}

// MARK: - Extractive fallback

/// Rule-based brief: opening sentences for the recap, an action-marker scan
/// for tasks, closing sentences for next steps. Fast and deterministic.
enum ExtractiveBrief {
    static func make(from transcript: String, language: BriefLanguage) -> BriefContent {
        let cleaned = Fillers.strip(transcript.replacingOccurrences(of: "\n", with: " "), fillers: language.fillers)
        var sentences: [String] = []
        cleaned.enumerateSubstrings(in: cleaned.startIndex..., options: .bySentences) { s, _, _, _ in
            if let s = s?.trimmingCharacters(in: .whitespacesAndNewlines), s.split(separator: " ").count >= 3 {
                sentences.append(s)
            }
        }

        let markers = actionMarkers[language.code] ?? actionMarkers["en"]!
        let actions = sentences
            .filter { sentence in
                let lower = " " + sentence.lowercased() + " "
                return markers.contains { lower.contains($0) }
            }
            .prefix(8)
            .map { ActionItem(owner: nil, task: $0, due: nil) }

        return BriefContent(
            title: nil,
            content: Array(sentences.prefix(5)),
            actionItems: Array(actions),
            nextSteps: sentences.count > 5 ? Array(sentences.suffix(2)) : []
        )
    }

    private static let actionMarkers: [String: [String]] = [
        "en": [" we will ", " i will ", " i'll ", " we'll ", " should ", " let's ", " todo", " action item",
               " follow up", " by next ", " by friday", " by monday", " deadline", " owner "],
        "de": [" wir werden ", " ich werde ", " ich mache ", " soll ", " muss ", " kümmert sich ",
               " übernimmt ", " todo", " aufgabe", " bis nächste", " bis zum ", " bis ende ", " frist"],
        "nl": [" we gaan ", " ik ga ", " moet ", " zal ", " actiepunt", " deadline", " uiterlijk ", " voor vrijdag"],
        "fr": [" on va ", " je vais ", " nous allons ", " doit ", " il faut ", " action", " d'ici ", " échéance"],
        "it": [" faremo ", " farò ", " deve ", " bisogna ", " entro ", " scadenza", " azione"],
        "es": [" vamos a ", " voy a ", " debe ", " hay que ", " para el ", " antes del ", " fecha límite", " acción"],
    ]
}
