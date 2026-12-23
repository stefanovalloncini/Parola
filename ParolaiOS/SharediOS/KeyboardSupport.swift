/// Whether this build has the keyboard and the dictation that comes with it: `PAROLA_KEYBOARD` in `project.yml` decides.
enum KeyboardSupport {
    #if PAROLA_KEYBOARD
    static let isIncluded = true
    #else
    static let isIncluded = false
    #endif
}
