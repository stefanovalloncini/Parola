#if PAROLA_KEYBOARD
import AppIntents
import SwiftUI
import WidgetKit

struct DictateControl: ControlWidget {
    struct Provider: ControlValueProvider {
        var previewValue: Bool { false }

        func currentValue() async throws -> Bool {
            DictationStore().isRunning()
        }
    }

    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: DictationShared.controlKind, provider: Provider()) { running in
            ControlWidgetButton(action: OpenDictationIntent()) {
                Label {
                    Text(running ? "Dictating" : "Dictate", tableName: "RecordingActivity")
                } icon: {
                    Image(systemName: running ? "mic.fill" : "mic")
                }
            }
        }
        .displayName(LocalizedStringResource("Dictate", table: "RecordingActivity"))
        .description(LocalizedStringResource("Start dictating with the Parola keyboard.", table: "RecordingActivity"))
    }
}
#endif
