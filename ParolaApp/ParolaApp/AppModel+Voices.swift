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

    var supertonicAcknowledged: Bool { defaults.bool(forKey: Self.supertonicAcknowledgedKey) }

    func refreshVoicesOnDisk() {
        let neural = readAloud.neuralVoices
        let installed = neural.installedPacks()
        voiceDownloads.setInstalled(
            VoiceCatalog.readablePacks.filter { installed.contains($0.id) }
                .map { VoiceDownloadBoard.Installed(pack: $0, bytes: neural.sizeOnDisk($0)) }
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
        if let parked, hasApple {
            readAloud.dismissVoicePrompt()
            Task { await readAloud(parked.request, origin: parked.origin) }
        } else {
            board.parked = parked
        }
        let neural = readAloud.neuralVoices
        board.task = Task { [weak self] in
            do {
                try await neural.download(pack) { fraction in
                    Task { @MainActor in self?.voiceDownloads.advance(to: fraction) }
                }
                let sample = ReadAloudVoices.neuralPreview(language: language).language
                await neural.prewarm(voice, sample)
                await self?.completeVoiceDownload(voice: voice, key: key)
            } catch is CancellationError {
                self?.failVoiceDownload(.cancelled, key: key)
            } catch VoiceStore.Failure.notEnoughSpace(let needed, _) {
                self?.failVoiceDownload(.notEnoughSpace(neededBytes: needed), key: key)
            } catch {
                self?.failVoiceDownload(.failed, key: key)
            }
        }
        return .started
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
        readAloudVoices[key] = voice
        if let parked, readAloud.voicePrompt?.id == parked.promptID {
            readAloud.dismissVoicePrompt()
            await readAloud(parked.request, using: voice, origin: parked.origin)
        } else if let item = readAloud.item, ReadAloudVoices.key(for: item.language) == key, item.voice != voice {
            await readAloud.switchVoice(to: voice)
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
        if let item = readAloud.item, case .neural(let owner, _) = item.voice.kind, owner == id {
            await readAloud.stop()
        }
        await readAloud.stopPreview()
        voiceDownloads.beginDeleting(id)
        do {
            try await readAloud.neuralVoices.delete(pack)
            voiceDownloads.endDeleting(id)
        } catch {
            voiceDownloads.endDeleting(id, failure: String(localized: "Couldn't delete \(pack.displayName)."))
        }
        readAloud.refreshVoices()
        refreshVoicesOnDisk()
    }
}
