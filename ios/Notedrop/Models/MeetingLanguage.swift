import Foundation

/// The language the user picks for a meeting. Mirrors `languages.py` in the
/// Mac/web app so both produce briefs with the same structure and headings.
enum MeetingLanguage: String, CaseIterable, Identifiable, Codable {
    case auto
    case en
    case de
    case deCH = "de-ch"
    case deAT = "de-at"
    case nl
    case fr
    case it
    case es

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .auto: return "Auto-detect"
        case .en:   return "English"
        case .de:   return "German"
        case .deCH: return "Swiss German"
        case .deAT: return "Austrian German"
        case .nl:   return "Dutch"
        case .fr:   return "French"
        case .it:   return "Italian"
        case .es:   return "Spanish"
        }
    }

    /// ISO code passed to Whisper. `nil` means "detect from the audio".
    /// Whisper has no Swiss German model; with `de` it writes Standard German.
    var whisperCode: String? {
        switch self {
        case .auto:              return nil
        case .en:                return "en"
        case .de, .deCH, .deAT:  return "de"
        case .nl:                return "nl"
        case .fr:                return "fr"
        case .it:                return "it"
        case .es:                return "es"
        }
    }

    /// Locale for Apple's SpeechTranscriber, which cannot auto-detect.
    /// For `.auto` we fall back to the device language.
    var speechLocale: Locale {
        switch self {
        case .auto:
            return Locale.current
        case .en:
            return Locale.current.language.languageCode?.identifier == "en"
                ? Locale.current : Locale(identifier: "en_US")
        case .de:   return Locale(identifier: "de_DE")
        case .deCH: return Locale(identifier: "de_CH")
        case .deAT: return Locale(identifier: "de_AT")
        case .nl:   return Locale(identifier: "nl_NL")
        case .fr:   return Locale(identifier: "fr_FR")
        case .it:   return Locale(identifier: "it_IT")
        case .es:   return Locale(identifier: "es_ES")
        }
    }

    var note: String? {
        switch self {
        case .deCH:
            return "Swiss German speech is written as Standard German. Use the Large v3 Turbo model for best results."
        case .auto:
            return "Whisper detects the language from the audio. Apple Speech uses your device language."
        default:
            return nil
        }
    }
}

/// Everything the summarizer needs to write a brief in the meeting's language.
struct BriefLanguage {
    let code: String            // base ISO code, e.g. "de"
    let promptName: String      // used in LLM instructions, e.g. "German"
    let headings: BriefHeadings
    let fillers: Set<String>

    static func resolve(choice: MeetingLanguage, detectedCode: String?) -> BriefLanguage {
        let code = (choice.whisperCode ?? detectedCode ?? "en").lowercased()
        let base = String(code.prefix(2))
        let promptName: String
        if choice == .deCH {
            promptName = "Standard German"
        } else {
            promptName = Locale(identifier: "en").localizedString(forLanguageCode: base) ?? "English"
        }
        return BriefLanguage(
            code: base,
            promptName: promptName,
            headings: BriefHeadings.forLanguage(base),
            fillers: Fillers.forLanguage(base, swiss: choice == .deCH)
        )
    }
}

struct BriefHeadings {
    let content: String
    let decisions: String
    let actionItems: String
    let nextSteps: String
    let openQuestions: String
    let owner: String
    let task: String
    let due: String
    let unassigned: String
    let fallbackTitle: String

    static func forLanguage(_ code: String) -> BriefHeadings {
        switch code {
        case "de":
            return BriefHeadings(content: "Inhalt", decisions: "Entscheidungen", actionItems: "Aufgaben",
                                 nextSteps: "Nächste Schritte", openQuestions: "Offene Fragen",
                                 owner: "Verantwortlich", task: "Aufgabe", due: "Frist",
                                 unassigned: "Nicht zugewiesen", fallbackTitle: "Kurzbericht")
        case "nl":
            return BriefHeadings(content: "Inhoud", decisions: "Besluiten", actionItems: "Actiepunten",
                                 nextSteps: "Volgende stappen", openQuestions: "Openstaande vragen",
                                 owner: "Eigenaar", task: "Taak", due: "Deadline",
                                 unassigned: "Niet toegewezen", fallbackTitle: "Korte samenvatting")
        case "fr":
            return BriefHeadings(content: "Contenu", decisions: "Décisions", actionItems: "Actions",
                                 nextSteps: "Prochaines étapes", openQuestions: "Questions ouvertes",
                                 owner: "Responsable", task: "Tâche", due: "Échéance",
                                 unassigned: "Non assigné", fallbackTitle: "Résumé rapide")
        case "it":
            return BriefHeadings(content: "Contenuto", decisions: "Decisioni", actionItems: "Azioni",
                                 nextSteps: "Prossimi passi", openQuestions: "Domande aperte",
                                 owner: "Responsabile", task: "Attività", due: "Scadenza",
                                 unassigned: "Non assegnato", fallbackTitle: "Riepilogo rapido")
        case "es":
            return BriefHeadings(content: "Contenido", decisions: "Decisiones", actionItems: "Acciones",
                                 nextSteps: "Próximos pasos", openQuestions: "Preguntas abiertas",
                                 owner: "Responsable", task: "Tarea", due: "Fecha límite",
                                 unassigned: "Sin asignar", fallbackTitle: "Resumen rápido")
        default:
            return BriefHeadings(content: "Content", decisions: "Decisions", actionItems: "Action Items",
                                 nextSteps: "Next Steps", openQuestions: "Open Questions",
                                 owner: "Owner", task: "Task", due: "Due",
                                 unassigned: "Unassigned", fallbackTitle: "Quick Brief")
        }
    }
}

/// Conservative filler lists, stripped before text reaches the on-device LLM
/// (its context window is small, so every token counts). Words that often
/// carry meaning — German "also"/"halt", Swiss "gäll"/"oder" — are kept.
enum Fillers {
    private static let en: Set<String> = ["um", "uh", "uhh", "umm", "erm", "er", "ah", "hmm", "mm", "mhm",
                                          "you know", "i mean", "sort of", "kind of", "basically"]
    private static let de: Set<String> = ["äh", "ähm", "ähem", "ähhm", "öhm", "öh", "hm", "hmm", "mhm", "mh",
                                          "quasi", "sozusagen"]
    private static let nl: Set<String> = ["eh", "ehm", "uhm", "uh", "nou", "nouja", "weet je", "zegmaar"]
    private static let fr: Set<String> = ["euh", "euhm", "hein", "ben", "tu sais"]
    private static let it: Set<String> = ["ehm", "boh", "cioè", "insomma"]
    private static let es: Set<String> = ["eh", "este", "o sea"]

    static func forLanguage(_ code: String, swiss: Bool = false) -> Set<String> {
        switch code {
        case "en": return en
        case "de": return swiss ? de.union(["eh", "ehm"]) : de
        case "nl": return nl
        case "fr": return fr
        case "it": return it
        case "es": return es
        default:   return []
        }
    }

    /// Removes one- and two-word fillers token-wise.
    static func strip(_ text: String, fillers: Set<String>) -> String {
        guard !fillers.isEmpty else { return text }
        let punctuation = CharacterSet(charactersIn: ",.!?;:")
        let words = text.split(separator: " ", omittingEmptySubsequences: true).map(String.init)
        var out: [String] = []
        out.reserveCapacity(words.count)
        var i = 0
        while i < words.count {
            if i + 1 < words.count {
                let two = (words[i] + " " + words[i + 1]).lowercased().trimmingCharacters(in: punctuation)
                if fillers.contains(two) { i += 2; continue }
            }
            if fillers.contains(words[i].lowercased().trimmingCharacters(in: punctuation)) { i += 1; continue }
            out.append(words[i])
            i += 1
        }
        return out.joined(separator: " ")
    }
}
