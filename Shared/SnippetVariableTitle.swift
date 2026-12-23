import Foundation
import ParolaDictation

extension SnippetVariable {
    /// Its name in the Insert menu, in the interface language.
    var title: String {
        switch self {
        case .date: String(localized: "Date")
        case .time: String(localized: "Time of day")
        case .isoDate: String(localized: "Date as 2026-12-31")
        case .clipboard: String(localized: "Clipboard")
        case .selection: String(localized: "Selected text")
        case .app: String(localized: "App name")
        case .name: String(localized: "Your name")
        case .firstName: String(localized: "Your first name")
        }
    }
}
