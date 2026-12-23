import Foundation

/// The section headings as a small model translates them, though it was told to leave them in English. The same words can head
/// something of the summary's own, so one counts only alone on its line and right before what its section holds.
enum TranslatedHeadings {
    /// The section the line at `index` opens, by its English name.
    static func section(at index: Int, of lines: [String], isMeeting: Bool) -> String? {
        let line = lines[index].trimmingCharacters(in: CharacterSet(charactersIn: "#*_ \t"))
        guard !line.isEmpty, line.count < 40, let name = names[key(line)] else { return nil }
        let next = lines[(index + 1)...].first { !$0.allSatisfy(\.isWhitespace) }
        switch name {
        case "SUMMARY":
            return lines[..<index].allSatisfy { $0.allSatisfy(\.isWhitespace) } ? name : nil
        case "CHAPTERS":
            return next.flatMap { SummaryService.parseChapter($0.trimmingCharacters(in: .whitespaces)) } != nil ? name : nil
        case "ACTION ITEMS":
            return line.hasSuffix(":") && next.map(isListItem) == true ? name : nil
        case "OVERTAKEN":
            return isMeeting && next.flatMap(MeetingSummary.pair) != nil ? name : nil
        default:
            return isMeeting && next.map(isListItem) == true ? name : nil
        }
    }

    static func isListItem(_ line: String) -> Bool {
        SummaryMarkdown.strip(line[...]).kind == .listItem
    }

    private static func key(_ heading: String) -> String {
        heading.trimmingCharacters(in: CharacterSet(charactersIn: ": ")).replacingOccurrences(of: "’", with: "'")
            .folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
    }

    private static let names: [String: String] = {
        let sections = [
            "SUMMARY": [
                "riepilogo", "riassunto", "sommario", "sintesi", "resumen", "résumé", "synthèse", "zusammenfassung", "samenvatting",
                "resumo", "sumário",
            ],
            "CHAPTERS": ["capitoli", "capítulos", "chapitres", "kapitel", "hoofdstukken"],
            "ACTION ITEMS": [
                "azioni", "azioni da compiere", "azioni da fare", "azioni da effettuare", "azioni da intraprendere", "punti d'azione",
                "elementi d'azione", "attività", "compiti", "cose da fare",
                "acciones", "acciones a realizar", "acciones pendientes", "elementos de acción", "puntos de acción", "tareas", "tareas pendientes",
                "actions", "actions à mener", "actions à entreprendre", "actions à faire", "points d'action", "éléments d'action", "tâches", "à faire",
                "aufgaben", "aktionspunkte", "handlungspunkte", "maßnahmen", "aktionen", "to-dos",
                "acties", "actiepunten", "taken",
                "ações", "ações a realizar", "itens de ação", "pontos de ação", "tarefas",
            ],
            "DECISIONS": [
                "decisioni", "decisioni prese", "decisiones", "decisiones tomadas", "acuerdos", "décisions", "décisions prises",
                "entscheidungen", "beschlüsse", "besluiten", "beslissingen", "decisões", "decisões tomadas",
            ],
            "OPEN POINTS": [
                "punti aperti", "punti in sospeso", "questioni aperte", "domande aperte",
                "puntos abiertos", "puntos pendientes", "cuestiones abiertas", "temas pendientes", "preguntas abiertas",
                "points ouverts", "points en suspens", "questions ouvertes", "offene punkte", "offene fragen",
                "open punten", "openstaande punten", "open vragen", "pontos em aberto", "pontos abertos", "questões em aberto", "perguntas abertas",
            ],
            "OVERTAKEN": [
                "superati", "superate", "superato", "sostituiti", "sostituite", "superados", "superadas", "sustituidos", "sustituidas",
                "remplacés", "remplacées", "dépassés", "dépassées", "überholt", "ersetzt", "achterhaald", "vervangen",
                "ultrapassados", "ultrapassadas", "substituídos", "substituídas",
            ],
        ]
        return Dictionary(sections.flatMap { section, names in names.map { (key($0), section) } }, uniquingKeysWith: { first, _ in first })
    }()
}
