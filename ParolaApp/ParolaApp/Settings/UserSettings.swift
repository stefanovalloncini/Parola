import Foundation
import Observation
import ParolaCore
import SwiftUI

@MainActor
@Observable
final class UserSettings {
    enum Change {
        case readAloudRate
    }

    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private var changeHandler: (@MainActor (Change) -> Void)?

    init(defaults: UserDefaults) {
        self.defaults = defaults
    }

    func reportChanges(_ handler: @escaping @MainActor (Change) -> Void) {
        changeHandler = handler
    }

    private func report(_ change: Change, differs: Bool = true) {
        guard differs else { return }
        changeHandler?(change)
    }

    // MARK: - Read Aloud

    var readAloudRate: Double = SettingKey.readAloudRate.defaultDouble {
        didSet {
            guard ReadAloudController.speeds.contains(readAloudRate) else {
                readAloudRate = 1
                return
            }
            defaults.set(readAloudRate, for: .readAloudRate)
            report(.readAloudRate)
        }
    }
    var readAloudVoices: [String: VoiceID] = [:] {
        didSet {
            guard readAloudVoices != oldValue else { return }
            if let json = ReadAloudVoices.encodeSaved(readAloudVoices) {
                defaults.set(json, for: .readAloudVoices)
            } else {
                defaults.removeObject(for: .readAloudVoices)
            }
        }
    }

    // MARK: - Customization

    var appTheme: String = SettingKey.appTheme.defaultString { didSet { defaults.set(appTheme, for: .appTheme) } }  // "system" | "light" | "dark"
    var monospacedTimestamps: Bool = SettingKey.monospacedTimestamps.defaultBool { didSet { defaults.set(monospacedTimestamps, for: .monospacedTimestamps) } }
    var serifTranscript: Bool = SettingKey.serifTranscript.defaultBool { didSet { defaults.set(serifTranscript, for: .serifTranscript) } }
    var showTranscriptTimestamps: Bool = SettingKey.showTranscriptTimestamps.defaultBool {
        didSet { defaults.set(showTranscriptTimestamps, for: .showTranscriptTimestamps) }
    }
    var showTimestampMilliseconds: Bool = SettingKey.showTimestampMilliseconds.defaultBool {
        didSet { defaults.set(showTimestampMilliseconds, for: .showTimestampMilliseconds) }
    }
    var transcriptTimestamps: TranscriptTimestamps {
        TranscriptTimestamps(shown: showTranscriptTimestamps, milliseconds: showTimestampMilliseconds)
    }

    var appAccentRaw: String = SettingKey.appAccentColor.defaultString { didSet { defaults.set(appAccentRaw, for: .appAccentColor) } }

    var appAccent: AppAccent {
        get { AppAccent(rawValue: appAccentRaw) ?? .defaultAccent }
        set { appAccentRaw = newValue.rawValue }
    }

    var themeIsCustom: Bool = SettingKey.themeIsCustom.defaultBool { didSet { defaults.set(themeIsCustom, for: .themeIsCustom) } }
    var themeCustomPaletteJSON: String = SettingKey.themeCustomPaletteJSON.defaultString { didSet { defaults.set(themeCustomPaletteJSON, for: .themeCustomPaletteJSON) } }

    var preferredColorScheme: ColorScheme? {
        switch appTheme {
        case "light": return .light
        case "dark": return .dark
        default: return nil
        }
    }
}
