import Foundation
import Testing
@testable import Parola
import ParolaCore
import ParolaTestSupport

@MainActor
@Suite("UserSettings")
struct UserSettingsTests {
    @Test("a write lands under its key")
    func writeLandsUnderItsKey() {
        let defaults = temporaryDefaults()
        let settings = UserSettings(defaults: defaults)

        settings.appTheme = "dark"
        settings.serifTranscript = true

        #expect(defaults.string(forKey: SettingKey.appTheme.rawValue) == "dark")
        #expect(defaults.bool(forKey: SettingKey.serifTranscript.rawValue))
    }

    @Test("a rate off the list becomes 1 and is reported with it")
    func readAloudRateSnaps() {
        let defaults = temporaryDefaults()
        let settings = UserSettings(defaults: defaults)
        var reported: [UserSettings.Change] = []
        settings.reportChanges { reported.append($0) }

        settings.readAloudRate = 1.1
        #expect(settings.readAloudRate == 1)
        #expect(defaults.double(forKey: SettingKey.readAloudRate.rawValue) == 1)
        #expect(reported == [.readAloudRate])

        settings.readAloudRate = 1.5
        #expect(defaults.double(forKey: SettingKey.readAloudRate.rawValue) == 1.5)
        #expect(reported == [.readAloudRate, .readAloudRate])
    }

    @Test("an unchanged set of voices writes nothing")
    func unchangedVoicesWriteNothing() {
        let defaults = temporaryDefaults()
        let settings = UserSettings(defaults: defaults)
        let key = SettingKey.readAloudVoices.rawValue

        settings.readAloudVoices = ["en": .appleAutomatic]
        #expect(defaults.object(forKey: key) != nil)

        defaults.removeObject(forKey: key)
        settings.readAloudVoices = ["en": .appleAutomatic]
        #expect(defaults.object(forKey: key) == nil)
    }

    @Test("Sparkle reports before its write and the others after it")
    func reportPositions() {
        let defaults = temporaryDefaults()
        let settings = UserSettings(defaults: defaults)
        var storedWhenReported: [UserSettings.Change: Bool] = [:]
        settings.reportChanges { change in
            switch change {
            case .sparkleAutomatic:
                storedWhenReported[change] = defaults.object(forKey: SettingKey.sparkleAutomatic.rawValue) != nil
            case .learnsFromFixes:
                storedWhenReported[change] = defaults.object(forKey: SettingKey.learnsFromFixes.rawValue) != nil
            default:
                break
            }
        }

        settings.sparkleAutomatic = !SettingKey.sparkleAutomatic.defaultBool
        settings.learnsFromFixes = !SettingKey.learnsFromFixes.defaultBool

        #expect(storedWhenReported[.sparkleAutomatic] == false)
        #expect(storedWhenReported[.learnsFromFixes] == true)
    }

    @Test("with no handler registered a change is stored and nothing else happens")
    func noHandlerIsHarmless() {
        let defaults = temporaryDefaults()
        let settings = UserSettings(defaults: defaults)

        settings.sparkleAutomatic = !SettingKey.sparkleAutomatic.defaultBool
        settings.voiceRecognitionEnabled = !SettingKey.voiceRecognitionEnabled.defaultBool
        settings.liveCaptionsTranslateTarget = "fr"

        #expect(defaults.object(forKey: SettingKey.sparkleAutomatic.rawValue) != nil)
        #expect(defaults.object(forKey: SettingKey.voiceRecognitionEnabled.rawValue) != nil)
        #expect(defaults.string(forKey: SettingKey.liveCaptionsTranslateTarget.rawValue) == "fr")
    }
}
