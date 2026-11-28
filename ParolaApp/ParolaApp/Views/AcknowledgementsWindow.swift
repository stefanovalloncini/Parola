import AppKit
import SwiftUI

enum AcknowledgementsWindowScene {
    static let id = "acknowledgements"
}

/// The bundled `Acknowledgements.txt`: the licences of the projects Parola is built on.
struct AcknowledgementsWindow: View {
    static let text: String = {
        guard let url = Bundle.main.url(forResource: "Acknowledgements", withExtension: "txt"),
              let text = try? String(contentsOf: url, encoding: .utf8) else {
            return String(localized: "The acknowledgements file is missing from this build.")
        }
        return text
    }()

    /// 110 monospaced columns and the padding around them, so a licence's lines show unwrapped.
    static let idealWidth: CGFloat = {
        let font = NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)
        return ceil(("M" as NSString).size(withAttributes: [.font: font]).width * 110) + 2 * DS.Spacing.large
    }()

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
        .frame(minWidth: 560, idealWidth: Self.idealWidth, minHeight: 420, idealHeight: 640)
        .axBranch("Acknowledgements")
    }
}
