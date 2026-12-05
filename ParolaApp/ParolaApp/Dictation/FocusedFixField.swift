import ApplicationServices
import Carbon.HIToolbox
import Foundation
import ParolaDictation

/// The element that had focus in the take's app on the first read; later reads say `.left` once focus is anywhere else.
final class FocusedFixField: FixWatchField, @unchecked Sendable {
    // @unchecked is safe: `element` is only touched on `queue`, which is serial.
    private let processID: Int32
    private let queue = DispatchQueue(label: "app.parola.dictation.fixwatch", qos: .utility)
    private var element: AXUIElement?

    /// A field longer than this is a document, and reading it twice a second would cost the app too much.
    private static let lengthLimit = 100_000

    init(processID: Int32) {
        self.processID = processID
    }

    // DispatchQueue, not a detached task: see MacContextSource on AX calls from detached jobs.
    func read() async -> FixFieldReading {
        await withCheckedContinuation { continuation in
            queue.async { continuation.resume(returning: self.readNow()) }
        }
    }

    private func readNow() -> FixFieldReading {
        if IsSecureEventInputEnabled() { return .secure }
        guard AXIsProcessTrusted(), let focused = Self.focusedElement() else { return .left }
        if let element {
            guard CFEqual(element, focused) else { return .left }
        } else {
            var owner: pid_t = 0
            guard AXUIElementGetPid(focused, &owner) == .success, owner == processID else { return .left }
            element = focused
        }
        var subrole: CFTypeRef?
        if AXUIElementCopyAttributeValue(focused, kAXSubroleAttribute as CFString, &subrole) == .success,
           (subrole as? String) == kAXSecureTextFieldSubrole as String {
            return .secure
        }
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(focused, kAXValueAttribute as CFString, &value) == .success,
              let text = value as? String, text.utf16.count <= Self.lengthLimit else { return .left }
        return .text(text, caret: Self.caret(of: focused))
    }

    private static func caret(of element: AXUIElement) -> Int? {
        var rangeValue: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXSelectedTextRangeAttribute as CFString, &rangeValue) == .success,
              let rangeValue, CFGetTypeID(rangeValue) == AXValueGetTypeID() else { return nil }
        var range = CFRange()
        guard AXValueGetValue(rangeValue as! AXValue, .cfRange, &range) else { return nil }
        return range.location + range.length
    }

    private static func focusedElement() -> AXUIElement? {
        let systemWide = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(systemWide, FocusedFieldLocator.messagingTimeout)
        var ref: CFTypeRef?
        guard AXUIElementCopyAttributeValue(systemWide, kAXFocusedUIElementAttribute as CFString, &ref) == .success,
              let ref, CFGetTypeID(ref) == AXUIElementGetTypeID() else { return nil }
        let element = ref as! AXUIElement
        AXUIElementSetMessagingTimeout(element, FocusedFieldLocator.messagingTimeout)
        return element
    }
}
