import Foundation
import SwiftUI
import Testing
import UIKit
@testable import Parola
import ParolaCore

@Suite("Introduction pages")
@MainActor
struct OnboardingPagesTests {
    private let unmanaged = ManagedConfiguration(plistOverride: [:])

    private func offered(installed: Bool) -> [(ModelCategory, [ModelVariant])] {
        let grouped = ModelCatalog.groupedForPicker(configuration: unmanaged, isInstalled: { _ in installed }, added: [])
        return ModelPickScreen.offeredGroups(from: grouped)
    }

    private func appStrings() throws -> [String: [String: [String: Any]]] {
        let app = StringCatalog.all.first { $0.name == "app" }
        return try #require(app).strings()
    }

    @Test("the model page offers only models that can record a take, installed or not", arguments: [false, true])
    func offersRecordableModelsOnly(installed: Bool) {
        let variants = offered(installed: installed).flatMap(\.1)
        let engines = Set(variants.map(\.engineID))
        let ids = variants.map(\.id)
        #expect(!variants.isEmpty)
        #expect(engines == [.whisperKit])
        #expect(!ids.contains("apple-speech-analyzer"))
        #expect(!ids.contains("nvidia_parakeet-tdt-0.6b-v3"))
    }

    @Test("both first-run picks are on the model page")
    func firstRunPicksAreOffered() {
        let ids = Set(offered(installed: false).flatMap(\.1).map(\.id))
        let fallback = UserSettings.defaultModelID(configuration: unmanaged, isInstalled: { _ in false })
        #expect(ids.contains(fallback))
        #expect(ids.contains(UserSettings.smallPhoneModelID))
    }

    @Test("every heading and tagline on the model page is translated")
    func modelPageCopyIsTranslated() throws {
        let strings = try appStrings()
        let groups = offered(installed: false)
        let keys = groups.map(\.0.displayName) + groups.flatMap(\.1).map(\.tagline)
        var missing: [String] = []
        for key in keys {
            for language in ["it", "es", "fr", "de"] where strings[key]?[language] == nil {
                missing.append("\(language): \(key)")
            }
        }
        #expect(missing.isEmpty, "\(missing)")
    }

    private let tiny = "openai_whisper-tiny"
    private let base = "openai_whisper-base"
    private let turbo = "openai_whisper-large-v3_turbo"

    private func cards(selected: String, firstRunPick: String) -> [String] {
        OnboardingModelChoices.cards(selected: selected, firstRunPick: firstRunPick, catalog: ModelCatalog.all).map(\.id)
    }

    @Test("the recommended card is the catalog's recommended model that can record a take")
    func recommendedCardRecords() throws {
        let recommended = try #require(OnboardingModelChoices.recommended(in: ModelCatalog.all))
        #expect(recommended.id == turbo)
        #expect(ModelCatalog.canStream(id: recommended.id, for: .take))
    }

    @Test("on a first run, card one is the first-run pick")
    func firstRunCards() {
        let pick = UserSettings.defaultModelID(configuration: unmanaged, isInstalled: { _ in false })
        #expect(cards(selected: pick, firstRunPick: pick) == [tiny, turbo])
    }

    @Test("on a small phone, card one is Whisper Small")
    func smallPhoneCards() {
        let small = UserSettings.smallPhoneModelID
        #expect(cards(selected: small, firstRunPick: small) == [small, turbo])
    }

    @Test("with the recommended model installed and picked, card one falls back to the smallest Whisper")
    func installedRecommendedCards() {
        let pick = UserSettings.defaultModelID(configuration: unmanaged, isInstalled: { $0 == "openai_whisper-large-v3_turbo" })
        #expect(pick == turbo)
        #expect(cards(selected: pick, firstRunPick: pick) == [tiny, turbo])
    }

    @Test("a model picked from More models takes card one's place")
    func sheetPickReplacesCardOne() {
        #expect(cards(selected: base, firstRunPick: tiny) == [base, turbo])
        #expect(cards(selected: turbo, firstRunPick: base) == [base, turbo])
    }

    @Test(
        "a replayed pick that can't record stays card one and stays selected",
        arguments: ["apple-speech-analyzer", "nvidia_parakeet-tdt-0.6b-v3"]
    )
    func unrecordableSelection(pick: String) {
        let shown = cards(selected: pick, firstRunPick: pick)
        #expect(shown == [pick, turbo])
        #expect(shown.first == pick)
    }

    @Test("an English-only pick sets English, and the next pick puts back the language chosen before")
    func englishOnlyRoundTrip() {
        var hold = OnboardingModelChoices.LanguageHold()
        hold.arrive(finding: "it")
        #expect(hold.language(afterPicking: "openai_whisper-tiny.en", current: "it") == "en")
        #expect(hold.language(afterPicking: tiny, current: "en") == "it")
    }

    @Test("leaving and coming back keeps the language found, unless it was changed on the page before")
    func languageAcrossVisits() {
        var hold = OnboardingModelChoices.LanguageHold()
        hold.arrive(finding: "it")
        #expect(hold.language(afterPicking: "openai_whisper-tiny.en", current: "it") == "en")
        hold.arrive(finding: "en")
        #expect(hold.language(afterPicking: tiny, current: "en") == "it")
        hold.arrive(finding: "fr")
        #expect(hold.language(afterPicking: "openai_whisper-tiny.en", current: "fr") == "en")
        #expect(hold.language(afterPicking: base, current: "en") == "fr")
        var automatic = OnboardingModelChoices.LanguageHold()
        automatic.arrive(finding: nil)
        #expect(automatic.language(afterPicking: "openai_whisper-tiny.en", current: nil) == "en")
        #expect(automatic.language(afterPicking: tiny, current: "en") == nil)
    }

    @Test("iPhone offers the Action Button, Control Center and the Lock Screen; iPad only Control Center")
    func recordAnywhereChips() {
        #expect(RecordAnywherePlace.places(for: .phone) == [.actionButton, .controlCenter, .lockScreen])
        #expect(RecordAnywherePlace.places(for: .pad) == [.controlCenter])
    }

    @Test("the welcome page names the device it runs on")
    func welcomeNamesTheDevice() throws {
        #expect(WelcomeScreen.staysOnDevice(for: .phone) == "onboarding.welcome.body.3")
        #expect(WelcomeScreen.staysOnDevice(for: .pad) == "onboarding.welcome.body.3.ipad")
        let iPad = try #require(try appStrings()["onboarding.welcome.body.3.ipad"])
        for language in ["en", "it", "es", "fr", "de"] {
            let text = iPad[language].map(StringCatalog.forms)?["other"] ?? ""
            #expect(text.contains("iPad"), "\(language): \(text)")
        }
    }
}
