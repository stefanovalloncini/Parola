import Testing
@testable import Parola
import ParolaCore
import ParolaTestSupport

@MainActor
@Suite("Model listing hides retired variants")
struct ModelListingTests {
    @Test("v2 and v3 are listed only when the model store reports them installed; Ultra is the Parakeet offered")
    func hiddenUnlessInstalled() {
        let none = ModelCatalog.listedVariants(isInstalled: { _ in false }).map(\.id)
        #expect(!none.contains("nvidia_parakeet-tdt-0.6b-v2"))
        #expect(!none.contains("nvidia_parakeet-tdt-0.6b-v3"))
        let grouped = ModelCatalog.groupedForPicker(isInstalled: { _ in false })
        let fastest = grouped.first { $0.0 == .fastest }?.1.map(\.id) ?? []
        #expect(fastest == ["moondream_parakeet-ultra"])
        let withV2 = ModelCatalog.groupedForPicker(isInstalled: { $0 == "nvidia_parakeet-tdt-0.6b-v2" })
        let fastestWithV2 = withV2.first { $0.0 == .fastest }?.1.map(\.id) ?? []
        #expect(fastestWithV2.contains("nvidia_parakeet-tdt-0.6b-v2"))
        let withV3 = ModelCatalog.groupedForPicker(isInstalled: { $0 == "nvidia_parakeet-tdt-0.6b-v3" })
        let fastestWithV3 = withV3.first { $0.0 == .fastest }?.1.map(\.id) ?? []
        #expect(fastestWithV3.contains("nvidia_parakeet-tdt-0.6b-v3"))
    }
}
