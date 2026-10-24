import Carbon.HIToolbox
import Foundation

/// The language of the keyboard layout in use, which a dictation take can start from.
enum KeyboardLanguage {
    /// The first language an input source lists, cut to its language code: `it-IT` becomes `it`, `zh-Hans` becomes `zh`. `und`, the code for no language, gives nil.
    nonisolated static func code(from languages: [String]) -> String? {
        guard let first = languages.first,
              let code = first.split(whereSeparator: { $0 == "-" || $0 == "_" }).first?.lowercased(),
              code != "und"
        else { return nil }
        return code
    }

    /// Read on the main actor: TIS asserts the main thread on recent macOS. An input source that lists no language, such as the emoji picker, gives nil.
    @MainActor
    static func current() -> String? {
        guard let source = TISCopyCurrentKeyboardInputSource()?.takeRetainedValue(),
              let property = TISGetInputSourceProperty(source, kTISPropertyInputSourceLanguages)
        else { return nil }
        let languages = Unmanaged<CFArray>.fromOpaque(property).takeUnretainedValue() as? [String] ?? []
        return code(from: languages)
    }
}
