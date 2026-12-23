import Foundation

/// Reads a due text such as "Friday" or "2 March" as a day, and only when it can be that one day.
enum DueDay {
    /// The names below are this calendar's, and EventKit takes a reminder's date in no other.
    static var calendar: Calendar { Calendar(identifier: .gregorian) }

    /// `days` are the ones the recording covers, and the text must name the same day counted from each. With none known,
    /// only a date with its year is read.
    static func read(_ text: String, recordedOn days: [Date], calendar: Calendar = DueDay.calendar) -> Date? {
        guard !days.isEmpty else { return day(in: text, from: nil, calendar: calendar) }
        let readings = Set(days.map { day(in: text, from: calendar.startOfDay(for: $0), calendar: calendar) })
        return readings.count == 1 ? readings.first.flatMap { $0 } : nil
    }

    /// Every word must have a place in the day: "Friday morning", "before Friday" and "2 or 3 March" say something else, or more than a day.
    private static func day(in text: String, from start: Date?, calendar: Calendar) -> Date? {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if let iso = text.wholeMatch(of: /(\d{4})-(\d{2})-(\d{2})/), let year = Int(iso.1), let month = Int(iso.2), let day = Int(iso.3) {
            return date(year, month, day, from: start, calendar: calendar)
        }
        guard text.allSatisfy({ $0.isLetter || $0.isNumber || $0.isWhitespace || ",.-'’".contains($0) }) else { return nil }
        let words = folded(text).split { !$0.isLetter && !$0.isNumber }.map(String.init).filter { !besideDays.contains($0) }
        if let start, let offset = offsets[words.joined(separator: " ")] {
            return calendar.date(byAdding: .day, value: offset, to: start)
        }

        var weekday: Int?
        var month: Int?
        var numbers: [Int] = []
        for word in words {
            if weekday == nil, let named = weekdays[word] {
                weekday = named
            } else if month == nil, let named = months[word] {
                month = named
            } else if let number = number(word) {
                numbers.append(number)
            } else {
                return nil
            }
        }
        guard let namedMonth = month else {
            guard let weekday, let start, numbers.isEmpty else { return nil }
            return next(weekday: weekday, after: start, calendar: calendar)
        }
        let found: Date? = switch numbers.count {
        case 1: next(month: namedMonth, day: numbers[0], from: start, calendar: calendar)
        case 2: date(numbers[1], namedMonth, numbers[0], from: start, calendar: calendar)
        default: nil
        }
        return found.flatMap { weekday == nil || weekday == calendar.component(.weekday, from: $0) ? $0 : nil }
    }

    /// Said on that very weekday, the name may mean today or a week from now.
    private static func next(weekday: Int, after start: Date, calendar: Calendar) -> Date? {
        let offset = (weekday - calendar.component(.weekday, from: start) + 7) % 7
        return offset == 0 ? nil : calendar.date(byAdding: .day, value: offset, to: start)
    }

    /// Without its year, a day more than half a year ahead may as well be the one that has just gone by.
    private static func next(month: Int, day: Int, from start: Date?, calendar: Calendar) -> Date? {
        guard let start else { return nil }
        let year = calendar.component(.year, from: start)
        let ahead = [year, year + 1].compactMap { date($0, month, day, from: start, calendar: calendar) }.first
        return ahead.flatMap { $0.timeIntervalSince(start) < 183 * 86_400 ? $0 : nil }
    }

    private static func date(_ year: Int, _ month: Int, _ day: Int, from start: Date?, calendar: Calendar) -> Date? {
        let parts = DateComponents(year: year, month: month, day: day)
        guard (2000...2100).contains(year), parts.isValidDate(in: calendar), let date = calendar.date(from: parts) else { return nil }
        if let start, date < start { return nil }
        return date
    }

    private static func number(_ word: String) -> Int? {
        let digits = word.prefix { $0.isNumber }
        return ordinalEndings.contains(String(word.dropFirst(digits.count))) ? Int(digits) : nil
    }

    private static func folded(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
    }

    private static let ordinalEndings: Set<String> = ["", "st", "nd", "rd", "th", "er", "º"]
    private static let besideDays: Set<String> = [
        "by", "on", "the", "of", "this", "due", "entro", "il", "l", "per", "di", "questo", "questa", "el", "para", "de", "del", "este",
        "le", "pour", "d", "ici", "ce", "am", "bis", "zum", "den", "diesen",
    ]
    private static let offsets: [String: Int] = [
        "today": 0, "oggi": 0, "hoy": 0, "aujourd hui": 0, "heute": 0,
        "tomorrow": 1, "domani": 1, "manana": 1, "demain": 1, "morgen": 1,
        "day after tomorrow": 2, "dopodomani": 2, "pasado manana": 2, "apres demain": 2, "ubermorgen": 2,
    ]
    private static let weekdays = names { $0.weekdaySymbols }
    private static let months = names { $0.monthSymbols }

    /// The names in the app's languages, by their place in the week or the year. None means two different days in two languages.
    private static func names(_ symbols: (DateFormatter) -> [String]?) -> [String: Int] {
        var places: [String: Int] = [:]
        for language in ["en", "it", "es", "fr", "de"] {
            let formatter = DateFormatter()
            formatter.calendar = calendar
            formatter.locale = Locale(identifier: language)
            for (index, name) in (symbols(formatter) ?? []).enumerated() { places[folded(name)] = index + 1 }
        }
        return places
    }
}
