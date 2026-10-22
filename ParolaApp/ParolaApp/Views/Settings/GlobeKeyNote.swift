import SwiftUI

/// Under the activation key row: with Fn as the key, macOS acts on the Globe key too until it is set to Do Nothing.
struct GlobeKeyNote: View {
    let axID: String
    @Environment(AppModel.self) private var model

    var body: some View {
        if model.dictationLoneKey == .function, model.dictationPermissions.macActsOnGlobeKey {
            LabeledContent {
                Button("Open Keyboard Settings…") {
                    model.dictationPermissions.openKeyboardSettings()
                }
                .axLeaf(axID)
            } label: {
                SettingsWarning(String(localized: "macOS also uses this key. In System Settings → Keyboard, set “Press 🌐︎ key to” to “Do Nothing”."))
            }
        }
    }
}
