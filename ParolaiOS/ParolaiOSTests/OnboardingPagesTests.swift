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
