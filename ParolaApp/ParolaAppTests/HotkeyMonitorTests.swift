import AppKit
import Carbon.HIToolbox
import os
import Testing
@testable import Parola
import ParolaDictation
import ParolaTestSupport

@MainActor
private final class FakeBackend: CarbonHotkeyBackend {
    var registered: [UInt32: CarbonHotkeyKey] = [:]
    var registerCalls = 0
    var refuseWith: OSStatus?

    func register(_ key: CarbonHotkeyKey, id: UInt32) -> OSStatus {
        registerCalls += 1
        if let refuseWith { return refuseWith }
        registered[id] = key
        return noErr
    }

    func unregister(id: UInt32) { registered[id] = nil }
}

@MainActor
final class FakeFallback: HotkeyFallbackSource {
    var installs: [UInt16] = []
    var removals = 0
    var handlers: [@MainActor (FallbackKeyEvent) -> Void] = []

    func install(keyCode: UInt16, handler: @escaping @MainActor (FallbackKeyEvent) -> Void) -> [Any] {
        installs.append(keyCode)
        handlers.append(handler)
        return [1]
    }

    func remove(_ tokens: [Any]) {
        removals += tokens.count
        handlers = []
    }

    func send(down: Bool, flags: NSEvent.ModifierFlags, isRepeat: Bool = false) {
        for handler in handlers { handler(FallbackKeyEvent(isDown: down, isRepeat: isRepeat, flags: flags)) }
    }
}

@MainActor
private final class FakeLoneSource: LoneModifierEventSource {
    var installs = 0
    var removals = 0
    private var handler: (@MainActor (LoneModifierPress.Input) -> Void)?

    func install(key: LoneModifierKey, handler: @escaping @MainActor (LoneModifierPress.Input) -> Void) -> [Any] {
        installs += 1
        self.handler = handler
        return [key]
    }

    func remove(_ tokens: [Any]) {
        removals += tokens.count
        handler = nil
    }

    func send(_ input: LoneModifierPress.Input) { handler?(input) }
}

private actor ArmGate {
    private var isOpen = false
    private var waiting: [CheckedContinuation<Void, Never>] = []

    func wait() async {
        if isOpen { return }
        await withCheckedContinuation { waiting.append($0) }
    }

    func open() {
        isOpen = true
        for continuation in waiting { continuation.resume() }
        waiting = []
    }
}

private final class TimedLog: Sendable {
    private let items = OSAllocatedUnfairLock<[(event: HotkeyEvent, at: Date)]>(initialState: [])
    func append(_ event: HotkeyEvent, at: Date) { items.withLock { $0.append((event, at)) } }
    var events: [HotkeyEvent] { items.withLock { $0.map(\.event) } }
    var times: [Date] { items.withLock { $0.map(\.at) } }
}

private final class HeldKey: @unchecked Sendable {
    private let lock = NSLock()
    private var down = true
    private var reads = 0
    var readCount: Int { lock.withLock { reads } }
    var isDown: Bool { lock.withLock { reads += 1; return down } }
    func lift() { lock.withLock { down = false } }
}

private final class EventLog: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [HotkeyEvent] = []
    func append(_ event: HotkeyEvent) { lock.withLock { items.append(event) } }
    var all: [HotkeyEvent] { lock.withLock { items } }
}

@MainActor
@Suite("Carbon hotkeys")
struct HotkeyMonitorTests {
    private func makeMonitor(
        _ backend: FakeBackend, registry: CarbonHotkeyRegistry, code: Int = kVK_F5, mods: NSEvent.ModifierFlags = [],
        fallback: FakeFallback = FakeFallback()
    ) -> GlobalHotkeyMonitor {
        GlobalHotkeyMonitor(keyCode: code, modifiers: mods, registry: registry, fallbackSource: fallback)
    }

    @Test("only the four Carbon modifiers survive; function, numpad and caps lock are dropped")
    func modifierMapping() {
        let key = CarbonHotkeyKey(
            keyCode: kVK_F5, modifiers: [.command, .option, .function, .numericPad, .capsLock]
        )
        #expect(key.modifiers == UInt32(cmdKey | optionKey))
        #expect(CarbonHotkeyKey(keyCode: 15, modifiers: [.control, .shift]).modifiers == UInt32(controlKey | shiftKey))
    }

    @Test("nothing is registered until a monitor starts, and stop releases it")
    func registersOnStartOnly() async {
        let backend = FakeBackend()
        let registry = CarbonHotkeyRegistry(backend: backend)
        let monitor = makeMonitor(backend, registry: registry)
        #expect(backend.registered.isEmpty)
        await monitor.start { _ in }
        #expect(backend.registered.count == 1)
        #expect(backend.registered.values.first == CarbonHotkeyKey(keyCode: kVK_F5, modifiers: []))
        await monitor.stop()
        #expect(backend.registered.isEmpty)
    }

    @Test("press and release reach the handler once; key repeat and a stray release do not")
    func pressHoldRelease() async {
        let backend = FakeBackend()
        let registry = CarbonHotkeyRegistry(backend: backend)
        let monitor = makeMonitor(backend, registry: registry)
        let log = EventLog()
        await monitor.start { log.append($0) }
        let id = backend.registered.keys.first!
        registry.deliver(id: id, event: .release)
        registry.deliver(id: id, event: .press)
        registry.deliver(id: id, event: .press)
        registry.deliver(id: id, event: .release)
        registry.deliver(id: id, event: .release)
        #expect(log.all == [.press, .release])
    }

    @Test("two monitors on one combination share a single registration and both hear it")
    func sharedRegistration() async {
        let backend = FakeBackend()
        let registry = CarbonHotkeyRegistry(backend: backend)
        let first = makeMonitor(backend, registry: registry, code: 15, mods: [.control, .option, .command])
        let second = makeMonitor(backend, registry: registry, code: 15, mods: [.control, .option, .command])
        let log1 = EventLog()
        let log2 = EventLog()
        await first.start { log1.append($0) }
        await second.start { log2.append($0) }
        #expect(backend.registered.count == 1)
        registry.deliver(id: backend.registered.keys.first!, event: .press)
        #expect(log1.all == [.press] && log2.all == [.press])
        await first.stop()
        #expect(backend.registered.count == 1)
        await second.stop()
        #expect(backend.registered.isEmpty)
    }

    @Test("restarting a monitor replaces its registration")
    func restartDoesNotLeak() async {
        let backend = FakeBackend()
        let registry = CarbonHotkeyRegistry(backend: backend)
        let monitor = makeMonitor(backend, registry: registry)
        await monitor.start { _ in }
        await monitor.start { _ in }
        #expect(backend.registered.count == 1)
        #expect(registry.registrationCount == 1)
    }

    @Test("a combination the system refuses is reported, logged and served by the fallback")
    func refusedByTheSystem() async {
        let backend = FakeBackend()
        backend.refuseWith = -9878
        let registry = CarbonHotkeyRegistry(backend: backend)
        let fallback = FakeFallback()
        let monitor = makeMonitor(backend, registry: registry, code: kVK_ANSI_D, mods: [.control], fallback: fallback)
        let log = EventLog()
        await monitor.start { log.append($0) }
        #expect(!monitor.isRegistered)
        #expect(fallback.installs == [UInt16(kVK_ANSI_D)])
        #expect(registry.health.isRefused(keyCode: kVK_ANSI_D, modifiers: [.control]))
        fallback.send(down: true, flags: [.control])
        fallback.send(down: true, flags: [.control], isRepeat: true)
        fallback.send(down: false, flags: [])
        #expect(log.all == [.press, .release])
        await monitor.stop()
        #expect(fallback.removals == 1)
        #expect(!registry.health.isRefused(keyCode: kVK_ANSI_D, modifiers: [.control]))
    }

    @Test("a combination the system refuses on resume is reported and served by the fallback")
    func refusedOnResume() async {
        let backend = FakeBackend()
        let registry = CarbonHotkeyRegistry(backend: backend)
        let fallback = FakeFallback()
        let monitor = makeMonitor(backend, registry: registry, code: kVK_ANSI_D, mods: [.control], fallback: fallback)
        let log = EventLog()
        await monitor.start { log.append($0) }
        #expect(monitor.isRegistered)
        #expect(!monitor.hasFallback)

        registry.suspend()
        backend.refuseWith = -9878
        registry.resume()

        #expect(!monitor.isRegistered)
        #expect(monitor.hasFallback)
        #expect(fallback.installs == [UInt16(kVK_ANSI_D)])
        #expect(registry.health.refusal(keyCode: kVK_ANSI_D, modifiers: [.control]) == .bySystem)
        fallback.send(down: true, flags: [.control])
        fallback.send(down: false, flags: [])
        #expect(log.all == [.press, .release])
        await monitor.stop()
        #expect(fallback.removals == 1)
    }

    @Test("an option-only combination is never handed to Carbon and is served by the fallback")
    func optionOnlyUsesFallback() async {
        for mods: NSEvent.ModifierFlags in [[.option], [.option, .shift]] {
            let backend = FakeBackend()
            let registry = CarbonHotkeyRegistry(backend: backend)
            let fallback = FakeFallback()
            let monitor = makeMonitor(backend, registry: registry, code: kVK_Space, mods: mods, fallback: fallback)
            let log = EventLog()
            await monitor.start { log.append($0) }
            #expect(backend.registerCalls == 0)
            #expect(fallback.installs == [UInt16(kVK_Space)])
            #expect(registry.health.isRefused(keyCode: kVK_Space, modifiers: mods))
            fallback.send(down: true, flags: mods)
            fallback.send(down: false, flags: [])
            #expect(log.all == [.press, .release])
            await monitor.stop()
            #expect(!registry.health.isRefused(keyCode: kVK_Space, modifiers: mods))
        }
    }

    @Test("a combination with ⌘ or ⌃ is not option-only")
    func optionWithCommandStaysOnCarbon() async {
        let backend = FakeBackend()
        let registry = CarbonHotkeyRegistry(backend: backend)
        let fallback = FakeFallback()
        let monitor = makeMonitor(backend, registry: registry, code: kVK_Space, mods: [.option, .control], fallback: fallback)
        await monitor.start { _ in }
        #expect(backend.registerCalls == 1)
        #expect(fallback.installs.isEmpty)
    }

    @Test("a saved bare letter is refused by policy and never registered")
    func policyRefusesBareKeys() async {
        let backend = FakeBackend()
        let registry = CarbonHotkeyRegistry(backend: backend)
        let monitor = makeMonitor(backend, registry: registry, code: kVK_Escape, mods: [])
        await monitor.start { _ in }
        #expect(backend.registerCalls == 0)
        #expect(!monitor.hasFallback)
        #expect(registry.health.isRefused(keyCode: kVK_Escape, modifiers: []))
    }

    @Test("adding to an entry that failed earlier tries the system again")
    func retryOnAdd() async {
        let backend = FakeBackend()
        backend.refuseWith = -9878
        let registry = CarbonHotkeyRegistry(backend: backend)
        let key = CarbonHotkeyKey(keyCode: kVK_F5, modifiers: [])
        #expect(registry.add(key) { _ in }.outcome == .refusedByOS(-9878))
        backend.refuseWith = nil
        #expect(registry.add(key) { _ in }.outcome == .registered)
        #expect(backend.registered.count == 1)
        #expect(!registry.health.isRefused(keyCode: kVK_F5, modifiers: []))
    }

    @Test("suspensions count: the key stays released until the last recorder finishes")
    func suspendCounts() async {
        let backend = FakeBackend()
        let registry = CarbonHotkeyRegistry(backend: backend)
        let monitor = makeMonitor(backend, registry: registry)
        await monitor.start { _ in }
        registry.suspend()
        registry.suspend()
        #expect(backend.registered.isEmpty)
        registry.resume()
        #expect(backend.registered.isEmpty)
        registry.resume()
        #expect(backend.registered.count == 1)
        registry.resume()
        #expect(backend.registered.count == 1)
    }

    @Test("suspending while the key is held releases it")
    func suspendReleasesHeldKey() async {
        let backend = FakeBackend()
        let registry = CarbonHotkeyRegistry(backend: backend)
        let monitor = makeMonitor(backend, registry: registry)
        let log = EventLog()
        await monitor.start { log.append($0) }
        registry.deliver(id: backend.registered.keys.first!, event: .press)
        registry.suspend()
        #expect(log.all == [.press, .release])
        registry.resume()
        registry.deliver(id: backend.registered.keys.first!, event: .press)
        #expect(log.all == [.press, .release, .press])
    }

    @Test("a monitor started while suspended registers on resume")
    func startWhileSuspended() async {
        let backend = FakeBackend()
        let registry = CarbonHotkeyRegistry(backend: backend)
        registry.suspend()
        let monitor = makeMonitor(backend, registry: registry)
        await monitor.start { _ in }
        #expect(backend.registered.isEmpty)
        registry.resume()
        #expect(backend.registered.count == 1)
        #expect(monitor.isRegistered)
    }

    @Test("the release arrives even when the system never reports the key-up")
    func heldKeyPollReleases() async {
        let backend = FakeBackend()
        let registry = CarbonHotkeyRegistry(backend: backend)
        let held = HeldKey()
        let monitor = GlobalHotkeyMonitor(
            keyCode: 2, modifiers: [.control, .option], registry: registry, fallbackSource: FakeFallback(),
            keyIsDown: { _ in held.isDown }
        )
        let log = EventLog()
        await monitor.start { log.append($0) }
        registry.deliver(id: backend.registered.keys.first!, event: .press)
        await waitUntil { held.readCount > 0 }
        held.lift()
        await waitUntil { log.all == [.press, .release] }
        registry.deliver(id: backend.registered.keys.first!, event: .release)
        #expect(log.all == [.press, .release])
    }

    @Test("a key-state that never reads down never releases early")
    func pollIgnoresBlindKeyState() async {
        let backend = FakeBackend()
        let registry = CarbonHotkeyRegistry(backend: backend)
        let monitor = GlobalHotkeyMonitor(
            keyCode: 2, modifiers: [.control], registry: registry, fallbackSource: FakeFallback(),
            keyIsDown: { _ in false }
        )
        let log = EventLog()
        await monitor.start { log.append($0) }
        registry.deliver(id: backend.registered.keys.first!, event: .press)
        await settle(for: .milliseconds(300))
        #expect(log.all == [.press])
        registry.deliver(id: backend.registered.keys.first!, event: .release)
        #expect(log.all == [.press, .release])
    }

    @Test("a fallback combination ignores presses while suspended, releases on suspend and needs the exact modifiers")
    func fallbackSuspendAndExactMatch() async {
        let backend = FakeBackend()
        let registry = CarbonHotkeyRegistry(backend: backend)
        let fallback = FakeFallback()
        let monitor = makeMonitor(backend, registry: registry, code: kVK_Space, mods: [.option], fallback: fallback)
        let log = EventLog()
        await monitor.start { log.append($0) }
        fallback.send(down: true, flags: [.option, .command])
        #expect(log.all.isEmpty)
        fallback.send(down: true, flags: [.option])
        registry.suspend()
        #expect(log.all == [.press, .release])
        fallback.send(down: true, flags: [.option])
        #expect(log.all == [.press, .release])
        registry.resume()
        fallback.send(down: true, flags: [.option])
        #expect(log.all == [.press, .release, .press])
    }

    @Test("a saved reserved ⌘ combination is refused and flagged")
    func reservedSavedComboRefused() async {
        let backend = FakeBackend()
        let registry = CarbonHotkeyRegistry(backend: backend)
        let monitor = makeMonitor(backend, registry: registry, code: kVK_ANSI_V, mods: [.command])
        await monitor.start { _ in }
        #expect(backend.registerCalls == 0)
        #expect(registry.health.refusal(keyCode: kVK_ANSI_V, modifiers: [.command]) == .byParola)
    }

    @Test("a lone key reads as a clean down and an up, and anything beside it as other input")
    func loneModifierReader() throws {
        let command = NSEvent.ModifierFlags.command.rawValue
        let option = NSEvent.ModifierFlags.option.rawValue
        let shift = NSEvent.ModifierFlags.shift.rawValue
        let control = NSEvent.ModifierFlags.control.rawValue
        let rightCommand: UInt = 0x10, leftCommand: UInt = 0x08, rightOption: UInt = 0x40, leftOption: UInt = 0x20
        let key = LoneModifierKey.rightCommand

        #expect(key.input(type: .flagsChanged, keyCode: 54, rawFlags: command | rightCommand) == .cleanKeyDown)
        #expect(key.input(type: .flagsChanged, keyCode: 54, rawFlags: 0) == .keyUp)
        #expect(key.input(type: .flagsChanged, keyCode: 54, rawFlags: command) == .cleanKeyDown, "a keyboard with no device bits")
        #expect(key.input(type: .flagsChanged, keyCode: 54, rawFlags: command | leftCommand | rightCommand) == .otherInput)
        #expect(key.input(type: .flagsChanged, keyCode: 54, rawFlags: command | rightCommand | shift) == .otherInput)
        #expect(key.input(type: .flagsChanged, keyCode: 56, rawFlags: command | rightCommand | shift) == .otherInput)
        #expect(key.input(type: .keyDown, keyCode: 8, rawFlags: command | rightCommand) == .otherInput)
        #expect(key.input(type: .leftMouseDown, keyCode: 0, rawFlags: command | rightCommand) == .otherInput)
        #expect(key.input(type: .keyUp, keyCode: 8, rawFlags: command | rightCommand) == nil)

        let option61 = LoneModifierKey.rightOption
        #expect(option61.input(type: .flagsChanged, keyCode: 61, rawFlags: option | rightOption) == .cleanKeyDown)
        #expect(option61.input(type: .flagsChanged, keyCode: 61, rawFlags: option | leftOption | rightOption) == .otherInput)
        #expect(option61.input(type: .flagsChanged, keyCode: 59, rawFlags: option | rightOption | control) == .otherInput, "VoiceOver's second modifier")

        let function = LoneModifierKey.function
        #expect(function.input(type: .flagsChanged, keyCode: 63, rawFlags: NSEvent.ModifierFlags.function.rawValue) == .cleanKeyDown)
        #expect(function.input(type: .flagsChanged, keyCode: 63, rawFlags: 0) == .keyUp)
        #expect(function.input(type: .flagsChanged, keyCode: 63, rawFlags: NSEvent.ModifierFlags([.function, .command]).rawValue) == .otherInput)

        func system(subtype: Int16, state: Int) throws -> LoneModifierPress.Input? {
            let event = try #require(NSEvent.otherEvent(
                with: .systemDefined, location: .zero, modifierFlags: .function, timestamp: 0, windowNumber: 0, context: nil,
                subtype: subtype, data1: 16 << 16 | state << 8, data2: -1
            ))
            return NSEventLoneModifierSource.read(event, for: .function, allowsShift: false)
        }
        #expect(try system(subtype: 8, state: 0x0A) == .otherInput, "a media key")
        #expect(try system(subtype: 8, state: 0x0B) == nil, "its release")
        #expect(try system(subtype: 7, state: 0x0A) == nil, "a click")

        #expect(LoneModifierKey(keyCode: 54, modifiers: []) == .rightCommand)
        #expect(LoneModifierKey(keyCode: 54, modifiers: .command) == nil)
        #expect(LoneModifierKey(keyCode: kVK_F5, modifiers: []) == nil)
    }

    @Test("the paste and typing events Parola posts carry its tag, and an untagged key event does not")
    func ownKeyEventsAreTagged() throws {
        let paste = ClipboardPasteInserter.cmdVEvents()
        let typing = KeystrokeTextInserter.events(for: Array("a".utf16))
        for event in [paste.down, paste.up, typing.down, typing.up] {
            #expect(SyntheticKeyEvent.isOwn(event))
        }
        let pasteDown = try #require(paste.down)
        #expect(SyntheticKeyEvent.isOwn(NSEvent(cgEvent: pasteDown)?.cgEvent), "the tag survives the trip through NSEvent")

        let untagged = CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(kVK_ANSI_V), keyDown: true)
        #expect(!SyntheticKeyEvent.isOwn(untagged))
    }

    @Test("a lone-key press turned away for Accessibility or secure input says which, and sends nothing")
    func loneModifierRefusalSaysWhy() async {
        let source = FakeLoneSource()
        let gate = ArmGate()
        await gate.open()
        let state = RefusalState()
        let monitor = LoneModifierMonitor(
            key: .rightCommand, mode: .pushToTalk, registry: CarbonHotkeyRegistry(backend: FakeBackend()), source: source,
            secureInputIsOn: { state.secure }, accessibilityGranted: { state.trusted },
            secureInputApp: { "Terminal" }, refused: { state.refusals.append($0) },
            keyIsDown: { _ in false }, armSleep: { _ in await gate.wait() }
        )
        let log = TimedLog()
        await monitor.startTimed { log.append($0, at: $1) }

        source.send(.cleanKeyDown)
        await waitUntil { state.refusals == [.accessibility] }
        source.send(.keyUp)
        state.secure = true
        source.send(.cleanKeyDown)
        await waitUntil { state.refusals == [.accessibility, .secureInput(app: "Terminal")] }
        source.send(.keyUp)

        #expect(log.events.isEmpty)
        await monitor.stop()
    }

    @Test("a lone-key monitor installs only when started, sends a hold as a press stamped at key-down then a release, and removes itself on stop")
    func loneModifierMonitorHold() async throws {
        let source = FakeLoneSource()
        let gate = ArmGate()
        let monitor = LoneModifierMonitor(
            key: .rightCommand, mode: .pushToTalk, registry: CarbonHotkeyRegistry(backend: FakeBackend()), source: source,
            secureInputIsOn: { false }, accessibilityGranted: { true }, keyIsDown: { _ in false },
            armSleep: { _ in await gate.wait() }
        )
        #expect(source.installs == 0)
        let log = TimedLog()
        await monitor.startTimed { log.append($0, at: $1) }
        #expect(source.installs == 1)

        let keyDown = Date()
        source.send(.cleanKeyDown)
        let beforeTimer = Date()
        await gate.open()
        await waitUntil { log.events == [.press] }
        source.send(.keyUp)

        #expect(log.events == [.press, .release])
        let pressedAt = try #require(log.times.first)
        #expect(pressedAt >= keyDown && pressedAt <= beforeTimer, "the press carries the time the key went down, not the time the timer ran out")

        await monitor.stop()
        #expect(source.removals == 1)
    }

    @Test("rules: bare keys, option-only and reserved command keys are rejected; F keys and ⌃/⌘ combos pass")
    func recorderRules() {
        #expect(HotkeyRules.rejection(keyCode: kVK_Space, modifiers: [.option]) == .optionOnly)
        #expect(HotkeyRules.rejection(keyCode: kVK_Space, modifiers: [.option, .shift]) == .optionOnly)
        #expect(HotkeyRules.rejection(keyCode: kVK_ANSI_D, modifiers: []) == .needsCommandOrControl)
        #expect(HotkeyRules.rejection(keyCode: kVK_Escape, modifiers: [.shift]) == .needsCommandOrControl)
        for code in [kVK_ANSI_W, kVK_ANSI_Q, kVK_ANSI_C, kVK_ANSI_V, kVK_ANSI_X, kVK_ANSI_Z, kVK_ANSI_A, kVK_Space, kVK_Tab] {
            #expect(HotkeyRules.rejection(keyCode: code, modifiers: [.command]) == .reserved)
        }
        #expect(HotkeyRules.rejection(keyCode: kVK_F5, modifiers: []) == nil)
        #expect(HotkeyRules.rejection(keyCode: kVK_F20, modifiers: [.option]) == .optionOnly)
        #expect(HotkeyRules.rejection(keyCode: kVK_F5, modifiers: [.option, .shift]) == .optionOnly)
        #expect(HotkeyRules.rejection(keyCode: kVK_F5, modifiers: [.option, .command]) == nil)
        for code in [kVK_ANSI_S, kVK_ANSI_F, kVK_ANSI_T, kVK_ANSI_N, kVK_ANSI_O, kVK_ANSI_P, kVK_ANSI_H, kVK_ANSI_M, kVK_ANSI_Comma] {
            #expect(HotkeyRules.rejection(keyCode: code, modifiers: [.command]) == .reserved)
        }
        #expect(HotkeyRules.rejection(keyCode: kVK_ANSI_D, modifiers: [.control, .option]) == nil)
        #expect(HotkeyRules.rejection(keyCode: kVK_ANSI_R, modifiers: [.command, .option, .control]) == nil)
        #expect(HotkeyRules.rejection(keyCode: kVK_ANSI_W, modifiers: [.command, .option]) == nil)
    }

    @MainActor
    @Test("a recorder refuses a combination another system-wide shortcut stores, on or off, and accepts its own")
    func recorderRefusesAStoredCombination() {
        let model = AppModel(skipBootstrap: true, defaults: temporaryDefaults(), libraryURL: makeTempLibraryURL("hotkey-clash"))
        let others = model.storedShortcuts(besides: .liveCaptions)
        let controlOption: NSEvent.ModifierFlags = [.control, .option]

        #expect(!model.settings.micHotkeyEnabled)
        #expect(
            HotkeyRules.rejection(keyCode: kVK_ANSI_R, modifiers: controlOption, others: others)
                == .takenBy(SystemShortcut.recording.title)
        )
        #expect(
            HotkeyRules.rejection(keyCode: kVK_ANSI_S, modifiers: controlOption, others: others)
                == .takenBy(SystemShortcut.scratchpad.title)
        )
        #expect(HotkeyRules.rejection(keyCode: kVK_ANSI_L, modifiers: controlOption, others: others) == nil)

        model.settings.dictationKeyCode = kVK_F5
        model.settings.dictationKeyModifiers = 0
        let besidesCaptions = model.storedShortcuts(besides: .liveCaptions)
        #expect(
            HotkeyRules.rejection(keyCode: kVK_F5, modifiers: [], others: besidesCaptions)
                == .takenBy(String(localized: "Dictation shortcut"))
        )
        #expect(HotkeyRules.rejection(keyCode: kVK_F5, modifiers: [], others: model.storedShortcuts(besides: nil)) == nil)

        model.settings.dictationKeyCode = LoneModifierKey.rightCommand.rawValue
        #expect(HotkeyRules.rejection(keyCode: kVK_ANSI_L, modifiers: [.command, .option], others: model.storedShortcuts(besides: .scratchpad)) == nil)
    }

    @Test("the chosen mouse button's down is a press and its up a release; other buttons, repeats and left or right send nothing")
    func mouseButtonMapping() {
        var press = MouseButtonPress(button: 3)
        #expect(press.apply(type: .otherMouseDown, buttonNumber: 4) == nil)
        #expect(press.apply(type: .otherMouseUp, buttonNumber: 3) == nil)
        #expect(press.apply(type: .otherMouseDown, buttonNumber: 3) == .press)
        #expect(press.apply(type: .otherMouseDown, buttonNumber: 3) == nil)
        #expect(press.apply(type: .otherMouseUp, buttonNumber: 4) == nil)
        #expect(press.apply(type: .otherMouseUp, buttonNumber: 3) == .release)
        #expect(press.apply(type: .otherMouseUp, buttonNumber: 3) == nil)

        var right = MouseButtonPress(button: 1)
        #expect(right.apply(type: .otherMouseDown, buttonNumber: 1) == nil)
        #expect(DictationMouseButton.displayName(3) == String(localized: "Mouse Button \(4)"))
    }

    @Test("a mouse button press waits while a shortcut is being recorded, and a held button still releases")
    func mouseButtonMonitorRespectsSuspension() async {
        let registry = CarbonHotkeyRegistry(backend: FakeBackend())
        let monitor = MouseButtonMonitor(button: 2, registry: registry)
        let log = EventLog()
        await monitor.start { log.append($0) }
        monitor.receive(type: .otherMouseDown, buttonNumber: 2)
        registry.suspend()
        monitor.receive(type: .otherMouseUp, buttonNumber: 2)
        monitor.receive(type: .otherMouseDown, buttonNumber: 2)
        registry.resume()
        monitor.receive(type: .otherMouseUp, buttonNumber: 2)
        await monitor.stop()
        #expect(log.all == [.press, .release])
    }

    @Test("Shift with the dictation trigger is an edit, the plain trigger a dictation, and a shortcut that holds Shift has no Shift edit")
    func editTriggerDecoding() {
        #expect(DictationEditTrigger.isEdit(dictationModifiers: [.control, .option], shiftHeld: true))
        #expect(!DictationEditTrigger.isEdit(dictationModifiers: [.control, .option], shiftHeld: false))
        #expect(!DictationEditTrigger.isEdit(dictationModifiers: [.control, .shift], shiftHeld: true))
        #expect(DictationEditTrigger.shiftedCombination(keyCode: kVK_ANSI_D, modifiers: [.control, .option]) == [.control, .option, .shift])
        #expect(DictationEditTrigger.shiftedCombination(keyCode: kVK_F5, modifiers: []) == .shift)
        #expect(DictationEditTrigger.shiftedCombination(keyCode: kVK_ANSI_D, modifiers: [.command, .shift]) == nil)
        #expect(DictationEditTrigger.shiftedCombination(keyCode: LoneModifierKey.function.rawValue, modifiers: []) == nil)

        let shift = NSEvent.ModifierFlags.shift.rawValue
        let function = LoneModifierKey.function
        let fn = NSEvent.ModifierFlags.function.rawValue
        #expect(function.input(type: .flagsChanged, keyCode: 63, rawFlags: fn | shift) == .otherInput)
        #expect(function.input(type: .flagsChanged, keyCode: 63, rawFlags: fn | shift, allowsShift: true) == .cleanKeyDown)
        #expect(function.input(type: .flagsChanged, keyCode: 56, rawFlags: fn | shift, allowsShift: true) == nil)
        #expect(function.input(type: .flagsChanged, keyCode: 56, rawFlags: fn | shift) == .otherInput)
        let command = NSEvent.ModifierFlags.command.rawValue
        #expect(function.input(type: .flagsChanged, keyCode: 63, rawFlags: fn | shift | command, allowsShift: true) == .otherInput)
    }

    @Test("a mark left by a press that started nothing goes stale")
    func pressMarkGoesStale() {
        let clock = OSAllocatedUnfairLock(initialState: ContinuousClock.now)
        let latch = DictationPressLatch(now: { clock.withLock { $0 } })
        latch.mark(.edit)
        clock.withLock { $0 += .seconds(1) }
        #expect(latch.take() == .edit)
        latch.mark(.question)
        clock.withLock { $0 += .seconds(5) }
        #expect(latch.take() == .dictation, "a toggle's stop press must not make the next menu or intent start an edit or a question")
    }

    @Test("the dictation key's Shift combination can't take another shortcut's keys")
    func shiftedCombinationClash() {
        let others = [StoredShortcut(name: "Scratchpad shortcut", keyCode: kVK_ANSI_D, modifiers: [.control, .option, .shift])]
        #expect(HotkeyRules.shiftedClash(keyCode: kVK_ANSI_D, modifiers: [.control, .option], others: others) == .takenBy("Scratchpad shortcut"))
        #expect(HotkeyRules.shiftedClash(keyCode: kVK_ANSI_E, modifiers: [.control, .option], others: others) == nil)
        #expect(HotkeyRules.shiftedClash(keyCode: kVK_ANSI_D, modifiers: [.control, .option, .shift], others: []) == nil)
    }

    @Test("each press marks what it starts, and the press's configuration takes the mark once")
    func pressMarkingMonitor() async {
        let latch = DictationPressLatch()
        let plain = FakeMonitor(), shifted = FakeMonitor(), asking = FakeMonitor()
        let combined = CombinedHotkeyMonitor([
            PressMarkingHotkeyMonitor(plain, latch: latch) { .dictation },
            PressMarkingHotkeyMonitor(shifted, latch: latch) { .edit },
            PressMarkingHotkeyMonitor(asking, latch: latch) { .question },
        ])
        let log = EventLog()
        await combined.start { log.append($0) }

        shifted.send(.press)
        #expect(latch.take() == .edit)
        #expect(latch.take() == .dictation)
        shifted.send(.release)
        #expect(latch.take() == .dictation, "a release marks nothing")
        asking.send(.press)
        #expect(latch.take() == .question)
        asking.send(.press)
        plain.send(.press)
        #expect(latch.take() == .dictation, "the latest press wins")
        #expect(log.all == [.press, .release, .press, .press, .press])
    }
}

private final class FakeMonitor: HotkeyMonitor, @unchecked Sendable {
    private let lock = NSLock()
    private var handler: (@Sendable (HotkeyEvent) -> Void)?
    func start(handler: @escaping @Sendable (HotkeyEvent) -> Void) async { lock.withLock { self.handler = handler } }
    func stop() async { lock.withLock { handler = nil } }
    func send(_ event: HotkeyEvent) { lock.withLock { handler }?(event) }
}

@MainActor
private final class RefusalState {
    var secure = false
    var trusted = false
    var refusals: [DictationKeyRefusal] = []
}
