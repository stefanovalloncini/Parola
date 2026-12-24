#if os(macOS)
import Foundation
import AVFoundation
import CoreAudio
import os

/// Captures the audio of specific processes via a Core Audio process tap and writes
/// 16 kHz mono Float32 WAV. Unlike ScreenCaptureKit's content filter, tap process
/// objects carry their own bundle IDs — helper processes of multi-process apps
/// (browsers, Electron) are matched and captured too.
///
/// Requires the System Audio Recording permission; the first tap triggers the TCC prompt.
@available(macOS 14.2, *)
public actor ProcessTapAudioSource: LiveAudioSource, TargetsGoneReporting {
    private let processObjects: [AudioObjectID]
    private var watchedObjects: [AudioObjectID]
    private let outputURL: URL?
    private let outputFormat: AVAudioFormat
    private let callbackQueue = DispatchQueue(label: "com.parola.process-tap")
    /// How often a quiet stretch is written out, and how far behind the present that stays: a buffer a busy Mac hands over
    /// seconds late still finds its place free, and nobody waits for the silence.
    private static let quietTick: Duration = .milliseconds(100)
    static let quietMargin: Duration = .seconds(5)
    /// A take whose app plays nothing this long starts where the tap opened, a shorter one with its first buffer: under the two
    /// seconds after which the app starts a take's clock without a reading, so both start in the same place.
    private static let lateStart: Duration = .milliseconds(1_500)

    public nonisolated let levelMeter = LevelMeter()
    private var tapID = AudioObjectID(kAudioObjectUnknown)
    private var tapDescription: CATapDescription?
    private var aggregateID = AudioObjectID(kAudioObjectUnknown)
    private var ioProcID: AudioDeviceIOProcID?
    private var formatListener: AudioObjectPropertyListenerBlock?
    private var handler: TapHandler?
    private var captureFailure: String?
    private let sink: (@Sendable ([Float]) -> Void)?
    private let tee = CaptureTee()
    private var cancelled = false
    private var discarded = false
    private var starting = false
    private let processList: @Sendable () -> [AudioObjectID]
    private let subscribeToProcessList: @Sendable (@escaping @Sendable () -> Void) -> ProcessEndWatch.Unsubscribe
    private var endWatch: ProcessEndWatch?
    private var arrivals: (@Sendable () -> [AudioObjectID])?
    private var rebuilding = false {
        didSet { if !rebuilding { releaseRebuildWaiters() } }
    }
    private var rebuildWaiters: [CheckedContinuation<Void, Never>] = []
    private var wait: TapWait?
    private let pulse = TapPulse()
    /// Captions only: what a tap that takes over had missed.
    private let timeline = TapTimeline()
    /// A take's file gets all the time its app was quiet, or everything after would sit too early against your microphone.
    nonisolated let takeTime: HostTimeline?
    private var openedAt: UInt64?
    private var writingQuiet: Task<Void, Never>?
    private let trackWatch: TrackReconnect.Watch?
    private var track: TrackReconnect?
    private var stopListening: [@Sendable () -> Void] = []

    /// A take on an app with no audio process yet: its file fills in once the app plays, the wait as silence.
    private struct TapWait {
        let writer: CaptureFileWriter
        var heard: Duration = .zero
        var runningSince: ContinuousClock.Instant? = .now

        var elapsed: Duration { heard + (runningSince.map { $0.duration(to: .now) } ?? .zero) }

        mutating func setPaused(_ paused: Bool) {
            if paused, let runningSince {
                heard += runningSince.duration(to: .now)
                self.runningSince = nil
            } else if !paused, runningSince == nil {
                runningSince = .now
            }
        }
    }

    /// Audio process objects whose bundle ID matches a target (or a helper under it), or whose responsible app does,
    /// which covers helpers named for no app, such as Safari's `com.apple.WebKit.GPU`.
    /// Only processes currently registered with the audio system appear.
    public static func audioProcessObjects(matching targets: Set<String>) -> [AudioObjectID] {
        guard !targets.isEmpty else { return [] }
        return objects(
            allAudioProcessObjects(), matching: targets, bundleID: AudioProcessObjectList.bundleID(of:),
            responsibleBundleID: responsibleBundleID(of:)
        )
    }

    static func objects(
        _ objects: [AudioObjectID], matching targets: Set<String>, bundleID: (AudioObjectID) -> String?,
        responsibleBundleID: (AudioObjectID) -> String?
    ) -> [AudioObjectID] {
        objects.filter { object in
            if let own = bundleID(object), matchesTarget(bundleID: own, targets: targets) { return true }
            guard let owner = responsibleBundleID(object) else { return false }
            return matchesTarget(bundleID: owner, targets: targets)
        }
    }

    private static func responsibleBundleID(of object: AudioObjectID) -> String? {
        guard let pid = AudioProcessObjectList.pid(of: object), let responsible = ResponsibleProcess.pid(for: pid),
              responsible != pid else { return nil }
        return ResponsibleProcess.bundleID(ofPID: responsible)
    }

    /// The bundle IDs of every process currently registered with the audio system.
    public static func audioProcessBundleIDs() -> [String] {
        allAudioProcessObjects().compactMap(AudioProcessObjectList.bundleID(of:))
    }

    private static func allAudioProcessObjects() -> [AudioObjectID] {
        AudioProcessObjectList.current()
    }

    /// A target bundle ID matches the app itself and its helper bundles (`id` or `id.*`),
    /// so multi-process vendors whose audio comes from a helper are still captured.
    public static func matchesTarget(bundleID: String, targets: Set<String>) -> Bool {
        targets.contains { bundleID == $0 || bundleID.hasPrefix($0 + ".") }
    }

    /// Whether the process has an output stream running; true through silence.
    public static func isRunningOutput(_ processObject: AudioObjectID) -> Bool {
        AudioProcessObjectList.isRunningOutput(processObject) ?? false
    }

    public init(processObjects: [AudioObjectID]) {
        self.init(processObjects: processObjects, sink: nil)
    }

    /// Hands the converted samples to `sink` instead of writing a file.
    public init(processObjects: [AudioObjectID], samples sink: @escaping @Sendable ([Float]) -> Void) {
        self.init(processObjects: processObjects, sink: sink)
    }

    init(
        processObjects: [AudioObjectID],
        samples sink: @escaping @Sendable ([Float]) -> Void,
        processList: @escaping @Sendable () -> [AudioObjectID],
        subscribeToProcessList: @escaping @Sendable (@escaping @Sendable () -> Void) -> ProcessEndWatch.Unsubscribe
    ) {
        self.init(
            processObjects: processObjects, sink: sink, processList: processList, subscribeToProcessList: subscribeToProcessList,
            trackWatch: nil
        )
    }

    private init(
        processObjects: [AudioObjectID],
        sink: (@Sendable ([Float]) -> Void)?,
        processList: @escaping @Sendable () -> [AudioObjectID] = { ProcessTapAudioSource.allAudioProcessObjects() },
        subscribeToProcessList: @escaping @Sendable (@escaping @Sendable () -> Void) -> ProcessEndWatch.Unsubscribe = ProcessEndWatch.listenToHardware,
        trackWatch: TrackReconnect.Watch? = .live
    ) {
        self.trackWatch = trackWatch
        self.processList = processList
        self.subscribeToProcessList = subscribeToProcessList
        self.sink = sink
        takeTime = sink == nil ? HostTimeline(oneApp: true) : nil
        self.processObjects = processObjects
        self.watchedObjects = processObjects
        self.outputURL = sink == nil ? RecordingScratch.fileURL(prefix: "parola-system") : nil
        guard let format = AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: 16_000,
            channels: 1,
            interleaved: false
        ) else {
            fatalError("unreachable: failed to build target audio format")
        }
        self.outputFormat = format
    }

    public func start() async throws {
        guard ioProcID == nil, wait == nil, !starting else { return }
        if processObjects.isEmpty {
            wait = TapWait(writer: try Self.makeWriter(outputFormat: outputFormat, outputURL: outputURL, sink: sink, tee: tee))
            if let takeTime, let writer = wait?.writer {
                let now = AudioGetCurrentHostTime()
                Self.startInSilence(takeTime, openedAt: now, now: now, writer: writer, format: outputFormat)
            }
            writeQuietStretches()
            ParolaLog.notice(.audioCapture, "app audio tap waits for the app's first audio process")
            return
        }
        starting = true
        defer { starting = false }
        let objects = processObjects
        let output = outputFormat
        let url = outputURL
        let queue = callbackQueue
        let sink = sink
        let meter = levelMeter
        let tee = tee
        let pulse = pulse
        let takeTime = takeTime, captionTime = takeTime == nil ? timeline : nil
        let formatChanged = formatChangeHook()
        let build: @Sendable () throws -> TapParts = {
            let parts = try Self.installTap(
                .processes(objects), outputFormat: output, queue: queue, levelMeter: meter, pulse: pulse, timeline: captionTime,
                hostTimeline: takeTime, onFormatChange: formatChanged
            ) {
                try Self.makeWriter(outputFormat: output, outputURL: url, sink: sink, tee: tee)
            }
            guard Self.startDevice(parts) else {
                Self.tearDown(parts)
                parts.handler.writer.close()
                throw ParolaError.captureUnavailable(FixedFailureText.appAudioDidNotStart)
            }
            return parts
        }
        // A consent prompt parks AudioDeviceCreateIOProcIDWithBlock, which must not hold a cooperative thread.
        let parts: TapParts
        do {
            parts = try await Self.offCooperativePool(build)
        } catch {
            removeDiscardedFile()
            throw error
        }
        guard !cancelled else {
            Self.tearDown(parts)
            await callbackQueue.drain()
            parts.handler.writer.close()
            removeDiscardedFile()
            throw CancellationError()
        }
        adopt(parts)
        openedAt = AudioGetCurrentHostTime()
        writeQuietStretches()
        await watchTrack()
    }

    /// The file fills with silence while its app plays nothing, as it goes, so an hour of it is never written at once.
    private func writeQuietStretches() {
        guard takeTime != nil, writingQuiet == nil else { return }
        let pulse = pulse
        writingQuiet = Task { [weak self] in
            var seen = -1
            while (try? await Task.sleep(for: Self.quietTick)) != nil {
                let beats = pulse.beats
                if beats == seen {
                    guard let self else { return }
                    await self.writeQuiet()
                }
                seen = beats
            }
        }
    }

    /// The meter stays as it is: no reading is how the app tells that this track brings nothing.
    private func writeQuiet() {
        guard !cancelled, let takeTime, let writer = handler?.writer ?? wait?.writer else { return }
        let openedAt = openedAt, meter = levelMeter, format = outputFormat
        callbackQueue.async {
            let now = AudioGetCurrentHostTime()
            if let openedAt, now > openedAt + AudioConvertNanosToHostTime(UInt64(Self.lateStart / .nanoseconds(1))), !writer.isPaused,
               Self.startInSilence(takeTime, openedAt: openedAt, now: now, writer: writer, format: format) {
                meter.record(0, capturedAt: MicAudioSource.instant(ofHostTime: openedAt))
            }
            Self.writeQuiet(in: takeTime, upTo: now - AudioConvertNanosToHostTime(UInt64(Self.quietMargin / .nanoseconds(1))), to: writer, format: format)
        }
    }

    /// Starts a file whose app plays nothing yet with the time since `openedAt`; false when it had started. Only the last
    /// hundredth is told on: the live text puts this side where its first sound arrives, and that is now.
    @discardableResult
    static func startInSilence(
        _ takeTime: HostTimeline, openedAt: UInt64, now: UInt64, writer: CaptureFileWriter, format: AVAudioFormat
    ) -> Bool {
        let told: Duration = .milliseconds(10)
        guard takeTime.beginUnlessStarted(at: now + AudioConvertNanosToHostTime(UInt64(told / .nanoseconds(1)))) else { return false }
        let passed = Double(AudioConvertHostTimeToNanos(now - openedAt)) / 1e9
        writer.writeSilence(frames: AVAudioFrameCount(passed * format.sampleRate), format: format, telling: false)
        writer.writeSilence(told, format: format)
        return true
    }

    static func writeQuiet(in takeTime: HostTimeline, upTo hostTime: UInt64, to writer: CaptureFileWriter, format: AVAudioFormat) {
        guard !writer.isPaused, let frames = takeTime.quiet(upTo: hostTime, sampleRate: format.sampleRate) else { return }
        writer.writeSilence(frames: frames, format: format)
    }

    /// Lets a test stand a handler in for a running tap, which a test host has no consent to build.
    func adoptRunningTap(_ handler: TapHandler) {
        self.handler = handler
        openedAt = AudioGetCurrentHostTime()
        writeQuietStretches()
    }

    private func adopt(_ parts: TapParts) {
        tapID = parts.tapID
        tapDescription = parts.description
        aggregateID = parts.aggregateID
        ioProcID = parts.ioProcID
        formatListener = parts.formatListener
        handler = parts.handler
    }

    private func formatChangeHook() -> @Sendable () -> Void {
        { [weak self] in Task { await self?.tapFormatChanged() } }
    }

    /// The handler already converts from the new format; the track's reconnect watch has a tap built afresh on it.
    private func tapFormatChanged() async {
        guard !cancelled, ioProcID != nil else { return }
        ParolaLog.notice(.audioCapture, "app audio tap changed format mid-take")
        await track?.poke(.changed)
    }

    /// From the first running tap until the stop, one watch decides when the tap is built again: a new default output, a new
    /// tap format, an audio system that restarted, or no buffer for a while.
    private func watchTrack() async {
        guard let trackWatch, track == nil, !cancelled else { return }
        let track = TrackReconnect(
            watch: trackWatch, pulse: pulse,
            current: { [weak self] in await self?.signature() },
            reconnect: { [weak self] cause in await self?.bringBack(cause) }
        )
        self.track = track
        stopListening = Self.listenToOutput { poke in Task { await track.poke(poke) } }
        await track.start(builtOn: signature())
    }

    static func listenToOutput(_ poke: @escaping @Sendable (TrackReconnect.Poke) -> Void) -> [@Sendable () -> Void] {
        let queue = DispatchQueue(label: "com.parola.process-tap-watch")
        return [
            ProcessListObserver.observe(kAudioHardwarePropertyDefaultOutputDevice, on: queue) { poke(.changed) },
            ProcessListObserver.observe(kAudioHardwarePropertyServiceRestarted, on: queue) { poke(.restarted) },
        ]
    }

    private func signature() -> TrackSignature? {
        Self.signature(of: tapID)
    }

    static func signature(of tapID: AudioObjectID) -> TrackSignature? {
        guard tapID != kAudioObjectUnknown, let format = try? tapFormat(of: tapID) else { return nil }
        return TrackSignature(device: AudioDevices.defaultOutputDeviceID(), sampleRate: format.mSampleRate, channels: format.mChannelsPerFrame)
    }

    /// A tap built again on the app's audio processes as they are now, found by its bundle ids: a restarted audio system
    /// numbers every process afresh, so an old number may be another app's by then. The new handler writes what was missed as silence.
    private func bringBack(_ cause: TrackReconnect.Cause) async -> TrackSignature? {
        await untilRebuilt()
        guard !cancelled, wait == nil, ioProcID != nil, let processes = tapDescription?.processes else { return nil }
        let objects = arrivals?() ?? (cause == .restarted ? [] : processes)
        guard !objects.isEmpty, await rebuild(on: objects) else { return nil }
        return signature()
    }

    public func untilRebuilt() async {
        while rebuilding, !cancelled {
            await withCheckedContinuation { rebuildWaiters.append($0) }
        }
    }

    private func releaseRebuildWaiters() {
        let waiters = rebuildWaiters
        rebuildWaiters = []
        for waiter in waiters { waiter.resume() }
    }

    // Unchecked Sendable: the parts move once from the setup thread to this actor, which alone touches the description; only the IO queue touches the handler.
    struct TapParts: @unchecked Sendable {
        var tapID: AudioObjectID
        var description: CATapDescription
        var aggregateID: AudioObjectID
        var ioProcID: AudioDeviceIOProcID
        var formatListener: AudioObjectPropertyListenerBlock?
        var handler: TapHandler
    }

    static func offCooperativePool<T: Sendable>(_ work: @escaping @Sendable () throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                continuation.resume(with: Result { try work() })
            }
        }
    }

    static func makeWriter(
        outputFormat: AVAudioFormat, outputURL: URL?, sink: (@Sendable ([Float]) -> Void)?, tee: CaptureTee
    ) throws -> CaptureFileWriter {
        if let sink { return .forwarding(to: sink) }
        guard let outputURL else { throw ParolaError.captureUnavailable("no file to record to") }
        return CaptureFileWriter(file: try AVAudioFile(
            forWriting: outputURL,
            settings: outputFormat.settings,
            commonFormat: .pcmFormatFloat32,
            interleaved: false
        ), tee: tee)
    }

    /// Builds the tap, its aggregate device and the IO proc, stopped; `writer` is asked once the tap's format is known.
    /// `onFormatChange` comes from the first buffer in a new format, `onFormatRead` from the listener, buffers or not.
    static func installTap(
        _ scope: TapScope,
        outputFormat: AVAudioFormat,
        queue: DispatchQueue,
        levelMeter: LevelMeter,
        pulse: TapPulse,
        timeline: TapTimeline? = nil,
        hostTimeline: HostTimeline? = nil,
        onFormatChange: @escaping @Sendable () -> Void,
        onFormatRead: @escaping @Sendable () -> Void = {},
        writer makeWriter: () throws -> CaptureFileWriter
    ) throws -> TapParts {
        try LiveAudioSourceFactory.requireRealSystemAudio()
        let description = scope.makeDescription()
        var tap = AudioObjectID(kAudioObjectUnknown)
        guard createProcessTap(description, into: &tap) == noErr else {
            ParolaLog.error(
                .audioCapture,
                "could not create the audio process tap",
                [.count: .int(description.processes.count)]
            )
            throw ParolaError.captureUnavailable(scope.failureText)
        }

        let aggregate: [String: Any] = [
            kAudioAggregateDeviceNameKey: "Parola Process Tap",
            kAudioAggregateDeviceUIDKey: UUID().uuidString,
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceTapAutoStartKey: true,
            kAudioAggregateDeviceTapListKey: [
                [kAudioSubTapUIDKey: description.uuid.uuidString]
            ],
        ]
        var aggregateID = AudioObjectID(kAudioObjectUnknown)
        guard AudioHardwareCreateAggregateDevice(aggregate as CFDictionary, &aggregateID) == noErr else {
            AudioHardwareDestroyProcessTap(tap)
            throw ParolaError.captureUnavailable(scope.failureText)
        }

        func cleanUp() {
            AudioHardwareDestroyAggregateDevice(aggregateID)
            AudioHardwareDestroyProcessTap(tap)
        }
        func fail() -> ParolaError {
            cleanUp()
            return ParolaError.captureUnavailable(scope.failureText)
        }

        guard var asbd = try? tapFormat(of: tap), let srcFormat = AVAudioFormat(streamDescription: &asbd) else {
            throw fail()
        }
        ParolaLog.notice(
            .audioCapture, "the \(scope) tap is open, system audio permission \(SystemAudioRecordingPermission.read())",
            [.count: .int(Int(srcFormat.channelCount)), .format: .int(Int(srcFormat.sampleRate))]
        )
        guard let converter = CaptureConverter.make(from: srcFormat, to: outputFormat) else {
            throw fail()
        }
        let writer: CaptureFileWriter
        do {
            writer = try makeWriter()
        } catch {
            cleanUp()
            throw error
        }

        let reported = OSAllocatedUnfairLock(initialState: asbd)
        let handler = TapHandler(
            converter: converter,
            writer: writer,
            outputFormat: outputFormat,
            srcFormat: srcFormat,
            currentFormat: { reported.withLock { $0 } },
            onFormatChange: onFormatChange,
            onLevel: { levelMeter.record($0) },
            pulse: pulse,
            timeline: timeline,
            hostTimeline: hostTimeline
        )

        var procID: AudioDeviceIOProcID?
        let status = AudioDeviceCreateIOProcIDWithBlock(&procID, aggregateID, queue) { _, inInputData, inInputTime, _, _ in
            handler.process(bufferList: inInputData, at: HostTimeline.hostTime(of: inInputTime))
        }
        guard status == noErr, let procID else {
            throw fail()
        }
        let listener = listenForFormat(of: tap, into: reported, onRead: onFormatRead)
        return TapParts(
            tapID: tap, description: description, aggregateID: aggregateID, ioProcID: procID, formatListener: listener, handler: handler
        )
    }

    /// Never the IO queue: Core Audio waits on that one for every IO block, so a Core Audio call made there can stop it for good.
    private static let formatQueue = DispatchQueue(label: "com.parola.process-tap-format")

    /// The block a format listener runs. It returns at once and reads on `worker`, which is serial, so the last read is the newest format.
    static func formatListener(
        read: @escaping @Sendable () -> AudioStreamBasicDescription?,
        into reported: OSAllocatedUnfairLock<AudioStreamBasicDescription>,
        onRead: @escaping @Sendable () -> Void = {},
        worker: DispatchQueue = formatReader()
    ) -> AudioObjectPropertyListenerBlock {
        { _, _ in
            worker.async {
                guard let format = read() else { return }
                reported.withLock { $0 = format }
                onRead()
            }
        }
    }

    static func formatReader() -> DispatchQueue {
        DispatchQueue(label: "com.parola.process-tap-format-read", qos: .userInitiated)
    }

    private static func listenForFormat(
        of tap: AudioObjectID, into reported: OSAllocatedUnfairLock<AudioStreamBasicDescription>, onRead: @escaping @Sendable () -> Void
    ) -> AudioObjectPropertyListenerBlock? {
        let worker = formatReader()
        let listener = formatListener(read: { try? tapFormat(of: tap) }, into: reported, onRead: onRead, worker: worker)
        var address = formatAddress
        let status = AudioObjectAddPropertyListenerBlock(tap, &address, formatQueue, listener)
        guard status == noErr else {
            ParolaLog.error(.audioCapture, "could not listen for the app audio tap's format", [.count: .int(Int(status))])
            return nil
        }
        // A change made while the tap was being built came before the listener did, and nobody else will tell of it.
        worker.async {
            guard let format = try? tapFormat(of: tap) else { return }
            reported.withLock { $0 = format }
        }
        return listener
    }

    private static func stopListening(_ listener: AudioObjectPropertyListenerBlock?, to tap: AudioObjectID) {
        guard let listener else { return }
        var address = formatAddress
        AudioObjectRemovePropertyListenerBlock(tap, &address, formatQueue, listener)
    }

    private static var formatAddress: AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(
            mSelector: kAudioTapPropertyFormat, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain
        )
    }

    static func startDevice(_ parts: TapParts) -> Bool {
        guard AudioDeviceStart(parts.aggregateID, parts.ioProcID) == noErr else {
            ParolaLog.error(.audioCapture, "tap aggregate device failed to start")
            return false
        }
        return true
    }

    /// With process restore on, the system puts an app's helper back into the tap when it starts again; a creation that fails with it on is tried once without.
    private static func createProcessTap(_ description: CATapDescription, into tap: inout AudioObjectID) -> OSStatus {
        if #available(macOS 26.0, *) {
            description.isProcessRestoreEnabled = true
            let status = AudioHardwareCreateProcessTap(description, &tap)
            if status == noErr { return status }
            ParolaLog.notice(.audioCapture, "could not create the audio process tap with process restore on, trying without it")
            description.isProcessRestoreEnabled = false
            tap = AudioObjectID(kAudioObjectUnknown)
        }
        return AudioHardwareCreateProcessTap(description, &tap)
    }

    static func tapFormat(of tap: AudioObjectID) throws -> AudioStreamBasicDescription {
        var address = formatAddress
        var asbd = AudioStreamBasicDescription()
        var size = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        let status = AudioObjectGetPropertyData(tap, &address, 0, nil, &size, &asbd)
        guard status == noErr else { throw NSError(domain: NSOSStatusErrorDomain, code: Int(status)) }
        return asbd
    }

    private static func write(_ description: CATapDescription, to tap: AudioObjectID) throws {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioTapPropertyDescription,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var reference = description
        let status = withUnsafePointer(to: &reference) { pointer in
            AudioObjectSetPropertyData(tap, &address, 0, nil, UInt32(MemoryLayout<CATapDescription>.size), pointer)
        }
        guard status == noErr else { throw NSError(domain: NSOSStatusErrorDomain, code: Int(status)) }
    }

    static func tearDown(_ parts: TapParts) {
        stopListening(parts.formatListener, to: parts.tapID)
        AudioDeviceStop(parts.aggregateID, parts.ioProcID)
        AudioDeviceDestroyIOProcID(parts.aggregateID, parts.ioProcID)
        AudioHardwareDestroyAggregateDevice(parts.aggregateID)
        AudioHardwareDestroyProcessTap(parts.tapID)
    }

    public func prepare() async throws -> URL {
        await stop()
        guard let outputURL else { throw ParolaError.captureUnavailable("a sample capture keeps no file") }
        if let captureFailure {
            ParolaLog.error(.audioRecording, "app audio take cut short by a write failure")
            throw CaptureInterrupted(url: outputURL, reason: captureFailure)
        }
        return outputURL
    }

    public func inFlightURL() async -> URL? { outputURL }

    public func setPaused(_ paused: Bool) async {
        handler?.setPaused(paused)
        timeline.setPaused(paused)
        takeTime?.setPaused(paused, at: AudioGetCurrentHostTime())
        wait?.setPaused(paused)
        wait?.writer.setPaused(paused)
    }

    public func setTee(_ tee: (@Sendable ([Float]) -> Void)?) async {
        self.tee.set(tee)
    }

    public func whenWriteFails(_ handler: @escaping @Sendable (String) -> Void) async {
        tee.setWriteFailed(handler)
    }

    public func whenTargetsGone(_ handler: @escaping @Sendable () -> Void) async {
        await watch(watchedObjects, handler)
    }

    public func watchedProcessObjects() async -> [UInt32] { watchedObjects }

    public func rewatchTargets(_ survivors: [UInt32], _ handler: @escaping @Sendable () -> Void) async {
        await watch(survivors, handler)
    }

    public func retarget(to objects: [UInt32]) async -> Bool {
        if wait != nil { return await startWaitedTap(on: objects) }
        await untilRebuilt()
        guard !objects.isEmpty, !cancelled, !rebuilding, ioProcID != nil, let description = tapDescription else {
            ParolaLog.notice(.audioCapture, "app audio tap not retargeted, it is not running")
            return false
        }
        if retargetInPlace(description, to: objects) {
            ParolaLog.notice(.audioCapture, "app audio tap follows a new audio process", [.count: .int(objects.count)])
            return true
        }
        guard await rebuild(on: objects) else { return false }
        await track?.rebuilt(on: signature())
        return true
    }

    private func retargetInPlace(_ description: CATapDescription, to objects: [AudioObjectID]) -> Bool {
        let previous = description.processes
        func putBack() {
            description.processes = previous
            try? Self.write(description, to: tapID)
        }
        let before: AudioStreamBasicDescription
        do { before = try Self.tapFormat(of: tapID) } catch { return couldNotRetarget(error) }
        description.processes = objects
        do { try Self.write(description, to: tapID) } catch {
            description.processes = previous
            return couldNotRetarget(error)
        }
        let after: AudioStreamBasicDescription
        do { after = try Self.tapFormat(of: tapID) } catch {
            putBack()
            return couldNotRetarget(error)
        }
        guard after.mSampleRate == before.mSampleRate, after.mChannelsPerFrame == before.mChannelsPerFrame else {
            putBack()
            ParolaLog.notice(.audioCapture, "app audio tap changed format when retargeted, building a new one")
            return false
        }
        return true
    }

    /// A new tap on `objects` takes over the running one's writer, so the take goes on in the same file; the old one stops only once the new one is built.
    private func rebuild(on objects: [AudioObjectID]) async -> Bool {
        guard let writer = handler?.writer else { return false }
        rebuilding = true
        defer { rebuilding = false }
        let output = outputFormat
        let queue = callbackQueue
        let meter = levelMeter
        let pulse = pulse
        let takeTime = takeTime, captionTime = takeTime == nil ? timeline : nil
        let formatChanged = formatChangeHook()
        let parts: TapParts
        do {
            parts = try await Self.offCooperativePool {
                try Self.installTap(
                    .processes(objects), outputFormat: output, queue: queue, levelMeter: meter, pulse: pulse, timeline: captionTime,
                    hostTimeline: takeTime, onFormatChange: formatChanged
                ) { writer }
            }
        } catch {
            ParolaLog.error(.audioCapture, "could not rebuild the app audio tap", [.error: .error(error)])
            return false
        }
        guard !cancelled, let oldProc = ioProcID, aggregateID != kAudioObjectUnknown else {
            Self.tearDown(parts)
            return false
        }
        AudioDeviceStop(aggregateID, oldProc)
        guard Self.startDevice(parts) else {
            AudioDeviceStart(aggregateID, oldProc)
            Self.tearDown(parts)
            return false
        }
        AudioDeviceDestroyIOProcID(aggregateID, oldProc)
        teardownAll()
        adopt(parts)
        ParolaLog.notice(.audioCapture, "app audio tap rebuilt on a new audio process", [.count: .int(objects.count)])
        return true
    }

    /// The first tap of a take that waited: the wait goes into the file as silence just before the app's audio starts.
    private func startWaitedTap(on objects: [AudioObjectID]) async -> Bool {
        guard !objects.isEmpty, !cancelled, !rebuilding, let writer = wait?.writer else { return false }
        rebuilding = true
        defer { rebuilding = false }
        let output = outputFormat
        let queue = callbackQueue
        let meter = levelMeter
        let pulse = pulse
        let takeTime = takeTime, captionTime = takeTime == nil ? timeline : nil
        let formatChanged = formatChangeHook()
        let parts: TapParts
        do {
            parts = try await Self.offCooperativePool {
                try Self.installTap(
                    .processes(objects), outputFormat: output, queue: queue, levelMeter: meter, pulse: pulse, timeline: captionTime,
                    hostTimeline: takeTime, onFormatChange: formatChanged
                ) { writer }
            }
        } catch {
            ParolaLog.error(.audioCapture, "could not start the app audio tap the take waited for", [.error: .error(error)])
            return false
        }
        guard !cancelled, let waited = wait else {
            Self.tearDown(parts)
            return false
        }
        if takeTime == nil { writer.writeSilence(waited.elapsed, format: output) }
        guard Self.startDevice(parts) else {
            Self.tearDown(parts)
            return false
        }
        wait = nil
        adopt(parts)
        ParolaLog.notice(.audioCapture, "app audio tap started on the app's first audio process", [.count: .int(objects.count)])
        await watchTrack()
        return true
    }

    private func couldNotRetarget(_ error: any Error) -> Bool {
        ParolaLog.error(.audioCapture, "could not retarget the app audio tap", [.error: .error(error)])
        return false
    }

    public func followArrivals(from targets: @escaping @Sendable () -> [UInt32]) async {
        arrivals = targets
    }

    private func watch(_ objects: [AudioObjectID], _ handler: @escaping @Sendable () -> Void) async {
        endWatch?.cancel()
        guard !cancelled else { return }
        watchedObjects = objects
        endWatch = ProcessEndWatch(
            objects: objects, currentObjects: processList, arrivals: arrivals, subscribe: subscribeToProcessList, onGone: handler
        )
    }

    public func cancel() async {
        discarded = true
        await stop()
        removeDiscardedFile()
    }

    /// A setup still running when cancel() lands creates the file afterwards, so a discarded source removes it again when the setup returns.
    private func removeDiscardedFile() {
        guard discarded, let outputURL else { return }
        try? FileManager.default.removeItem(at: outputURL)
    }

    private func stop() async {
        cancelled = true
        let stoppedAt = AudioGetCurrentHostTime()
        writingQuiet?.cancel()
        writingQuiet = nil
        var ranOnQuiet = false
        releaseRebuildWaiters()
        for unsubscribe in stopListening { unsubscribe() }
        stopListening = []
        let watching = track
        track = nil
        endWatch?.cancel()
        endWatch = nil
        defer { levelMeter.reset(keepingEnd: !ranOnQuiet) }
        if let ioProcID, aggregateID != kAudioObjectUnknown {
            AudioDeviceStop(aggregateID, ioProcID)
            AudioDeviceDestroyIOProcID(aggregateID, ioProcID)
        }
        ioProcID = nil
        teardownAll()
        await watching?.stop()
        if let waited = wait {
            wait = nil
            await callbackQueue.drain()
            if takeTime != nil {
                ranOnQuiet = writeLastQuiet(to: waited.writer, endingAt: stoppedAt)
            } else if !discarded {
                waited.writer.writeSilence(waited.elapsed, format: outputFormat)
            }
            waited.writer.close()
            captureFailure = waited.writer.failure
        }
        // Hand the handler off before the drain await: a second stop that interleaves there must not
        // clear the failure this one is about to latch.
        let stopping = handler
        handler = nil
        guard let stopping else { return }
        await callbackQueue.drain()
        ranOnQuiet = writeLastQuiet(to: stopping.writer, endingAt: stoppedAt)
        captureFailure = stopping.failure
        stopping.writer.close()
    }

    /// What an app that was quiet up to the Stop, or up to the pause a take is stopped in, still owes the file; false when nothing.
    private func writeLastQuiet(to writer: CaptureFileWriter, endingAt stoppedAt: UInt64) -> Bool {
        guard !discarded, let tail = takeTime?.close(at: stoppedAt) else { return false }
        writer.setPaused(false)
        writer.writeSilence(tail, format: outputFormat)
        return true
    }

    private func teardownAll() {
        if aggregateID != kAudioObjectUnknown {
            AudioHardwareDestroyAggregateDevice(aggregateID)
            aggregateID = AudioObjectID(kAudioObjectUnknown)
        }
        teardownTap()
    }

    private func teardownTap() {
        tapDescription = nil
        Self.stopListening(formatListener, to: tapID)
        formatListener = nil
        if tapID != kAudioObjectUnknown {
            AudioHardwareDestroyProcessTap(tapID)
            tapID = AudioObjectID(kAudioObjectUnknown)
        }
    }
}

/// Calls `onGone` once, when any watched process object has left the process list, or when `arrivals` lists one not there at the start; a running but silent process keeps its object.
final class ProcessEndWatch: Sendable {
    typealias Unsubscribe = @Sendable () -> Void

    private struct State {
        var finished = false
        var unsubscribe: Unsubscribe = {}
    }

    private let objects: Set<AudioObjectID>
    private let currentObjects: @Sendable () -> [AudioObjectID]
    private let arrivals: (@Sendable () -> [AudioObjectID])?
    private let seen: Set<AudioObjectID>
    private let onGone: @Sendable () -> Void
    private let state = OSAllocatedUnfairLock(initialState: State())

    init(
        objects: [AudioObjectID],
        currentObjects: @escaping @Sendable () -> [AudioObjectID],
        arrivals: (@Sendable () -> [AudioObjectID])? = nil,
        subscribe: @Sendable (@escaping @Sendable () -> Void) -> Unsubscribe,
        onGone: @escaping @Sendable () -> Void
    ) {
        self.objects = Set(objects)
        self.currentObjects = currentObjects
        self.arrivals = arrivals
        seen = self.objects.union(arrivals?() ?? [])
        self.onGone = onGone
        let unsubscribe = subscribe { [weak self] in self?.check() }
        let cancelledAlready = state.withLock { state -> Bool in
            state.unsubscribe = unsubscribe
            return state.finished
        }
        if cancelledAlready { unsubscribe() }
        check()
    }

    func check() {
        guard !state.withLock({ $0.finished }), !objects.isSubset(of: currentObjects()) || hasArrival() else { return }
        guard let unsubscribe = finish() else { return }
        unsubscribe()
        onGone()
    }

    private func hasArrival() -> Bool {
        arrivals?().contains { !seen.contains($0) } ?? false
    }

    func cancel() {
        finish()?()
    }

    private func finish() -> Unsubscribe? {
        state.withLock { state in
            guard !state.finished else { return nil }
            state.finished = true
            return state.unsubscribe
        }
    }

    static let listenToHardware: @Sendable (@escaping @Sendable () -> Void) -> Unsubscribe = { notify in
        ProcessListObserver.observe(on: DispatchQueue(label: "com.parola.process-end-watch"), notify)
    }
}

// Unchecked Sendable: mutated only on the serial IO queue passed to
// AudioDeviceCreateIOProcIDWithBlock; `stop()` synchronises with that queue before release.
@available(macOS 14.2, *)
final class TapHandler: @unchecked Sendable {
    private var converter: AVAudioConverter
    let writer: CaptureFileWriter
    private let outputFormat: AVAudioFormat
    private var srcFormat: AVAudioFormat
    private var sourceFormats: SourceFormatCache
    private var converts = true
    private let currentFormat: @Sendable () -> AudioStreamBasicDescription
    private let onFormatChange: @Sendable () -> Void
    private let onLevel: @Sendable (Float) -> Void
    private var sampleScratch: AVAudioPCMBuffer?
    private var outputScratch: AVAudioPCMBuffer?
    private let pulse: TapPulse?
    private let timeline: TapTimeline?
    private let timelineID: Int
    private let hostTimeline: HostTimeline?
    private var isReplaced = false

    var failure: String? { writer.failure }

    init(
        converter: AVAudioConverter,
        writer: CaptureFileWriter,
        outputFormat: AVAudioFormat,
        srcFormat: AVAudioFormat,
        currentFormat: @escaping @Sendable () -> AudioStreamBasicDescription,
        onFormatChange: @escaping @Sendable () -> Void,
        onLevel: @escaping @Sendable (Float) -> Void,
        pulse: TapPulse? = nil,
        timeline: TapTimeline? = nil,
        hostTimeline: HostTimeline? = nil
    ) {
        self.converter = converter
        self.writer = writer
        self.outputFormat = outputFormat
        self.srcFormat = srcFormat
        self.currentFormat = currentFormat
        self.onFormatChange = onFormatChange
        self.onLevel = onLevel
        self.pulse = pulse
        self.timeline = timeline
        timelineID = timeline?.newWriter() ?? 0
        self.hostTimeline = hostTimeline
        sourceFormats = SourceFormatCache(seeded: srcFormat, madeFrom: currentFormat())
    }

    func setPaused(_ paused: Bool) {
        writer.setPaused(paused)
    }

    /// Another tap writes the take's file from here on, so a buffer this one still brings is dropped; runs on the IO queue.
    func replaced() {
        isReplaced = true
    }

    /// `hostTime` stamps the buffer's first frame, which only a host timeline reads.
    func process(bufferList: UnsafePointer<AudioBufferList>, at hostTime: UInt64? = nil) {
        guard !isReplaced else { return }
        pulse?.beat()
        let arrival = timeline?.now()
        guard followFormat(), !writer.isPaused, let copy = ProcessTapSampleCopy.copy(
            bufferList: bufferList,
            srcFormat: srcFormat,
            reusing: &sampleScratch
        ) else { return }

        guard let outBuffer = StreamChunkConverter.convert(
            chunk: copy,
            with: converter,
            to: outputFormat,
            reusing: &outputScratch
        ) else { return }
        if let timeline, let arrival {
            let length = Duration.seconds(Double(copy.frameLength) / copy.format.sampleRate)
            if let gap = timeline.gap(before: length, arrivedAt: arrival, from: timelineID) {
                ParolaLog.notice(.audioCapture, "filled the app audio tap's gap with silence", [.elapsed: .duration(gap)])
                writer.writeSilence(gap, format: outputFormat)
            }
        }
        if let hostTimeline {
            let now = AudioGetCurrentHostTime()
            let length = AudioConvertNanosToHostTime(UInt64((Double(copy.frameLength) / copy.format.sampleRate * 1e9).rounded()))
            let start = min(hostTime ?? now - length, now)
            switch hostTimeline.lateness(from: start, to: start + length) {
            case .wholly?: return
            case .partly(let late)?: outBuffer.dropFirst(AVAudioFrameCount(late.wallSeconds * outputFormat.sampleRate))
            case nil: break
            }
            if let gap = hostTimeline.gap(from: start, to: start + length) { writer.writeSilence(gap, format: outputFormat) }
            if !AudioLevel.isAllZeros(outBuffer) { pulse?.heard() }
        }
        writer.write(outBuffer)
        onLevel(AudioLevel.loudestChannel(of: copy))
    }

    /// Writes a stretch with no buffers as silence while it lasts, up to `hostTime`; runs on the IO queue, as `process` does.
    func writeQuiet(upTo hostTime: UInt64) {
        guard !writer.isPaused, let frames = hostTimeline?.quiet(upTo: hostTime, sampleRate: outputFormat.sampleRate) else { return }
        writer.writeSilence(frames: frames, format: outputFormat)
        onLevel(0)
    }

    /// A tap whose format moved, as it does when the output device changes, converts from the new one at once; false drops the buffer while that format can't be converted.
    private func followFormat() -> Bool {
        guard let format = sourceFormats.format(for: currentFormat()) else { return false }
        guard format !== srcFormat else { return converts }
        ParolaLog.notice(
            .audioCapture, "app audio tap format changed",
            [.count: .int(Int(format.channelCount)), .format: .int(Int(format.sampleRate))]
        )
        srcFormat = format
        onFormatChange()
        guard let converted = CaptureConverter.make(from: format, to: outputFormat) else {
            converts = false
            return false
        }
        converter = converted
        converts = true
        return true
    }
}

/// Where an app tap's audio last ended on the take's clock, shared by every tap a take builds in turn, as the microphone keeps
/// it: the tap that takes over writes what the others missed as silence, across any number of rebuilds that brought nothing,
/// with the take's pauses left out and at most `longestFill`.
final class TapTimeline: Sendable {
    static let longestFill: Duration = .seconds(30)

    private struct State {
        var lastEnd: ContinuousClock.Instant?
        var lastWriter: Int?
        /// The part of a gap that came before a pause.
        var carried: Duration?
        var writers = 0
    }

    private let state = OSAllocatedUnfairLock(initialState: State())
    /// Arrival times, not a tap's host times, which aren't trusted across taps.
    let now: @Sendable () -> ContinuousClock.Instant

    init(now: @escaping @Sendable () -> ContinuousClock.Instant = { .now }) {
        self.now = now
    }

    func newWriter() -> Int {
        state.withLock { state in
            state.writers += 1
            return state.writers
        }
    }

    /// The silence `writer` puts before a chunk `length` long that arrived at `arrival`; none while the same tap writes on.
    func gap(before length: Duration, arrivedAt arrival: ContinuousClock.Instant, from writer: Int) -> Duration? {
        state.withLock { state in
            defer {
                state.lastEnd = arrival
                state.lastWriter = writer
            }
            guard state.lastWriter != writer, let last = state.lastEnd else { return nil }
            let gap = last.duration(to: arrival) - length
            return gap > .milliseconds(50) ? min(gap, Self.longestFill) : nil
        }
    }

    /// A pause is a cut in the take, not a gap: what was missed before it is carried over, the paused time is not.
    func setPaused(_ paused: Bool) {
        let moment = now()
        state.withLock { state in
            if paused {
                if let last = state.lastEnd { state.carried = (state.carried ?? .zero) + last.duration(to: moment) }
                state.lastEnd = nil
            } else if let carried = state.carried {
                state.lastEnd = moment - carried
                state.carried = nil
            }
        }
    }
}

/// Copies samples out of an IO proc's buffer list into a PCM buffer. The list belongs to
/// Core Audio for the length of the callback only.
enum ProcessTapSampleCopy {
    /// Copies into `scratch`, growing it when a callback delivers more frames. The returned buffer
    /// is the scratch itself, so the caller must be done with it before the next callback.
    static func copy(
        bufferList: UnsafePointer<AudioBufferList>,
        srcFormat: AVAudioFormat,
        reusing scratch: inout AVAudioPCMBuffer?
    ) -> AVAudioPCMBuffer? {
        let bytesPerFrame = srcFormat.streamDescription.pointee.mBytesPerFrame
        guard bytesPerFrame > 0 else { return nil }
        let frameCount = bufferList.pointee.mBuffers.mDataByteSize / bytesPerFrame
        guard frameCount > 0 else { return nil }
        if (scratch?.frameCapacity ?? 0) < frameCount || scratch?.format != srcFormat {
            scratch = AVAudioPCMBuffer(pcmFormat: srcFormat, frameCapacity: frameCount)
        }
        guard let copy = scratch else { return nil }
        copy.frameLength = frameCount

        let src = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: bufferList))
        let dst = UnsafeMutableAudioBufferListPointer(copy.mutableAudioBufferList)
        for (index, buffer) in src.enumerated() where index < dst.count {
            guard let from = buffer.mData, let to = dst[index].mData else { continue }
            let bytes = min(buffer.mDataByteSize, dst[index].mDataByteSize)
            memcpy(to, from, Int(bytes))
        }
        return copy
    }
}

/// Raw enumeration of `kAudioHardwarePropertyProcessObjectList`, shared by callers matching by bundle ID or by PID.
enum AudioProcessObjectList {
    static func current() -> [AudioObjectID] {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyProcessObjectList,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var dataSize: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &dataSize) == noErr,
              dataSize > 0 else { return [] }
        var objects = [AudioObjectID](repeating: 0, count: Int(dataSize) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &dataSize, &objects) == noErr else {
            return []
        }
        return Array(objects.prefix(Int(dataSize) / MemoryLayout<AudioObjectID>.size))
    }

    static func isRunningOutput(_ processObject: AudioObjectID) -> Bool? {
        flag(kAudioProcessPropertyIsRunningOutput, of: processObject)
    }

    static func isRunningInput(_ processObject: AudioObjectID) -> Bool? {
        flag(kAudioProcessPropertyIsRunningInput, of: processObject)
    }

    static func pid(of processObject: AudioObjectID) -> pid_t? {
        var address = propertyAddress(kAudioProcessPropertyPID)
        var value: pid_t = 0
        var size = UInt32(MemoryLayout<pid_t>.size)
        guard AudioObjectGetPropertyData(processObject, &address, 0, nil, &size, &value) == noErr else { return nil }
        return value
    }

    static func bundleID(of processObject: AudioObjectID) -> String? {
        var address = propertyAddress(kAudioProcessPropertyBundleID)
        var value: CFString = "" as CFString
        var dataSize = UInt32(MemoryLayout<CFString>.size)
        let status = withUnsafeMutablePointer(to: &value) { ptr in
            AudioObjectGetPropertyData(processObject, &address, 0, nil, &dataSize, ptr)
        }
        guard status == noErr else { return nil }
        let string = value as String
        return string.isEmpty ? nil : string
    }

    private static func flag(_ selector: AudioObjectPropertySelector, of processObject: AudioObjectID) -> Bool? {
        var address = propertyAddress(selector)
        var value: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        guard AudioObjectGetPropertyData(processObject, &address, 0, nil, &size, &value) == noErr else { return nil }
        return value != 0
    }

    private static func propertyAddress(_ selector: AudioObjectPropertySelector) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(
            mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain
        )
    }
}

#endif
