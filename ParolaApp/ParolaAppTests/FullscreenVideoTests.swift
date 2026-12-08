import AppKit
import AVFoundation
import Foundation
import Observation
import SwiftUI
import Testing
@testable import Parola
import ParolaCore
import ParolaTestSupport

@MainActor
@Suite("Full-screen video and captions", .serialized)
struct FullscreenVideoTests {
    private static let lines = [
        TranscriptSegment(id: 0, start: 0, end: 2, text: "Hello there"),
        TranscriptSegment(id: 1, start: 2.5, end: 5, text: "General Kenobi"),
        TranscriptSegment(id: 2, start: 10, end: 12, text: "Much later"),
    ]

    @Test("the caption is the line that covers the time, held a moment into a pause, and gone before the first and after a long gap")
    func timeToLine() {
        #expect(CaptionCues.cue(at: 1, in: Self.lines)?.text == "Hello there")
        #expect(CaptionCues.cue(at: 3, in: Self.lines)?.text == "General Kenobi")
        #expect(CaptionCues.cue(at: 2.2, in: Self.lines)?.text == "Hello there")
        #expect(CaptionCues.cue(at: 6, in: Self.lines)?.text == "General Kenobi")
        #expect(CaptionCues.cue(at: 7, in: Self.lines) == nil)
        #expect(CaptionCues.cue(at: 11, in: Self.lines)?.segmentID == 2)
        #expect(CaptionCues.cue(at: -1, in: Self.lines) == nil)
        #expect(CaptionCues.cue(at: 3, in: Self.lines, hint: 0)?.segmentID == 1)
        #expect(CaptionCues.cue(at: 3, in: Self.lines, hint: 9)?.segmentID == 1)
        #expect(CaptionCues.cue(at: 3, in: []) == nil)
    }

    @Test("with a translation shown, the caption is the line's translation; a line without one keeps its own words")
    func translationChoice() {
        let translation = [1: "Generale Kenobi", 0: "   "]
        #expect(CaptionCues.cue(at: 3, in: Self.lines, translation: translation)?.text == "Generale Kenobi")
        #expect(CaptionCues.cue(at: 1, in: Self.lines, translation: translation)?.text == "Hello there")
        #expect(CaptionCues.cue(at: 11, in: Self.lines, translation: translation)?.text == "Much later")
    }

    @Test("a long line is cut into captions of two lines at most, timed through the line in order")
    func twoLineCap() throws {
        let text = (1...40).map { "word\($0)" }.joined(separator: " ")
        let segment = TranscriptSegment(id: 7, start: 100, end: 120, text: text)
        let cues = CaptionCues.cues(for: segment)
        #expect(cues.count > 1)
        for cue in cues {
            let lines = cue.text.split(separator: "\n")
            #expect(lines.count <= 2, "\(cue.text)")
            #expect(cue.text.replacingOccurrences(of: "\n", with: " ").count <= 2 * CaptionCues.lineLength)
        }
        #expect(cues.map { $0.text.replacingOccurrences(of: "\n", with: " ") }.joined(separator: " ") == text)
        #expect(cues.first?.start == 100)
        #expect(cues.last?.end == 120)
        #expect(zip(cues, cues.dropFirst()).allSatisfy { $0.end == $1.start && $0.start < $1.start })
        let middle = try #require(CaptionCues.cue(at: 110, in: [segment]))
        #expect(cues.contains(middle) && middle != cues.first)

        let short = CaptionCues.cues(for: TranscriptSegment(id: 8, start: 0, end: 1, text: "A short line that fits on one"))
        #expect(short.map(\.text) == ["A short line that fits on one"])
    }

    @Test("a cut follows the spoken word when the line has word timings")
    func cutsAtSpokenWords() {
        let words = (0..<30).map { WordTiming(id: "9-\($0)", word: "spoken\($0)", start: Double($0), end: Double($0) + 0.9, probability: 1) }
        let segment = TranscriptSegment(id: 9, start: 0, end: 30, text: words.map(\.word).joined(separator: " "), words: words)
        let cues = CaptionCues.cues(for: segment)
        #expect(cues.count > 1)
        let secondFirstWord = cues[1].text.split(whereSeparator: \.isWhitespace).first.map(String.init)
        let spoken = words.first { $0.word == secondFirstWord }
        #expect(cues[1].start == spoken?.start)
    }

    @Test("the caption feed publishes on a change of caption, not on every tick of the clock")
    func feedChangesPerLine() {
        let playback = TranscriptPlayback()
        playback.segments = Self.lines
        let feed = CaptionFeed()
        feed.attach(playback) { nil }
        defer { feed.detach() }
        #expect(feed.cue?.segmentID == 0)

        let changes = ChangeCount()
        withObservationTracking { _ = feed.cue } onChange: { changes.bump() }
        for t in stride(from: 0.2, through: 1.8, by: 0.2) { playback.currentTime = t }
        #expect(changes.value == 0)
        playback.currentTime = 3
        #expect(changes.value == 1)
        #expect(feed.cue?.segmentID == 1)
        #expect(playback.clockWatcherCount == 1)
        feed.detach()
        #expect(playback.clockWatcherCount == 0)
    }

    @Test("full-screen keys: Space, the arrows, Esc and ⌃⌘F, M only where flags can go, C, ⌃⌘C, and the speed keys")
    func keys() {
        func key(_ code: UInt16, _ mods: NSEvent.ModifierFlags = [], _ chars: String? = nil, repeats: Bool = false, flag: Bool = true) -> FullscreenVideoKey? {
            FullscreenVideoKeys.action(keyCode: code, modifiers: mods, characters: chars, isRepeat: repeats, canFlag: flag)
        }
        #expect(key(49, [], " ") == .togglePlayPause)
        #expect(key(49, [], " ", repeats: true) == .swallowRepeat)
        #expect(key(123) == .skipBack)
        #expect(key(124) == .skipForward)
        #expect(key(123, [.command]) == .skipBack)
        #expect(key(124, [.command, .option]) == .nextFlag)
        #expect(key(123, [.command, .option]) == .previousFlag)
        #expect(key(53) == .exit)
        #expect(key(3, [.command, .control], "f") == .exit)
        #expect(key(8, [.command, .control], "\u{3}") == .copyTime)
        #expect(key(46, [], "m") == .addFlag)
        #expect(key(46, [], "m", repeats: true) == .swallowRepeat)
        #expect(key(46, [], "m", flag: false) == nil)
        #expect(key(46, [.command], "m") == nil)
        #expect(key(8, [], "c") == .toggleCaptions)
        #expect(key(47, [.shift], ">") == .faster)
        #expect(key(43, [.shift], "<") == .slower)
        #expect(key(0, [], "a") == nil)
        #expect(key(12, [.command], "q") == nil)
    }

    @Test("the badge says a flag was added and at what time, in Italian too")
    func flagBadgeText() throws {
        #expect(VideoBadge(kind: .flagAdded, time: 754.6).text() == "Flag added · 12:34")
        #expect(VideoBadge(kind: .flagAdded, time: 3723).text() == "Flag added · 1:02:03")
        let path = try #require(Bundle.main.path(forResource: "it", ofType: "lproj"))
        let it = try #require(Bundle(path: path))
        #expect(VideoBadge(kind: .flagAdded, time: 0).text(bundle: it) == "Bandiera aggiunta · 00:00")
    }

    @Test("an entry that takes no flags gets none in full screen, and no badge says otherwise")
    func refusedFlagShowsNoBadge() throws {
        let model = videoModel("fullscreen-no-flag")
        model.enterFullscreenVideo()
        defer { model.exitFullscreenVideo() }
        let window = try #require(model.fullscreenVideo.window)
        let m = try #require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
            context: nil, characters: "m", charactersIgnoringModifiers: "m", isARepeat: false, keyCode: 46
        ))
        #expect(!model.canAddFlags)
        _ = PlaybackKeyMonitor.route(m, window: window, model: model)
        model.addFlagAtPlayhead()
        #expect(model.fullscreenVideo.badge == nil)
    }

    @Test("a copy in full screen shows its badge with the time it copied, in Italian too")
    func copyBadge() throws {
        let model = videoModel("fullscreen-copy")
        model.enterFullscreenVideo()
        defer { model.exitFullscreenVideo() }
        let pasteboard = NSPasteboard(name: NSPasteboard.Name("parola-fullscreen-copy-\(UUID().uuidString)"))
        defer { pasteboard.releaseGlobally() }
        model.copyTime(of: model.playback, pasteboard: pasteboard)
        let badge = try #require(model.fullscreenVideo.badge)
        #expect(badge.kind == .copied)
        #expect(badge.text() == "Copied " + (pasteboard.string(forType: .string) ?? "?"))
        #expect(VideoBadge(kind: .copied, time: 754).text() == "Copied 12:34")
        let path = try #require(Bundle.main.path(forResource: "it", ofType: "lproj"))
        let it = try #require(Bundle(path: path))
        #expect(VideoBadge(kind: .copied, time: 3723).text(bundle: it) == "Copiato 1:02:03")
    }

    @Test("a line written without spaces is cut by its characters, each caption two lines at most")
    func linesWithoutSpaces() {
        let text = String(repeating: "今日は新しい製品について話します。", count: 6)
        let cues = CaptionCues.cues(for: TranscriptSegment(id: 3, start: 0, end: 30, text: text))
        #expect(cues.count > 1)
        for cue in cues {
            let lines = cue.text.split(separator: "\n")
            #expect(lines.count <= 2)
            #expect(lines.allSatisfy { CaptionCues.width(String($0)) <= CaptionCues.lineLength })
            #expect(!cue.text.contains(" "))
        }
        #expect(cues.map { $0.text.replacingOccurrences(of: "\n", with: "") }.joined() == text)
    }

    @Test("one hide timer at a time: a timer cancelled by a reset never clears the next one")
    func oneHideTimer() async {
        let chrome = FullscreenChrome()
        chrome.hideDelay = .seconds(3600)
        chrome.isPlaying = { false }
        chrome.noteActivity()
        chrome.reset()
        chrome.noteActivity()
        for _ in 0..<5 { await Task.yield() }
        #expect(chrome.hasHideTimer)
        chrome.reset()
        chrome.hideDelay = .milliseconds(50)
        chrome.noteActivity()
        _ = await waitUntil { !chrome.hasHideTimer }
        #expect(chrome.controlsShown, "paused, the controls stay")
    }

    private func videoModel(_ label: String) -> AppModel {
        let model = EntryWindowTestSupport.makeModel(label)
        model.transcript = Transcript(segments: Self.lines, language: "en", modelName: "stub")
        model.player = AVPlayer()
        model.hasVideo = true
        return model
    }

    @Test("entering opens the video's own window; Esc leaves it, and the player keeps its place and its pause")
    func entryAndExit() async throws {
        let model = videoModel("fullscreen-enter")
        model.playback.currentTime = 3.5
        #expect(model.canEnterFullscreenVideo)
        let watchers = model.playback.clockWatcherCount

        model.enterFullscreenVideo()
        let window = try #require(model.fullscreenVideo.window)
        window.contentView?.layoutSubtreeIfNeeded()
        let watching = await waitUntil { model.playback.clockWatcherCount > watchers }
        #expect(watching, "the full-screen caption follows the clock")
        model.enterFullscreenVideo()
        #expect(model.fullscreenVideo.window === window)
        #expect(model.fullscreenVideo.isShown)
        #expect(!model.canEnterFullscreenVideo)
        #expect(model.fullscreenVideo.chrome.controlsShown)

        let esc = try #require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
            context: nil, characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53
        ))
        #expect(PlaybackKeyMonitor.route(esc, window: window, model: model) == nil)
        #expect(!model.fullscreenVideo.isShown)
        #expect(model.fullscreenVideo.window == nil)
        #expect(!window.isVisible)
        #expect(model.playback.currentTime == 3.5)
        #expect(!model.playback.isPlaying)
        #expect(model.canEnterFullscreenVideo)
        let unwatched = await waitUntil { model.playback.clockWatcherCount == watchers }
        #expect(unwatched, "a closed full screen leaves no caption on the clock")
    }

    @Test("no video, no full screen: audio alone or no player leaves the command off")
    func needsVideo() {
        let model = videoModel("fullscreen-audio")
        model.hasVideo = false
        model.enterFullscreenVideo()
        #expect(!model.fullscreenVideo.isShown)
        model.hasVideo = true
        model.player = nil
        model.enterFullscreenVideo()
        #expect(!model.fullscreenVideo.isShown)
    }

    @Test("losing the video while full screen goes back to the main window")
    func losingTheVideoExits() async throws {
        let model = videoModel("fullscreen-lost")
        model.enterFullscreenVideo()
        let window = try #require(model.fullscreenVideo.window)
        window.contentView?.layoutSubtreeIfNeeded()
        model.hasVideo = false
        let left = await waitUntil { !model.fullscreenVideo.isShown }
        #expect(left)
    }

    @Test("View ▸ Enter Full Screen Video holds ⌃⌘F only while a video can go full screen and the main window is not full screen itself")
    func viewMenu() throws {
        let model = videoModel("fullscreen-menu")
        func item() -> NSMenuItem? {
            let menu = NSHostingMenu(rootView: ViewCommands(model: model))
            menu.update()
            return menu.items.first { $0.title == "Enter Full Screen Video" }
        }
        model.route = .transcript
        #expect(model.mainTranscriptCommandsEnabled)
        let on = try #require(item())
        #expect(on.isEnabled)
        #expect(on.keyEquivalent == "f")
        #expect(on.keyEquivalentModifierMask == [.command, .control])

        let fullScreenMain = FullScreenWindow(contentRect: .zero, styleMask: [.titled], backing: .buffered, defer: true)
        model.mainWindow = fullScreenMain
        let kept = try #require(item())
        #expect(kept.isEnabled)
        #expect(kept.keyEquivalent.isEmpty, "a main window in full screen keeps ⌃⌘F for its own Exit Full Screen")
        model.mainWindow = nil

        model.hasVideo = false
        let off = try #require(item())
        #expect(!off.isEnabled)
        #expect(off.keyEquivalent.isEmpty)
    }

    @Test("a View menu kept across the main window's own full screen gives ⌃⌘F up on the way in and takes it back on the way out")
    func liveViewMenuFollowsMainWindowFullScreen() async throws {
        let model = videoModel("fullscreen-menu-live")
        model.route = .transcript
        let main = FlippableFullScreenWindow(contentRect: .zero, styleMask: [.titled], backing: .buffered, defer: true)
        model.mainWindow = main
        let menu = NSHostingMenu(rootView: ViewCommands(model: model))
        func key() -> String? {
            menu.update()
            return menu.items.first { $0.title == "Enter Full Screen Video" }?.keyEquivalent
        }
        #expect(key() == "f")

        main.inFullScreen = true
        NotificationCenter.default.post(name: NSWindow.didEnterFullScreenNotification, object: main)
        let gaveUp = await waitUntil { key()?.isEmpty == true }
        #expect(gaveUp, "the same menu leaves ⌃⌘F to the main window's Exit Full Screen")

        main.inFullScreen = false
        NotificationCenter.default.post(name: NSWindow.didExitFullScreenNotification, object: main)
        let tookBack = await waitUntil { key() == "f" }
        #expect(tookBack)
        model.mainWindow = nil
    }

    @Test("Undo in the full-screen window takes back a flag added there: both windows share the main window's undo stack")
    func fullScreenSharesTheUndoStack() throws {
        let model = videoModel("fullscreen-undo")
        let undo = UndoManager()
        undo.groupsByEvent = false
        model.undoManager = undo
        model.enterFullscreenVideo()
        defer { model.exitFullscreenVideo() }
        let window = try #require(model.fullscreenVideo.window)
        #expect(window.undoManager === undo)
    }
}

// @unchecked: the count sits behind its own lock.
private final class ChangeCount: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0

    var value: Int { lock.withLock { count } }

    func bump() { lock.withLock { count += 1 } }
}

private final class FullScreenWindow: NSWindow {
    override var styleMask: NSWindow.StyleMask {
        get { super.styleMask.union(.fullScreen) }
        set { super.styleMask = newValue }
    }
}

private final class FlippableFullScreenWindow: NSWindow {
    var inFullScreen = false

    override var styleMask: NSWindow.StyleMask {
        get { inFullScreen ? super.styleMask.union(.fullScreen) : super.styleMask }
        set { super.styleMask = newValue }
    }
}
