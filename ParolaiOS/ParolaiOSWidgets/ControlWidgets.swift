import AppIntents
import ParolaCore
import SwiftUI
import WidgetKit

struct ParolaLiveCaptionsControl: ControlWidget {
    struct Provider: ControlValueProvider {
        var previewValue: Bool { false }

        func currentValue() async throws -> Bool {
            WidgetSnapshotStore.read()?.liveCaptionsOn ?? false
        }
    }

    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: "com.parola.LiveCaptionsControl", provider: Provider()) { isOn in
            ControlWidgetToggle("Live Captions", isOn: isOn, action: SetLiveCaptionsIntent()) { isOn in
                Label(isOn ? "On" : "Off", systemImage: "captions.bubble")
            }
        }
        .displayName("Live Captions")
        .description("Turn live captions on or off.")
    }
}

struct ParolaOpenLastControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: "com.parola.OpenLastControl") {
            ControlWidgetButton(action: OpenLastTranscriptIntent()) {
                Label("Open Last", systemImage: "doc.text")
            }
        }
        .displayName("Open Last Transcript")
        .description("Open your most recent transcript.")
    }
}
