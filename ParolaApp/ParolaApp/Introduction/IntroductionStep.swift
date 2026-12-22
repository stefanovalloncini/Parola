import Foundation

/// The introduction's two halves: the mark on its own, then the voice being written down.
enum IntroductionStep: String, CaseIterable, Sendable {
    case hello
    case transcribe
}
