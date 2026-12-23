import SwiftUI
import ParolaCore
import ParolaDictation

struct DictationModeRow: View {
    @Binding var selectedID: String

    var body: some View {
        Picker("Cleanup style", selection: $selectedID) {
            Text("Fits the app").tag(DictationModePreset.fitsAppID)
            Divider()
            ForEach(DictationModePreset.builtIns) { preset in
                Text(LocalizedStringKey(preset.name)).tag(preset.promptID?.uuidString ?? "")
            }
        }
        .labelsHidden()
        .pickerStyle(.menu)
        .frame(width: 200, alignment: .trailing)
        .axLeaf("Dictation.Picker.CleanupStyle")
    }
}
