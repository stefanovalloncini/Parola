import Foundation
import Testing
@testable import ParolaCore

@Suite("App variant")
struct AppVariantTests {
    @Test("only the dev value makes Parola Dev")
    func readsInfoValue() {
        #expect(AppVariant(infoValue: "dev") == .dev)
        #expect(AppVariant(infoValue: nil) == .standard)
        #expect(AppVariant(infoValue: "standard") == .standard)
        #expect(AppVariant(infoValue: "") == .standard)
        #expect(AppVariant(infoValue: "$(PAROLA_VARIANT)") == .standard)
    }

    @Test("Parola keeps its folder, scheme and keychain services")
    func standardKeepsItsPlaces() {
        let standard = AppVariant.standard
        #expect(standard.applicationSupport == URL.applicationSupportDirectory.appending(path: "Parola", directoryHint: .isDirectory))
        #expect(standard.urlScheme == "parola")
        #expect(standard.keychainService("app.parola.cloudllm") == "app.parola.cloudllm")
    }

    @Test("Parola Dev shares nothing with Parola")
    func devSharesNothing() {
        let dev = AppVariant.dev
        let standard = AppVariant.standard
        #expect(dev.applicationSupport != standard.applicationSupport)
        #expect(!dev.applicationSupport.path.hasPrefix(standard.applicationSupport.path + "/"))
        #expect(dev.name != standard.name)
        #expect(dev.urlScheme != standard.urlScheme)
        for service in ["app.parola.cloudllm", "app.parola.delivery"] {
            #expect(dev.keychainService(service) != standard.keychainService(service))
        }
    }
}
