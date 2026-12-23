import Foundation
import ParolaCore

/// The sentences timing and statistics are written in, kept out of the views so both languages can be read back.
enum StatisticsCopy {
    /// The note under the model table when it covers less than the period; nil when every transcript was timed.
    static func timing(
        _ timed: LibraryStatistics.Coverage,
        in period: LibraryStatistics.Period = .all,
        bundle: Bundle = .main,
        locale: Locale = AppFormat.locale
    ) -> String? {
        if period != .all {
            guard !timed.coversEverything else { return nil }
            let count = AppFormat.integer(timed.count, locale: locale)
            let total = AppFormat.integer(timed.total, locale: locale)
            return String(localized: "Timing recorded for \(count) of \(total) transcripts", bundle: bundle)
        }
        guard let since = timed.since, timed.count > 0 else {
            return String(localized: "No run has been timed yet — new transcriptions record how long they take.", bundle: bundle)
        }
        guard !timed.coversEverything else { return nil }
        let share = "\(AppFormat.integer(timed.count, locale: locale)) / \(AppFormat.integer(timed.total, locale: locale))"
        return String(localized: "Timing recorded since \(AppFormat.day(since, locale: locale)) · \(share) transcripts", bundle: bundle)
    }

    /// The Words tile's note: how many transcripts the count comes from; nil when it comes from all of them.
    static func words(
        countedFor counted: Int,
        entries: Int,
        bundle: Bundle = .main,
        locale: Locale = AppFormat.locale
    ) -> String? {
        guard entries > 0, counted < entries else { return nil }
        guard counted > 0 else { return String(localized: "Not counted yet", bundle: bundle) }
        let count = AppFormat.integer(counted, locale: locale)
        let total = AppFormat.integer(entries, locale: locale)
        return String(localized: "Counted in \(count) of \(total)", bundle: bundle)
    }

    /// What VoiceOver reads for the chart: what the shown period adds up to.
    static func activity(
        entries: Int,
        audioSeconds: Double,
        bundle: Bundle = .main,
        locale: Locale = AppFormat.locale
    ) -> String {
        String(localized: "\(transcripts(entries, bundle: bundle, locale: locale)) · \(AppFormat.duration(seconds: audioSeconds, bundle: bundle)) of audio", bundle: bundle)
    }

    /// The page's one line when the library has transcripts but none in the shown period.
    static func nothingTranscribed(in period: LibraryStatistics.Period, bundle: Bundle = .main) -> String {
        switch period {
        case .week: return String(localized: "Nothing transcribed this week", bundle: bundle)
        case .month: return String(localized: "Nothing transcribed this month", bundle: bundle)
        case .year: return String(localized: "Nothing transcribed this year", bundle: bundle)
        case .all: return String(localized: "Nothing transcribed", bundle: bundle)
        }
    }

    /// The card over a hovered bar: the day, month or year, then what it holds.
    static func bucket(
        label: String,
        entries: Int,
        audioSeconds: Double,
        bundle: Bundle = .main,
        locale: Locale = AppFormat.locale
    ) -> String {
        guard entries > 0 else {
            return "\(label) · \(String(localized: "Nothing transcribed", bundle: bundle))"
        }
        return "\(label) · \(transcripts(entries, bundle: bundle, locale: locale)) · \(AppFormat.duration(seconds: audioSeconds, bundle: bundle))"
    }

    private static func transcripts(_ count: Int, bundle: Bundle, locale: Locale) -> String {
        count == 1
            ? String(localized: "1 transcript", bundle: bundle)
            : String(localized: "\(AppFormat.integer(count, locale: locale)) transcripts", bundle: bundle)
    }

    /// The Dictation band's one line when the library has dictations but none in the shown period.
    static func nothingDictated(in period: LibraryStatistics.Period, bundle: Bundle = .main) -> String {
        switch period {
        case .week: return String(localized: "Nothing dictated this week", bundle: bundle)
        case .month: return String(localized: "Nothing dictated this month", bundle: bundle)
        // The band only shows once the library holds a dictation, so the whole library always has one.
        case .year, .all: return String(localized: "Nothing dictated this year", bundle: bundle)
        }
    }

    static func words(_ count: Int, bundle: Bundle = .main, locale: Locale = AppFormat.locale) -> String {
        count == 1
            ? String(localized: "1 word", bundle: bundle)
            : String(localized: "\(AppFormat.integer(count, locale: locale)) words", bundle: bundle)
    }

    /// "Mail, 1,240 words": what VoiceOver reads for one row of Where you dictate.
    static func appRow(name: String, words count: Int, bundle: Bundle = .main, locale: Locale = AppFormat.locale) -> String {
        "\(name), \(words(count, bundle: bundle, locale: locale))"
    }

    /// "16× real time", for the inspector, whose row has no label to say what the multiple is of.
    static func speed(_ factor: Double?, bundle: Bundle = .main, locale: Locale = AppFormat.locale) -> String? {
        guard let factor else { return nil }
        return String(localized: "\(TranscriptionSpeed.label(factor, locale: locale))\u{00A0}real time", bundle: bundle)
    }

    /// The inspector's "Transcribed in" value: how long the run took, and how much faster than the audio that was.
    /// The row shows it without "real time", which its tooltip and VoiceOver add.
    static func transcribedIn(
        seconds: Double,
        audioSeconds: Double?,
        brief: Bool = false,
        bundle: Bundle = .main,
        locale: Locale = AppFormat.locale
    ) -> String {
        let took = AppFormat.duration(seconds: seconds, bundle: bundle)
        guard let factor = TranscriptionSpeed.factor(audioSeconds: audioSeconds, transcriptionSeconds: seconds),
              let full = speed(factor, bundle: bundle, locale: locale)
        else {
            return took
        }
        return "\(took) · \(brief ? TranscriptionSpeed.label(factor, locale: locale) : full)"
    }
}
