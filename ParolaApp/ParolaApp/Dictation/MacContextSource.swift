import AppKit
import ApplicationServices
import Carbon.HIToolbox
import CoreGraphics
import Foundation
import ParolaCore
import ParolaDictation
import ScreenCaptureKit
import Vision

struct MacContextSource: DictationContextSource {
    var targetProcessID: Int32?
    var clipboardName: NSPasteboard.Name = .general

    /// Context belongs to the take's own app: what another app has selected or shows is never its context.
    nonisolated static func accepts(owner: Int32, target: Int32?) -> Bool {
        target.map { $0 == owner } ?? true
    }

    // DispatchQueue, not Task.detached: detached jobs around XPC-bridging calls (AX here)
    // have crashed twice with SIGBUS EXC_ARM_DA_ALIGN in runJobInEstablishedExecutorContext.
    func currentSelection() async -> String? {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                continuation.resume(returning: readSelectionViaAccessibility())
            }
        }
    }

    func fieldText() async -> DictationFieldText? {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                continuation.resume(returning: readFieldViaAccessibility())
            }
        }
    }

    func clipboardContents() async -> String? {
        await MainActor.run {
            PendingPasteRestores.userText(on: clipboardName)
        }
    }

    func windowOCR() async -> String? {
        do {
            let cgImage = try await captureFrontmostWindow()
            return try await recognizeText(in: cgImage)
        } catch {
            return nil
        }
    }

    /// A hung app would hold the abandoned AX thread for the system's 6 s default. The system-wide timeout is process-wide, so it keeps the HUD probe's value.
    private static let focusedElementTimeout: Float = 0.5

    /// The selection as an edit reads it, off the main thread like the other reads.
    func editSelection() async -> AXSelection {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                continuation.resume(returning: readEditSelectionViaAccessibility())
            }
        }
    }

    /// Unlike the context read, it tells a field that says nothing is selected from one Accessibility can't read, and never reads a secure field.
    private func readEditSelectionViaAccessibility() -> AXSelection {
        if IsSecureEventInputEnabled() { return .secure }
        guard AXIsProcessTrusted(), let element = focusedElementOfTarget() else { return .unknown }
        var subrole: CFTypeRef?
        if AXUIElementCopyAttributeValue(element, kAXSubroleAttribute as CFString, &subrole) == .success,
           (subrole as? String) == kAXSecureTextFieldSubrole as String {
            return .secure
        }
        var selectedText: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXSelectedTextAttribute as CFString, &selectedText) == .success,
              let value = selectedText as? String else { return .unknown }
        guard value.isEmpty else { return .text(value) }
        return Self.selectedLength(of: element) == 0 ? .none : .unknown
    }

    /// Some apps report an empty selected text for a live selection; only a zero-length range says nothing is selected.
    private static func selectedLength(of element: AXUIElement) -> Int? {
        var rangeValue: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXSelectedTextRangeAttribute as CFString, &rangeValue) == .success,
              let rangeValue, CFGetTypeID(rangeValue) == AXValueGetTypeID() else { return nil }
        var range = CFRange()
        guard AXValueGetValue(rangeValue as! AXValue, .cfRange, &range) else { return nil }
        return range.length
    }

    private func readSelectionViaAccessibility() -> String? {
        guard let axElement = focusedElementOfTarget() else { return nil }
        var selectedText: CFTypeRef?
        let textResult = AXUIElementCopyAttributeValue(
            axElement,
            kAXSelectedTextAttribute as CFString,
            &selectedText
        )
        guard textResult == .success, let value = selectedText as? String else { return nil }
        return value.isEmpty ? nil : value
    }

    private func readFieldViaAccessibility() -> DictationFieldText? {
        guard AXIsProcessTrusted(), !IsSecureEventInputEnabled(), let element = focusedElementOfTarget() else { return nil }
        var subrole: CFTypeRef?
        let isSecure = AXUIElementCopyAttributeValue(element, kAXSubroleAttribute as CFString, &subrole) == .success
            && (subrole as? String) == kAXSecureTextFieldSubrole as String
        guard !isSecure else { return nil }
        var value: CFTypeRef?
        var rangeValue: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXValueAttribute as CFString, &value) == .success,
              let text = value as? String, !text.isEmpty,
              AXUIElementCopyAttributeValue(element, kAXSelectedTextRangeAttribute as CFString, &rangeValue) == .success,
              let rangeValue, CFGetTypeID(rangeValue) == AXValueGetTypeID()
        else { return nil }
        var range = CFRange()
        guard AXValueGetValue(rangeValue as! AXValue, .cfRange, &range) else { return nil }
        return DictationFieldText.around(text, selection: (range.location, range.length), isSecure: false)
    }

    private func focusedElementOfTarget() -> AXUIElement? {
        let systemWide = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(systemWide, FocusedFieldLocator.messagingTimeout)
        var focused: CFTypeRef?
        let focusedResult = AXUIElementCopyAttributeValue(
            systemWide,
            kAXFocusedUIElementAttribute as CFString,
            &focused
        )
        guard focusedResult == .success, let element = focused else { return nil }
        let axElement = element as! AXUIElement
        AXUIElementSetMessagingTimeout(axElement, Self.focusedElementTimeout)
        var owner: pid_t = 0
        guard AXUIElementGetPid(axElement, &owner) == .success, Self.accepts(owner: owner, target: targetProcessID) else { return nil }
        return axElement
    }

    private func captureFrontmostWindow() async throws -> CGImage {
        let content = try await SCShareableContent.current
        let pid: pid_t
        if let targetProcessID {
            pid = targetProcessID
        } else if let frontmostApp = await MainActor.run(body: { NSWorkspace.shared.frontmostApplication }) {
            pid = frontmostApp.processIdentifier
        } else {
            throw ContextError.noFrontmostApp
        }
        let candidate = content.windows.first { window in
            window.owningApplication?.processID == pid
                && window.isOnScreen
                && window.frame.width > 100
                && window.frame.height > 100
        }
        guard let window = candidate else { throw ContextError.noWindow }
        let filter = SCContentFilter(desktopIndependentWindow: window)
        let config = SCStreamConfiguration()
        config.width = Int(window.frame.width)
        config.height = Int(window.frame.height)
        config.showsCursor = false
        return try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
    }

    private func recognizeText(in image: CGImage) async throws -> String? {
        try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                // Vision can report a failure through the completion AND throw from
                // perform; the box keeps the continuation to a single resume.
                let resumed = ResumeBox()
                let request = VNRecognizeTextRequest { request, error in
                    guard resumed.claim() else { return }
                    if let error {
                        continuation.resume(throwing: error)
                        return
                    }
                    guard let results = request.results as? [VNRecognizedTextObservation] else {
                        continuation.resume(returning: nil)
                        return
                    }
                    let lines = results.compactMap { $0.topCandidates(1).first?.string }
                    let joined = lines.joined(separator: "\n")
                    continuation.resume(returning: joined.isEmpty ? nil : joined)
                }
                request.recognitionLevel = .fast
                request.usesLanguageCorrection = false
                let handler = VNImageRequestHandler(cgImage: image, options: [:])
                do {
                    try handler.perform([request])
                } catch {
                    guard resumed.claim() else { return }
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    // @unchecked is safe: the only state is `taken`, guarded by the lock.
    private final class ResumeBox: @unchecked Sendable {
        private let lock = NSLock()
        private var taken = false

        func claim() -> Bool {
            lock.lock()
            defer { lock.unlock() }
            if taken { return false }
            taken = true
            return true
        }
    }

    private enum ContextError: Error {
        case noFrontmostApp
        case noWindow
    }
}
