import SwiftUI

/// The bundled `Acknowledgements.txt`: the licences of the projects the iPhone and iPad app is built on.
struct AcknowledgementsView: View {
    private static let text: String = {
        guard let url = Bundle.main.url(forResource: "Acknowledgements", withExtension: "txt"),
              let text = try? String(contentsOf: url, encoding: .utf8) else {
            return String(localized: "The acknowledgements file is missing from this build.")
        }
        // The file's rules are wider than the page and would wrap.
        return text.replacing(#/(?m)^-{10,}$/#, with: "———")
    }()

    var body: some View {
        ScrollView {
            Text(verbatim: Self.text)
                .font(.footnote)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(DS.Layout.screenMargin)
        }
    }
}
