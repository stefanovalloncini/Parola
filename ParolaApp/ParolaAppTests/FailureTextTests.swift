import Foundation
import Testing
@testable import Parola
import ParolaCore
#if canImport(FoundationModels)
import FoundationModels
#endif

@Suite("Failure text", .timeLimit(.minutes(1)))
struct FailureTextTests {
    private func bundle(_ language: String) throws -> Bundle {
        let path = try #require(Bundle.main.path(forResource: language, ofType: "lproj"))
        return try #require(Bundle(path: path))
    }

    private struct Unlisted: LocalizedError {
        var errorDescription: String? { "Something only the system knows." }
    }

    @Test("ParolaError cases read in Italian")
    func parolaErrors() throws {
        let it = try bundle("it")
        let file = URL(fileURLWithPath: "/tmp/riunione.m4a")
        #expect(FailureText.message(for: ParolaError.modelNotFound("small"), bundle: it)
            == "Il modello small non è ancora stato scaricato. Scaricalo da Impostazioni › Modelli locali.")
        #expect(FailureText.message(for: ParolaError.unknownModel("smal", suggestion: "small"), bundle: it)
            == "Modello “smal” sconosciuto. Intendevi “small”?")
        #expect(FailureText.message(for: ParolaError.featureDisabled(.batch), bundle: it)
            == "Funzione disattivata dalla tua organizzazione: Trascrizione in batch.")
        #expect(FailureText.message(for: ParolaError.fileMissing(file), bundle: it)
            == "Parola non è riuscita a trovare riunione.m4a.")
        #expect(FailureText.message(for: ParolaError.audioLoadFailed(file, underlying: "x"), bundle: it)
            == "Parola non è riuscita a caricare l'audio di riunione.m4a. Il file è danneggiato o in un formato che Parola non può leggere.")
        #expect(FailureText.message(for: ParolaError.unreadableFile(name: "a.m4a", reason: "The file is empty."), bundle: it)
            == "Parola non è riuscita a leggere a.m4a. Il file è vuoto.")
        #expect(FailureText.message(for: ParolaError.unreadableFile(name: "lezione.mp4", reason: FixedFailureText.audioPartlyUndecodable), bundle: it)
            == "Parola non è riuscita a leggere lezione.mp4. macOS non riesce a decodificare parte del suo audio. Installa ffmpeg con Homebrew (brew install ffmpeg) e riprova.")
        #expect(FailureText.message(for: ParolaError.unreadableFile(name: "lezione.mp4", reason: FixedFailureText.audioUndecodable), bundle: it)
            == "Parola non è riuscita a leggere lezione.mp4. macOS non riesce a decodificare parte del suo audio, e nemmeno ffmpeg ci è riuscito.")
        #expect(FailureText.message(for: ParolaError.fileReadTimedOut(name: "a.m4a"), bundle: it)
            == "Parola non è riuscita a leggere a.m4a in tempo.")
        #expect(FailureText.message(for: ParolaError.fileAccessNotAllowed(name: "a.m4a", folder: .downloads), bundle: it)
            == "Parola non ha avuto il permesso di leggere a.m4a. Consentile di usare la cartella Download in Impostazioni di Sistema → Privacy e sicurezza → File e cartelle, poi riprova.")
        #expect(FailureText.message(for: ParolaError.transcriptionFailed("WhisperKit returned no results"), bundle: it)
            == "Trascrizione non riuscita: Il modello non ha restituito alcun testo.")
        #expect(FailureText.message(for: ParolaError.engineLoadFailed("model not loaded"), bundle: it)
            == "Trascrizione non riuscita: Il modello vocale non è caricato.")
        #expect(FailureText.message(for: ParolaError.invalidLanguage("xx"), bundle: it) == "Codice lingua non valido: xx")
        #expect(FailureText.message(for: ParolaError.engineNotRegistered("whisper"), bundle: it)
            == "Questo motore vocale non è disponibile in questa build.")
        #expect(FailureText.message(for: ParolaError.policyRestricted("Model downloads are disabled by a managed policy."), bundle: it)
            == "La tua organizzazione ha disattivato il download dei modelli.")
        #expect(FailureText.message(for: ParolaError.ioError("This entry has no audio to replace."), bundle: it)
            == "Questa trascrizione non ha audio da sostituire.")
        #expect(FailureText.message(for: ParolaError.unsupportedForEngine("Parakeet does not support translation"), bundle: it)
            == "Questo motore non traduce. Scegli un modello Whisper.")
        #expect(FailureText.message(for: ParolaError.modelChecksumMismatch(file: "a", expected: "b", got: "c"), bundle: it)
            == "Un file scaricato non ha superato il controllo di integrità. Scarica di nuovo il modello.")
    }

    @Test("a link failure goes through the link wording")
    func linkFailure() throws {
        let it = try bundle("it")
        let failure = LinkDownloadFailure(reason: .toolMissing)
        #expect(FailureText.message(for: ParolaError.linkDownloadFailed(failure), bundle: it)
            == AppModel.linkFailureMessage(failure, bundle: it))
    }

    @Test("Apple Speech caption failures read in Italian")
    func appleSpeechCaptionFailures() throws {
        let it = try bundle("it")
        let noModel = ParolaError.unsupportedForEngine(FixedFailureText.appleSpeechNoModel("sv_SE"))
        #expect(FailureText.message(for: noModel, bundle: it) == "Apple Speech non ha un modello per sv_SE.")
        #expect(FailureText.message(for: noModel) == "Apple Speech has no model for sv_SE.")
        let download = ParolaError.unsupportedForEngine(FixedFailureText.appleSpeechDownloadFailed("it_IT"))
        #expect(FailureText.message(for: download, bundle: it)
            == "Apple Speech non è riuscito a scaricare il modello per it_IT. Controlla la connessione e riprova.")
        #expect(FailureText.message(for: download) == FixedFailureText.appleSpeechDownloadFailed("it_IT"))
        #expect(FailureText.message(for: ParolaError.unsupportedForEngine(FixedFailureText.appleSpeechStoppedListening), bundle: it)
            == "Apple Speech ha smesso di ascoltare.")
        #expect(FailureText.message(for: ParolaError.unsupportedForEngine(FixedFailureText.appleSpeechCouldNotStart), bundle: it)
            == "Apple Speech non è riuscito ad avviarsi. Riprova.")
        let translate = ParolaError.unsupportedForEngine(FixedFailureText.cannotTranslate("Apple Speech"))
        #expect(FailureText.message(for: translate, bundle: it) == "Questo motore non traduce. Scegli un modello Whisper.")
    }

    @Test("a library's own error text never reaches the person")
    func engineFailures() throws {
        let it = try bundle("it")
        for step in [EngineFailure.Step.loading, .transcribing, .loadingSpeakers, .detectingSpeakers] {
            for cause in [EngineFailure.Cause.outOfMemory, .modelDamaged, .audioUnreadable, .other] {
                let failure = EngineFailure(engine: "Parakeet", step: step, cause: cause, detail: "ASR processing failed: -14")
                let text = FailureText.message(for: ParolaError.engineFailed(failure), bundle: it)
                #expect(!text.contains("-14") && text != failure.sentence, "\(step) \(cause): \(text)")
            }
        }
    }

    @Test("delivery failures read in Italian")
    func deliveryErrors() throws {
        let it = try bundle("it")
        #expect(FailureText.message(for: DeliveryError.vaultUnavailable("Vault", "/Volumes/Note"), bundle: it)
            == "Parola non è riuscita a raggiungere /Volumes/Note. Scegli di nuovo la cartella in Impostazioni › Invia a.")
        #expect(FailureText.message(for: DeliveryError.writeFailed("/Volumes/Note", "Disco pieno."), bundle: it)
            == "Parola non è riuscita a scrivere in /Volumes/Note. Disco pieno.")
        #expect(FailureText.message(for: DeliveryPayloadError.entryGone("x"), bundle: it)
            == "Questa trascrizione è stata eliminata, quindi non c'è nulla da inviare.")
        #expect(FailureText.message(for: .givenUp("Obsidian"), bundle: it) == "Parola ha smesso di riprovare l'invio a Obsidian.")
        #expect(FailureText.message(for: .notEnabled, bundle: it) == "Questa destinazione è disattivata.")
        #expect(FailureText.message(for: .payloadUnavailable("That transcript was deleted, so there is nothing to send."), bundle: it)
            == "Parola non è riuscita a leggere la trascrizione da inviare. Questa trascrizione è stata eliminata, quindi non c'è nulla da inviare.")
    }

    @Test("network delivery failures read in Italian")
    func networkDeliveryErrors() throws {
        let it = try bundle("it")
        #expect(FailureText.message(for: DeliveryError.httpStatus("Zap", 503, ""), bundle: it) == "Zap ha risposto HTTP 503.")
        #expect(FailureText.message(for: DeliveryError.httpStatus("Notion", 400, "Bad block."), bundle: it) == "Notion ha risposto HTTP 400. Bad block.")
        #expect(FailureText.message(for: DeliveryError.networkFailed("example.com", .offline), bundle: it)
            == "Parola non è riuscita a raggiungere example.com. Non c'è connessione a internet.")
        #expect(FailureText.message(for: DeliveryError.invalidSetup("Zap", .address(.empty)), bundle: it)
            == "Zap non è configurato correttamente. Inserisci l'indirizzo del webhook.")
        #expect(FailureText.message(for: .rejected("Zap", .httpStatus("Zap", 404, "")), bundle: it) == "Zap ha risposto HTTP 404.")
        #expect(FailureText.message(for: .rejected("Zap", .httpStatus("Zap", 401, "")), bundle: it)
            == "Zap non ha accettato la chiave (HTTP 401). Controllala nelle impostazioni di Invia a.")
        #expect(FailureText.message(for: DeliveryError.redirected("Zap", status: 307), bundle: it)
            == "Zap si è spostato a un altro indirizzo (HTTP 307). Aggiorna l'indirizzo nelle impostazioni di Invia a.")
        #expect(FailureText.message(for: DeliveryError.pageNotReturned("Notion"), bundle: it)
            == "Notion non ha restituito la nuova pagina, quindi Parola si è fermata per non crearne una seconda.")
        #expect(FailureText.message(for: DeliveryError.missingSecret("Notion"), bundle: it)
            == "Notion non ha una chiave salvata. Inseriscila di nuovo nelle impostazioni di Invia a.")
        #expect(FailureText.message(for: DeliveryError.partialDelivery("Notion", sent: 100, total: 250, underlying: .httpStatus("Notion", 500, ""), resume: "r"), bundle: it)
            == "Notion ha ricevuto 100 blocchi su 250 prima di fallire, e la pagina resta lì. Notion ha risposto HTTP 500.")
    }

    @Test("an interrupted capture reads in Italian")
    func captureInterrupted() throws {
        let it = try bundle("it")
        let error = CaptureInterrupted(url: URL(fileURLWithPath: "/tmp/take.caf"), reason: "Disco pieno")
        #expect(FailureText.message(for: error, bundle: it)
            == "Il salvataggio della registrazione si è interrotto. La parte già salvata resta.")
        let full = CaptureInterrupted(url: URL(fileURLWithPath: "/tmp/take.caf"), reason: FixedFailureText.recordingDiskFull)
        #expect(FailureText.message(for: full, bundle: it)
            == "Il salvataggio della registrazione si è interrotto perché il disco è pieno. La parte già salvata resta.")
    }

    @Test("AI and library failures read in Italian")
    func aiAndLibrary() throws {
        let it = try bundle("it")
        #expect(FailureText.message(for: CloudLLMError.missingAPIKey(.openAI), bundle: it) == "Nessuna chiave API configurata per OpenAI.")
        #expect(FailureText.message(for: CloudLLMError.requestFailed(provider: .groq, status: 429, body: ""), bundle: it)
            == "Groq ha risposto HTTP 429.")
        #expect(FailureText.message(for: CloudLLMError.requestFailed(provider: .custom, status: 401, body: #"{"error":{"message":"Incorrect API key provided: t55-****"}}"#), bundle: it)
            == "Il server ha rifiutato la chiave API (HTTP 401).")
        #expect(FailureText.message(for: OllamaError.requestFailed(status: 404, body: #"{"error":"model 'nope' not found"}"#), bundle: it)
            == "Ollama ha risposto HTTP 404. model 'nope' not found")
        #expect(FailureText.message(for: CloudLLMError.disabledByPolicy, bundle: it) == "La tua organizzazione ha disattivato gli LLM cloud.")
        #expect(FailureText.message(for: CloudLLMError.tokenBudgetExceeded(provider: .anthropic, used: 9, limit: 5), bundle: it)
            == "La trascrizione è troppo lunga per Anthropic (9 token, limite 5).")
        #expect(FailureText.message(for: LanguageModelFactory.Failure.notAvailable("Apple Intelligence isn't available right now."), bundle: it)
            == "Apple Intelligence non è disponibile al momento.")
        #expect(FailureText.message(for: SummaryService.FailureReason.modelError(CloudLLMError.disabledByPolicy), bundle: it)
            == "Riassunto non riuscito: La tua organizzazione ha disattivato gli LLM cloud.")
        #expect(FailureText.message(for: TranscriptChatSession.FailureReason.modelError(Unlisted()), bundle: it)
            == "Chat non riuscita: Something only the system knows.")
        #expect(FailureText.message(for: OllamaError.unreachable(address: "127.0.0.1:11434"), bundle: it)
            == "Ollama non risponde all'indirizzo 127.0.0.1:11434.")
        #expect(FailureText.message(for: CloudLLMError.unreachable(provider: .custom, address: "localhost:8080"), bundle: it)
            == "Il server non risponde all'indirizzo localhost:8080.")
        #expect(FailureText.message(for: CloudLLMError.unreachable(provider: .groq, address: "api.groq.com"), bundle: it)
            == "Groq non risponde all'indirizzo api.groq.com.")
        #expect(FailureText.message(for: LibraryStore.LibraryError.inTrash("x"), bundle: it)
            == "Questa trascrizione è in Eliminati di recente. Ripristinala per aprirla.")
        #expect(FailureText.message(for: LibraryStore.LibraryError.notFound("x"), bundle: it) == "Questa trascrizione non è nella libreria.")
        #expect(FailureText.message(for: CardMetadataService.Failure.tooShort, bundle: it)
            == "La trascrizione è troppo corta per un titolo e un riassunto.")
    }

    @Test("an error Parola words itself keeps its words, and a system one gets a plain sentence")
    func unknownFallback() throws {
        let it = try bundle("it")
        let system = NSError(domain: "CoreMLErrorDomain", code: -14, userInfo: [NSLocalizedDescriptionKey: "Failed to build the plan"])
        #expect(FailureText.known(system, bundle: it) == nil)
        #expect(FailureText.message(for: system, bundle: it)
            == "Qualcosa è andato storto. Riprova e, se succede ancora, riavvia Parola.")
        #expect(FailureText.message(for: CocoaError(.fileWriteOutOfSpace), bundle: it) == "Lo spazio è finito. Liberane un po' e riprova.")
        #expect(FailureText.message(for: Unlisted(), bundle: it) == "Something only the system knows.")
        #expect(FailureText.reason("Something Core never says.", bundle: it) == "Something Core never says.")
    }

    @Test("English keeps the wording Core used")
    func englishMatchesCore() throws {
        let en = try bundle("en")
        let errors: [any Error] = [
            ParolaError.featureDisabled(.batch),
            ParolaError.invalidLanguage("xx"),
            ParolaError.fileMissing(URL(fileURLWithPath: "/tmp/a.m4a")),
            ParolaError.transcriptionFailed("boom"),
            DeliveryError.vaultUnavailable("Vault", ""),
            DeliveryError.writeFailed("/tmp/x", "No space."),
            DeliveryError.httpStatus("Zap", 503, ""),
            DeliveryError.httpStatus("Notion", 400, "Bad block."),
            DeliveryError.networkFailed("example.com", .offline),
            DeliveryError.networkFailed("example.com", .tlsFailed),
            DeliveryError.missingSecret("Notion"),
            DeliveryError.redirected("Zap", status: 307),
            DeliveryError.pageNotReturned("Notion"),
            DeliveryError.invalidSetup("Zap", .address(.empty)),
            DeliveryError.invalidSetup("Zap", .address(.insecurePublicHost)),
            DeliveryError.invalidSetup("Notion", .notionPage),
            DeliveryError.partialDelivery("Notion", sent: 100, total: 250, underlying: .networkFailed("api.notion.com", .timedOut), resume: "r"),
            DeliveryPayloadError.entryGone("x"),
            CloudLLMError.disabledByPolicy,
            CloudLLMError.malformedResponse(provider: .custom),
            OllamaError.unreachable(address: "127.0.0.1:11434"),
            CloudLLMError.unreachable(provider: .custom, address: "localhost:8080"),
            CloudLLMError.unreachable(provider: .groq, address: "api.groq.com"),
            SummaryService.FailureReason.modelError(OllamaError.requestFailed(status: 404, body: #"{"error":"model 'nope' not found"}"#)),
            TranscriptChatSession.FailureReason.modelError(CloudLLMError.requestFailed(provider: .custom, status: 401, body: "")),
            LibraryStore.LibraryError.inTrash("x"),
        ]
        for error in errors {
            #expect(FailureText.message(for: error, bundle: en) == error.localizedDescription)
        }
    }

    @Test("the sentences the reason table matches still say what Core says")
    func knownReasonsTrackCore() throws {
        #if canImport(FoundationModels)
        guard #available(macOS 26.0, *) else { return }
        let reasons: [SystemLanguageModel.Availability.UnavailableReason] = [.deviceNotEligible, .appleIntelligenceNotEnabled, .modelNotReady]
        let it = try bundle("it")
        for reason in reasons {
            let text = LanguageModelFactory.unavailableMessage(for: reason)
            #expect(FailureText.reason(text, bundle: it) != text)
        }
        #endif
    }

    @Test("Core's fixed sentences are matched through its constants")
    func fixedSentences() throws {
        let it = try bundle("it")
        let constants = [
            FixedFailureText.modelDownloadsDisabled, FixedFailureText.englishOnly, FixedFailureText.fileIsEmpty,
            FixedFailureText.fileIsCopyProtected, FixedFailureText.fileTypeNotReadable,
            FixedFailureText.noAudioToReplace, FixedFailureText.historyMustEndWithUserTurn, FixedFailureText.engineModelNotLoaded,
            FixedFailureText.speakerModelUnavailable, FixedFailureText.noResults, FixedFailureText.emptyResultSet,
            FixedFailureText.microphoneUnavailable, FixedFailureText.microphoneNotStarted, FixedFailureText.appleIntelligenceUnsupportedDevice,
            FixedFailureText.appleIntelligenceOff, FixedFailureText.appleIntelligencePreparing,
            FixedFailureText.appleIntelligenceUnavailable, FixedFailureText.appleIntelligenceNeedsNewerOS,
            FixedFailureText.engineDisabled("Parakeet"), FixedFailureText.cannotTranslate("Parakeet"),
            FixedFailureText.cannotLabelSpeakers("Parakeet"), FixedFailureText.documentTooNew(version: 9),
            FixedFailureText.dictationHeldForLock, FixedFailureText.fileNotPermitted,
        ]
        for text in constants { #expect(FailureText.reason(text, bundle: it) != text, "\(text)") }
    }

    @Test("the engine checks a transcription session makes are translated")
    func sessionSentences() throws {
        let it = try bundle("it")
        #expect(FailureText.message(for: ParolaError.unsupportedForEngine(FixedFailureText.cannotTranslate("Parakeet")), bundle: it)
            == "Questo motore non traduce. Scegli un modello Whisper.")
        #expect(FailureText.message(for: ParolaError.unsupportedForEngine(FixedFailureText.cannotLabelSpeakers("Parakeet")), bundle: it)
            == "Parakeet non sa distinguere gli speaker.")
        #expect(FailureText.message(for: ParolaError.policyRestricted(FixedFailureText.englishOnly), bundle: it)
            == "La tua organizzazione limita la trascrizione all'inglese.")
        #expect(FailureText.message(for: ParolaError.policyRestricted(FixedFailureText.engineDisabled("Parakeet")), bundle: it)
            == "La tua organizzazione ha disattivato il motore Parakeet.")
        #expect(FailureText.message(for: ParolaError.captureUnavailable(FixedFailureText.microphoneUnavailable), bundle: it)
            == "Registrazione audio non disponibile: Il microfono non è disponibile. Controlla che Parola possa usarlo in Impostazioni di Sistema → Privacy e sicurezza → Microfono.")
        #expect(FailureText.reason(FixedFailureText.microphoneNotStarted, bundle: it)
            == "Il microfono non è disponibile. Controlla che Parola possa usarlo in Impostazioni di Sistema → Privacy e sicurezza → Microfono.")
    }

    @Test("a capture failure reaching a live take is translated through its reason")
    func capturePrefix() throws {
        let it = try bundle("it")
        #expect(FailureText.reason(ParolaError.captureUnavailable(FixedFailureText.microphoneUnavailable).description, bundle: it)
            == "Registrazione audio non disponibile: Il microfono non è disponibile. Controlla che Parola possa usarlo in Impostazioni di Sistema → Privacy e sicurezza → Microfono.")
    }

    @Test("a missing video reads as a missing file, and other audio failures keep their reason")
    func audioLoad() throws {
        let it = try bundle("it")
        let url = URL(fileURLWithPath: "/tmp/clip.mp4")
        #expect(FailureText.message(for: ParolaError.audioLoadFailed(url, underlying: FixedFailureText.videoMissing), bundle: it)
            == "Parola non è riuscita a trovare clip.mp4.")
        #expect(FailureText.message(for: ParolaError.audioLoadFailed(url, underlying: FixedFailureText.fileIsEmpty), bundle: it)
            == "Parola non è riuscita a caricare l'audio di clip.mp4. Il file è vuoto.")
        #expect(FailureText.message(for: ParolaError.unreadableFile(name: "clip.mov", reason: FixedFailureText.fileHasNoAudioTrack), bundle: it)
            == "Questo file non ha una traccia audio.")
    }

    @Test("a delete failure drops Core's own lead-in, and a failed download isn't framed twice")
    func modelFailures() throws {
        let it = try bundle("it")
        #expect(FailureText.message(for: ParolaError.ioError("Failed to delete small: Operation not permitted"), bundle: it)
            == "Operation not permitted")
        let failed = ParolaError.modelDownloadFailed("small", underlying: "boom")
        #expect(AppModel.downloadFailureMessage(for: failed, bundle: it)
            == "Parola non è riuscita a scaricare small. Riprova. Il download riprende da dove si era fermato.")
        #expect(AppModel.downloadFailureMessage(for: Unlisted(), bundle: it) == "Download non riuscito: Something only the system knows.")
    }

    @Test("a batch job's failure is worded from its error")
    func batchError() throws {
        let it = try bundle("it")
        let event = BatchEvent.failed(jobID: UUID(), reason: "x", error: ParolaError.fileMissing(URL(fileURLWithPath: "/tmp/a.m4a")))
        guard case .failed(_, _, let error?) = event else { Issue.record("no error"); return }
        #expect(FailureText.message(for: error, bundle: it) == "Parola non è riuscita a trovare a.m4a.")
    }

    @Test("what the dictation recorder throws is already worded")
    func presented() throws {
        let error = FailureText.presented(ParolaError.invalidLanguage("xx"))
        #expect(error.localizedDescription == FailureText.message(for: ParolaError.invalidLanguage("xx")))
        #expect(FailureText.presented(CancellationError()) is CancellationError)
    }

    @Test("Apple Intelligence reasons shown in the app are translated")
    func aiReason() throws {
        let it = try bundle("it")
        #expect(FailureText.reason("Apple Intelligence is off. Turn it on in Settings to use this feature.", bundle: it)
            == "Apple Intelligence è disattivata. Attivala in Impostazioni di Sistema per usare questa funzione.")
    }

    @Test("batch rows translate the feature-off reason")
    func batchReason() throws {
        let it = try bundle("it")
        #expect(FailureText.reason(ParolaError.featureDisabled(.batch).description, bundle: it)
            == "Funzione disattivata dalla tua organizzazione: Trascrizione in batch.")
    }

    @Test("a refused key says where to fix it, in English and Italian")
    func refusedKey() throws {
        let en = try bundle("en")
        let it = try bundle("it")
        #expect(FailureText.message(for: DeliveryError.httpStatus("Hook", 401, "unauthorized"), bundle: en)
            == "Hook didn't accept the key (HTTP 401). Check it in Send To settings.")
        #expect(FailureText.message(for: DeliveryError.httpStatus("Hook", 403, ""), bundle: it)
            == "Hook non ha accettato la chiave (HTTP 403). Controllala nelle impostazioni di Invia a.")
        #expect(FailureText.message(for: DeliveryError.httpStatus("Hook", 500, ""), bundle: en) == "Hook answered HTTP 500.")
    }

    @Test("the library line says entry or entries")
    func libraryPlural() throws {
        let en = try bundle("en")
        let it = try bundle("it")
        #expect(AppModel.libraryUsageText(entries: 1, bytes: 0, bundle: en).hasPrefix("1 entry · "))
        #expect(AppModel.libraryUsageText(entries: 12, bytes: 0, bundle: en).hasPrefix("12 entries · "))
        #expect(AppModel.libraryUsageText(entries: 1, bytes: 0, bundle: it).hasPrefix("1 voce · "))
        #expect(AppModel.libraryUsageText(entries: 12, bytes: 0, bundle: it).hasPrefix("12 voci · "))
    }
}

@Suite("AI failures read in the UI's language", .timeLimit(.minutes(1)))
struct AIFailureLanguageTests {
    @Test("Apple Intelligence errors read as plain words, never as a type name and code")
    func appleIntelligenceErrors() throws {
        let it = try bundle("it")
        let bridged = NSError(domain: "FoundationModels.LanguageModelSession.GenerationError", code: -1)
        #expect(FailureText.message(for: bridged, bundle: it) == "Apple Intelligence non è riuscita a finire. Riprova.")
        #if canImport(FoundationModels)
        let en = try bundle("en")
        let context = LanguageModelSession.GenerationError.Context(debugDescription: "test")
        #expect(FailureText.message(for: LanguageModelSession.GenerationError.exceededContextWindowSize(context), bundle: en)
            == "This transcript is too long for Apple Intelligence.")
        #endif
    }

    private struct FailingModel: ParolaCore.LanguageModel {
        let error: any Error
        func respond(history: [ChatTurn]) async throws -> String { throw error }
        func stream(history: [ChatTurn]) -> AsyncThrowingStream<String, Error> {
            AsyncThrowingStream { $0.finish(throwing: error) }
        }
    }

    private static let failures: [(error: any Error, english: String, italian: String)] = [
        (CloudLLMError.requestFailed(provider: .custom, status: 401, body: #"{"error":{"message":"Incorrect API key provided: t55-****"}}"#),
         "The server refused the API key (HTTP 401).", "Il server ha rifiutato la chiave API (HTTP 401)."),
        (OllamaError.unreachable(address: "127.0.0.1:11434"),
         "Ollama isn't answering at 127.0.0.1:11434.", "Ollama non risponde all'indirizzo 127.0.0.1:11434."),
        (OllamaError.runsOnline(model: "mine"),
         "mine runs online. Parola now counts it as an online service.", "mine gira online. Da ora Parola lo conta tra i servizi online."),
        (OllamaError.requestFailed(status: 404, body: #"{"error":"model 'nope' not found"}"#),
         "Ollama answered HTTP 404. model 'nope' not found", "Ollama ha risposto HTTP 404. model 'nope' not found"),
    ]

    private let transcript = ParolaCore.Transcript(
        segments: [TranscriptSegment(id: 0, start: 0, end: 30, text: "We moved the launch to next Thursday and Anna owns the checklist.")],
        language: "en",
        modelName: "stub"
    )

    private func bundle(_ language: String) throws -> Bundle {
        let path = try #require(Bundle.main.path(forResource: language, ofType: "lproj"))
        return try #require(Bundle(path: path))
    }

    @Test("the summary card gives the reason alone; standalone text keeps its lead-in")
    func summaryCard() async throws {
        let en = try bundle("en")
        let it = try bundle("it")
        for failure in Self.failures {
            let service = SummaryService(features: .all)
            let thrown = await #expect(throws: SummaryService.FailureReason.self) {
                try await service.summarise(transcript, model: FailingModel(error: failure.error))
            }
            let error = try #require(thrown)
            #expect(FailureText.cardMessage(for: error, bundle: en) == failure.english)
            #expect(FailureText.cardMessage(for: error, bundle: it) == failure.italian)
            #expect(FailureText.message(for: error, bundle: it) == "Riassunto non riuscito: \(failure.italian)")
        }
    }

    @Test("the title note gives the reason alone")
    func titleNote() async throws {
        let en = try bundle("en")
        let it = try bundle("it")
        for failure in Self.failures {
            let model = FailingModel(error: failure.error)
            let thrown = await #expect(throws: (any Error).self) {
                try await CardMetadataService.generate(for: transcript, features: .all, makeModel: { _ in model })
            }
            let error = try #require(thrown)
            #expect(AppModel.cardMetadataNote(for: "entry", after: error, bundle: en).text == failure.english)
            #expect(AppModel.cardMetadataNote(for: "entry", after: error, bundle: it).text == failure.italian)
        }
    }

    @Test("the chat card gives the reason alone, asked or streamed; standalone text keeps its lead-in")
    func chatCard() async throws {
        let en = try bundle("en")
        let it = try bundle("it")
        for failure in Self.failures {
            let session = TranscriptChatSession(transcript: transcript, model: FailingModel(error: failure.error))
            let askedThrown = await #expect(throws: TranscriptChatSession.FailureReason.self) {
                try await session.ask("Who owns the checklist?")
            }
            let asked = try #require(askedThrown)
            let streamedThrown = await #expect(throws: TranscriptChatSession.FailureReason.self) {
                for try await _ in session.stream("Who owns the checklist?") {}
            }
            let streamed = try #require(streamedThrown)
            for error in [asked, streamed] {
                #expect(FailureText.cardMessage(for: error, bundle: en) == failure.english)
                #expect(FailureText.cardMessage(for: error, bundle: it) == failure.italian)
            }
            #expect(FailureText.message(for: asked, bundle: it) == "Chat non riuscita: \(failure.italian)")
        }
    }

    #if canImport(FoundationModels)
    @Test("the title note says why Apple Intelligence wrote no card, never a type name and code")
    func titleNoteForAppleIntelligence() throws {
        guard #available(macOS 27.0, *) else { return }
        let en = try bundle("en")
        let it = try bundle("it")
        let declined = (
            "Apple Intelligence wouldn't write a title and summary for this transcript.",
            "Apple Intelligence non ha voluto scrivere titolo e riassunto per questa trascrizione."
        )
        let cases: [(error: LanguageModelError, english: String, italian: String)] = [
            (.refusal(.init(explanation: "", debugDescription: "May contain sensitive content")), declined.0, declined.1),
            (.guardrailViolation(.init(debugDescription: "")), declined.0, declined.1),
            (.rateLimited(.init(resetDate: nil, debugDescription: "")),
             "Apple Intelligence is busy. Try again in a moment.", "Apple Intelligence è occupata. Riprova tra poco."),
            (.unsupportedLanguageOrLocale(.init(languageCode: .japanese, debugDescription: "")),
             "Apple Intelligence doesn't support this language yet.", "Apple Intelligence non supporta ancora questa lingua."),
            (.timeout(.init(debugDescription: "")),
             "Apple Intelligence couldn't finish. Try again.", "Apple Intelligence non è riuscita a finire. Riprova."),
        ]
        let busy = AppModel.cardMetadataNote(for: "entry", after: LanguageModelSession.Error.concurrentRequests, bundle: it)
        #expect(busy.text == "Apple Intelligence è occupata. Riprova tra poco.")
        #expect(FailureText.message(for: LanguageModelSession.Error.concurrentRequests, bundle: en) == "Apple Intelligence is busy. Try again in a moment.")
        #expect(FailureText.message(for: SystemLanguageModel.Error.assetsUnavailable(.init(debugDescription: "")), bundle: en)
            == "Apple Intelligence is still preparing its model. Try again in a little while.")
        for failure in cases {
            let english = AppModel.cardMetadataNote(for: "entry", after: failure.error, bundle: en)
            #expect(english.text == failure.english)
            #expect(english.tone == .problem)
            #expect(AppModel.cardMetadataNote(for: "entry", after: failure.error, bundle: it).text == failure.italian)
        }
        #expect(AppModel.cardMetadataNote(for: "entry", after: nil, bundle: en).text == "Couldn't write a title and summary. Try again.")
    }
    #endif
}
