import AppKit
import Carbon.HIToolbox
import SwiftUI

struct MouseButtonRecorder: View {
    @Binding var buttonNumber: Int
    var onRecordingChanged: ((Bool) -> Void)? = nil
    @State private var recording = false
    @State private var monitor: Any?

    private var isSet: Bool { DictationMouseButton.isUsable(buttonNumber) }

    var body: some View {
        HStack(spacing: 6) {
            Button {
                if recording { stop() } else { start() }
            } label: {
                if recording {
                    Text("Click a mouse button…")
                } else if isSet {
                    Text(verbatim: DictationMouseButton.displayName(buttonNumber))
                } else {
                    Text("Use Mouse Button…")
                }
            }
            .axLeaf("Shortcuts.Button.RecordMouseButton")
            if isSet, !recording {
                Button {
                    buttonNumber = DictationMouseButton.none
                } label: {
                    Image(systemName: "xmark.circle.fill")
                }
                .buttonStyle(.borderless)
                .foregroundStyle(.secondary)
                .help("Stop using the mouse button")
                .accessibilityLabel(Text("Stop using the mouse button"))
                .axLeaf("Shortcuts.Button.ClearMouseButton")
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification)) { _ in stop() }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification)) { _ in stop() }
        .onDisappear { stop() }
    }

    private func start() {
        guard !recording else { return }
        recording = true
        CarbonHotkeyRegistry.shared.suspend()
        onRecordingChanged?(true)
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.otherMouseDown, .keyDown]) { event in
            if event.type == .keyDown {
                guard event.keyCode == UInt16(kVK_Escape) else { return event }
                stop()
                return nil
            }
            guard DictationMouseButton.isUsable(event.buttonNumber) else { return event }
            buttonNumber = event.buttonNumber
            stop()
            return nil
        }
    }

    private func stop() {
        if let monitor {
            NSEvent.removeMonitor(monitor)
            self.monitor = nil
        }
        guard recording else { return }
        recording = false
        CarbonHotkeyRegistry.shared.resume()
        onRecordingChanged?(false)
    }
}
