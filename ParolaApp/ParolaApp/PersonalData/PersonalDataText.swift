import Foundation
import ParolaCore

/// How the app words what was found and hidden.
enum PersonalDataText {
    static func title(_ kind: PersonalDataKind, bundle: Bundle = .main) -> String {
        switch kind {
        case .name: String(localized: "Names", bundle: bundle)
        case .phone: String(localized: "Phone numbers", bundle: bundle)
        case .email: String(localized: "E-mail addresses", bundle: bundle)
        case .address: String(localized: "Street addresses", bundle: bundle)
        case .card: String(localized: "Payment cards", bundle: bundle)
        case .iban: String(localized: "IBANs", bundle: bundle)
        case .idNumber: String(localized: "ID and tax numbers", bundle: bundle)
        case .word: String(localized: "Your words", bundle: bundle)
        }
    }

    private static func amount(_ count: Int, of kind: PersonalDataKind, bundle: Bundle) -> String {
        switch kind {
        case .name: String(localized: "\(count) names", bundle: bundle)
        case .phone: String(localized: "\(count) phone numbers", bundle: bundle)
        case .email: String(localized: "\(count) e-mail addresses", bundle: bundle)
        case .address: String(localized: "\(count) street addresses", bundle: bundle)
        case .card: String(localized: "\(count) payment cards", bundle: bundle)
        case .iban: String(localized: "\(count) IBANs", bundle: bundle)
        case .idNumber: String(localized: "\(count) ID numbers", bundle: bundle)
        case .word: String(localized: "\(count) of your words", bundle: bundle)
        }
    }

    /// "3 phone numbers, 2 e-mail addresses and 7 names"; nil when nothing was found.
    static func list(_ count: PersonalDataCount, bundle: Bundle = .main, locale: Locale = AppFormat.locale) -> String? {
        let order: [PersonalDataKind] = [.phone, .email, .address, .card, .iban, .idNumber, .word, .name]
        let parts = order.compactMap { kind in count.byKind[kind].map { amount($0, of: kind, bundle: bundle) } }
        guard !parts.isEmpty else { return nil }
        return parts.formatted(.list(type: .and).locale(locale))
    }

    /// The line under the export sheet's switch.
    static func found(_ count: PersonalDataCount, bundle: Bundle = .main) -> String {
        list(count, bundle: bundle) ?? String(localized: "Nothing found to hide", bundle: bundle)
    }

    /// What a copy, a share or a send hid.
    static func hidden(_ count: PersonalDataCount, bundle: Bundle = .main) -> String {
        list(count, bundle: bundle).map { String(localized: "Hidden: \($0)", bundle: bundle) }
            ?? String(localized: "Nothing found to hide", bundle: bundle)
    }

    /// The same in one line with the caution, for a notice that has something else to say first.
    static func hiddenWithCaution(_ count: PersonalDataCount, bundle: Bundle = .main) -> String {
        hidden(count, bundle: bundle) + ". " + caution(count, bundle: bundle)
    }

    /// Said every time, since a person trusts the copy with it.
    static func caution(_ count: PersonalDataCount, bundle: Bundle = .main) -> String {
        count.looksUpNames
            ? String(localized: "Names, addresses and numbers can be missed. Look it over before you send it.", bundle: bundle)
            : String(localized: "This Mac can't look up names in this language, so more can be missed. Look it over before you send it.", bundle: bundle)
    }

    /// Where a finding is: its time in the recording, or the part of the transcript.
    static func place(_ place: PersonalDataPlace, bundle: Bundle = .main) -> String {
        switch place {
        case .line(let start): Timecode.format(start)
        case .translation(let start): String(localized: "Translation, \(Timecode.format(start))", bundle: bundle)
        case .speaker: String(localized: "Speakers", bundle: bundle)
        case .title: String(localized: "Title", bundle: bundle)
        case .fileName: String(localized: "File name", bundle: bundle)
        case .summary: String(localized: "Summary", bundle: bundle)
        case .chapter: String(localized: "Chapters", bundle: bundle)
        case .actionItem: String(localized: "Action Items", bundle: bundle)
        case .note: String(localized: "Notes", bundle: bundle)
        case .label: String(localized: "Labels", bundle: bundle)
        case .chat: String(localized: "Chat", bundle: bundle)
        case .text: String(localized: "Text", bundle: bundle)
        }
    }

    static func places(_ finding: PersonalDataFinding, bundle: Bundle = .main) -> String {
        guard let first = finding.places.first else { return "" }
        let more = finding.places.count - 1
        return more > 0
            ? String(localized: "\(place(first, bundle: bundle)) and \(more) more", bundle: bundle) : place(first, bundle: bundle)
    }

    /// For what carries the voices or the whole entry, where nothing can be hidden.
    static func notHidden(bundle: Bundle = .main) -> String {
        String(localized: "Personal data isn't hidden in this file: it carries the recording or the whole transcript.", bundle: bundle)
    }
}
