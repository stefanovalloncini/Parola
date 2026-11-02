import AppIntents
import SwiftUI
import WidgetKit

struct RecordControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: RecordingShared.controlKind, provider: Provider()) { isRecording in
            ControlWidgetToggle(
                isOn: isRecording,
                action: RecordControlIntent()
            ) {
                Text("Record", tableName: "RecordingActivity")
            } valueLabel: { on in
                Label {
                    Text(on ? "Stop" : "Record", tableName: "RecordingActivity")
                } icon: {
                    Image(systemName: on ? "stop.fill" : "mic.fill")
                }
            }
        }
        .displayName(LocalizedStringResource("Record", table: "RecordingActivity"))
        .description(LocalizedStringResource("Start or stop a Parola recording.", table: "RecordingActivity"))
    }
}

extension RecordControl {
    struct Provider: ControlValueProvider {
        var previewValue: Bool { false }

        func currentValue() async throws -> Bool {
            RecordingShared.isRecording
        }
    }
}
