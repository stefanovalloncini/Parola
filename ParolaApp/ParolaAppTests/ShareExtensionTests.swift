import Foundation
import Testing
@testable import Parola

@Suite("Share menu extension")
struct ShareExtensionTests {
    @Test("the app carries a Share menu extension that offers itself for audio and video files")
    func embedded() throws {
        let appex = try #require(Bundle.main.builtInPlugInsURL?.appendingPathComponent("ParolaShare.appex"))
        let info = try #require(Bundle(url: appex)?.infoDictionary)
        let point = try #require(info["NSExtension"] as? [String: Any])
        #expect(point["NSExtensionPointIdentifier"] as? String == "com.apple.share-services")
        #expect(point["NSExtensionPrincipalClass"] as? String == "ParolaShare.ShareViewController")
        let attributes = try #require(point["NSExtensionAttributes"] as? [String: Any])
        let rule = try #require(attributes["NSExtensionActivationRule"] as? String)
        #expect(rule.hasPrefix("SUBQUERY(extensionItems, $item, SUBQUERY($item.attachments, $file,"))
        #expect(rule.contains("UTI-CONFORMS-TO \"public.audiovisual-content\""))
    }
}
