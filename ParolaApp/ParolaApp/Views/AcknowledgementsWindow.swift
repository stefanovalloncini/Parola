import SwiftUI

enum AcknowledgementsWindowScene {
    static let id = "acknowledgements"
}

/// The bundled `Acknowledgements.txt`: the licences of the projects Parola is built on.
struct AcknowledgementsWindow: View {
    static var text: String {
        guard let url = Bundle.main.url(forResource: "Acknowledgements", withExtension: "txt"),
              let text = try? String(contentsOf: url, encoding: .utf8) else {
            return String(localized: "The acknowledgements file is missing from this build.")
        }
        return text
    }

    var body: some View {
        ScrollView {
            Text(verbatim: Self.text)
                .font(DS.Font.mono)
                .foregroundStyle(DS.Color.primaryText)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(DS.Spacing.large)
                .axLeaf("Acknowledgements.Text")
        }
        .frame(minWidth: 560, idealWidth: 620, minHeight: 420, idealHeight: 640)
        .axBranch("Acknowledgements")
    }
}
