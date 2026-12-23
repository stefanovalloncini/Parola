import Foundation
import ParolaCore
import ParolaSpeech

enum VoiceDownloadStart: Equatable {
    case started
    case needsAcknowledgement
    case busy
    case unavailable
}

extension AppModel {
    static let supertonicAcknowledgedKey = "readAloudSupertonicAcknowledged"

    var voiceDownloadsAllowed: Bool {
        !managedConfiguration.disableModelDownloads && (readAloud.mockVoice?.offersDownloads ?? true)
    }

    private static let voiceSpeedsKey = "readAloudVoiceSpeeds"

    var supertonicAcknowledged: Bool { defaults.bool(forKey: Self.supertonicAcknowledgedKey) }

    func refreshVoicesOnDisk() {
        let neural = readAloud.neuralVoices
        let installed = neural.installedPacks()
        voiceDownloads.setInstalled(
            VoiceCatalog.readablePacks.filter { installed.contains($0.id) }
                .map { VoiceDownloadBoard.Installed(pack: $0, bytes: neural.sizeOnDisk($0)) },
            incomplete: VoiceCatalog.readablePacks.reduce(into: [:]) { $0[$1.id] = neural.incomplete($1) }
        )
    }

    @discardableResult
    func downloadVoice(_ voice: VoiceID, for language: String) -> VoiceDownloadStart {
        let board = voiceDownloads
        guard voiceDownloadsAllowed, let pack = VoiceCatalog.pack(for: voice), pack.hasRenderer,
              !readAloud.appleInventory.installedPacks.contains(pack.id) else { return .unavailable }
        guard !board.isBusy else { return .busy }
        if pack.licence?.requiresAcknowledgement == true, !supertonicAcknowledged {
            board.acknowledgement = .init(voice: voice, language: language)
            return .needsAcknowledgement
        }
        let key = ReadAloudVoices.key(for: language)
        board.begin(.init(pack: pack.id, voice: voice, language: language))
        readAloud.setPending(voice, forLanguage: key)
        let parked = parkedPrompt(for: key)
        let hasApple = ReadAloudVoices.hasAppleVoice(for: language, in: readAloud.appleInventory)
        if let prompt = readAloud.voicePrompt, prompt.switchesReading, ReadAloudVoices.key(for: prompt.language) == key {
            readAloud.dismissVoicePrompt()
        } else if let parked, hasApple {
            readAloud.dismissVoicePrompt()
            Task { await readAloud(parked.request, origin: parked.origin) }
        } else {
            board.parked = parked
        }
        fetch(pack, voice: voice, language: language)
        return .started
    }

    /// Goes on with a voice an earlier launch left unfinished. Nobody's pick changes: the voice is there to use once it is whole.
    func resumeVoiceDownload(_ id: String) {
        guard voiceDownloadsAllowed, !voiceDownloads.isBusy, let pack = VoiceCatalog.pack(id: id), pack.hasRenderer,
              !readAloud.neuralVoices.installedPacks().contains(id),
              let language = pack.voicesByLanguage.keys.min(), let voice = pack.voicesByLanguage[language]?.first?.id else { return }
        guard pack.licence?.requiresAcknowledgement != true || supertonicAcknowledged else { return }
        voiceDownloads.begin(.init(pack: id, voice: voice, language: language))
        fetch(pack, voice: voice, language: language)
    }

    private func fetch(_ pack: VoicePack, voice: VoiceID, language: String) {
        let key = ReadAloudVoices.key(for: language)
        let neural = readAloud.neuralVoices
        let lane = modelDownload.lane
        let held = voiceDownloads.incomplete[pack.id].map { $0.reason == .interrupted ? Double($0.heldBytes) : 0 } ?? 0
        voiceDownloads.task = Task { [weak self] in
            do {
                try await lane.run(
                    pack.id, title: ReadAloudVoices.packTitle(pack), bytes: pack.sizeBytes, from: min(0.99, held / Double(pack.sizeBytes))
                ) { progress in
                    do {
                        try await neural.download(pack, progress)
                    } catch VoiceStore.Failure.downloadFailed(let pack, let reason) {
                        throw ParolaError.modelDownloadFailed(pack, underlying: reason)
                    }
                }
                let sample = ReadAloudVoices.neuralPreview(language: language).language
                await neural.prewarm(voice, sample)
                if pack.maxRealTimeFactor != nil, await self?.checkVoiceSpeed(pack, voice: voice) == false {
                    self?.finishVoiceDownloadUnused(key: key)
                    return
                }
                await self?.completeVoiceDownload(voice: voice, key: key)
            } catch is CancellationError {
                await neural.discardUnfinished(pack)
                self?.failVoiceDownload(.cancelled, key: key)
            } catch VoiceStore.Failure.notEnoughSpace(let needed, _) {
                self?.failVoiceDownload(.notEnoughSpace(neededBytes: needed), key: key)
            } catch {
                self?.failVoiceDownload(.failed, key: key)
            }
        }
    }

    private func parkedPrompt(for key: String) -> VoiceDownloadBoard.Parked? {
        guard let prompt = readAloud.voicePrompt, prompt.mode == .choose,
              ReadAloudVoices.key(for: prompt.language) == key, let request = prompt.request else { return nil }
        return .init(promptID: prompt.id, request: request, origin: prompt.origin)
    }

    func cancelVoiceDownload() {
        voiceDownloads.task?.cancel()
    }

    func awaitVoiceDownload() async {
        await voiceDownloads.task?.value
    }

    func answerVoiceAcknowledgement(accept: Bool) {
        guard let pending = voiceDownloads.acknowledgement else { return }
        voiceDownloads.acknowledgement = nil
        guard accept else { return }
        defaults.set(true, forKey: Self.supertonicAcknowledgedKey)
        downloadVoice(pending.voice, for: pending.language)
    }

    private func completeVoiceDownload(voice: VoiceID, key: String) async {
        let board = voiceDownloads
        let parked = board.parked
        let isStillWanted = readAloud.pendingVoices[key] == voice
        board.parked = nil
        board.finish()
        readAloud.clearPending(key)
        readAloud.refreshVoices()
        refreshVoicesOnDisk()
        guard isStillWanted else { return }
        settings.readAloudVoices[key] = voice
        if let parked, readAloud.voicePrompt?.id == parked.promptID {
            readAloud.dismissVoicePrompt()
            await readAloud(parked.request, using: voice, origin: parked.origin)
        } else if let item = readAloud.item, ReadAloudVoices.key(for: item.language) == key, item.voice != voice {
            await readAloud.switchVoice(to: voice)
        }
    }

    private func finishVoiceDownloadUnused(key: String) {
        voiceDownloads.parked = nil
        voiceDownloads.finish()
        readAloud.clearPending(key)
        readAloud.refreshVoices()
        refreshVoicesOnDisk()
    }

    /// Measures how fast this Mac renders a pack that has a speed limit, keeps the result for this macOS build, and says whether the pack may be used.
    @discardableResult
    func checkVoiceSpeed(_ pack: VoicePack, voice: VoiceID) async -> Bool {
        guard let limit = pack.maxRealTimeFactor, let language = pack.voicesByLanguage.keys.first else { return true }
        guard let factor = await readAloud.neuralVoices.speed(voice, language) else { return true }
        var stored = Self.storedVoiceSpeedEntries(in: defaults).filter { $0.key.hasSuffix(Self.voiceSpeedBuildSuffix) }
        stored[Self.voiceSpeedKey(pack.id)] = factor
        defaults.set(stored, forKey: Self.voiceSpeedsKey)
        voiceDownloads.record(speed: factor, for: pack.id)
        return factor <= limit
    }

    func testVoiceSpeedAgain(_ pack: VoicePack) async {
        guard let language = pack.voicesByLanguage.keys.first,
              let voice = pack.voicesByLanguage[language]?.first?.id, !voiceDownloads.testing.contains(pack.id) else { return }
        voiceDownloads.setTesting(pack.id, to: true)
        await readAloud.neuralVoices.prewarm(voice, language)
        await checkVoiceSpeed(pack, voice: voice)
        voiceDownloads.setTesting(pack.id, to: false)
    }

    private func forgetVoiceSpeed(of pack: String) {
        var stored = Self.storedVoiceSpeedEntries(in: defaults)
        stored[Self.voiceSpeedKey(pack)] = nil
        defaults.set(stored, forKey: Self.voiceSpeedsKey)
        voiceDownloads.record(speed: nil, for: pack)
    }

    private static var voiceSpeedBuildSuffix: String { "@\(ProcessInfo.processInfo.operatingSystemVersionString)" }

    private static func voiceSpeedKey(_ pack: String) -> String {
        pack + voiceSpeedBuildSuffix
    }

    private static func storedVoiceSpeedEntries(in defaults: UserDefaults) -> [String: Double] {
        defaults.dictionary(forKey: voiceSpeedsKey) as? [String: Double] ?? [:]
    }

    static func storedVoiceSpeeds(in defaults: UserDefaults) -> [String: Double] {
        let suffix = voiceSpeedBuildSuffix
        return storedVoiceSpeedEntries(in: defaults).reduce(into: [:]) { result, entry in
            guard entry.key.hasSuffix(suffix) else { return }
            result[String(entry.key.dropLast(suffix.count))] = entry.value
        }
    }

    private func failVoiceDownload(_ failure: VoiceDownloadBoard.Failure, key: String) {
        voiceDownloads.parked = nil
        voiceDownloads.fail(failure)
        readAloud.clearPending(key)
        readAloud.refreshVoices()
        refreshVoicesOnDisk()
    }

    func deleteVoicePack(_ id: String) async {
        guard let pack = VoiceCatalog.pack(id: id), !voiceDownloads.deleting.contains(id) else { return }
        if readAloud.usesPack(id) {
            await readAloud.stop()
        }
        await readAloud.stopPreview()
        voiceDownloads.beginDeleting(id)
        do {
            try await readAloud.neuralVoices.delete(pack)
            forgetVoiceSpeed(of: id)
            voiceDownloads.endDeleting(id)
        } catch {
            voiceDownloads.endDeleting(id, failure: String(localized: "Couldn't delete \(ReadAloudVoices.packTitle(pack))."))
        }
        readAloud.refreshVoices()
        refreshVoicesOnDisk()
    }
}
