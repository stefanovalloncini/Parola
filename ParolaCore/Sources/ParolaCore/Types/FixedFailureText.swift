import Foundation

/// Failure sentences that front ends recognise and present in their own language. Changing one changes what they match.
public enum FixedFailureText {
    public static let modelDownloadsDisabled = "Model downloads are disabled by a managed policy."
    public static let englishOnly = "Transcription is restricted to English by a managed policy."
    public static let cloudTranscriptionDisabled = "Sending audio to an online service is turned off by a managed policy."
    public static let fileIsEmpty = "The file is empty."
    public static let fileStillOnline = "It's in iCloud or another online service and hasn't arrived yet. Try again when it has."
    public static let fileNotPermitted = "You don't have permission to open it. To change that, select the file in Finder and choose File › Get Info."
    public static let fileIsCopyProtected = "The file is copy-protected."
    public static let fileTypeNotReadable = "macOS can't read this kind of file."
    public static let fileHasNoAudioTrack = "This file has no audio track."
    public static let fileNeedsFFmpeg = "Parola needs ffmpeg to read this kind of file. Install it with Homebrew (brew install ffmpeg), or convert the file to .mp4."
    public static let fileConversionFailed = "ffmpeg couldn't convert it. Convert the file to .mp4 and try again."
    public static let audioPartlyUndecodable = "macOS can't decode part of its audio. Install ffmpeg with Homebrew (brew install ffmpeg) and try again."
    public static let audioUndecodable = "macOS can't decode part of its audio, and ffmpeg couldn't either."
    public static let audioCopyNotWritten = "Parola couldn't write a working copy of the audio to your disk. Free up some space and try again."
    public static let modelFolderNotAllowed = "macOS didn't let Parola open the models folder"
    public static let noAudioToReplace = "This entry has no audio to replace."
    /// Stands in for a server's words when its error carried none that can be read.
    public static let streamError = "stream error"
    public static let historyMustEndWithUserTurn = "History must end with a user turn."
    public static let engineModelNotLoaded = "model not loaded"
    public static let engineOutOfMemory = "Parola ran out of memory. Close some apps or pick a smaller model, then try again."
    public static let speakersOutOfMemory = "Parola ran out of memory while detecting speakers. Close some apps and try again."
    public static let speakerModelsDamaged = "The files for speaker detection may be damaged. Delete them in Settings › Local Models, then try again to download them."
    public static let speakersNotDetected = "Parola couldn't detect the speakers. Try again."
    public static let engineDidNotStart = "The speech model couldn't start. Try again, or pick another model."
    public static let engineStopped = "Transcription stopped unexpectedly. Try again."
    public static let audioNotReadable = "The file is damaged or isn't in a format Parola can read."
    public static let speakerModelUnavailable = "SpeakerKit unavailable"
    public static let noResults = "WhisperKit returned no results"
    public static let emptyResultSet = "WhisperKit returned an empty result set"
    public static let microphoneUnavailable = "microphone not available — input format invalid (mic permission?)"
    public static let microphoneNotStarted = "Couldn't start the microphone. Check Microphone access in System Settings › Privacy & Security › Microphone."
    public static let microphoneMissing = "There's no microphone connected."
    public static let microphoneSilent = "macOS isn't sending Parola any sound from the microphone. If Parola is already on in Privacy & Security › Microphone, turn it off and on again."
    public static let microphoneFormatUnusable = "Parola can't read this microphone's audio format. Pick another microphone in Settings."
    public static let microphoneNoResponse = "The microphone didn't respond. Reconnect it or restart your Mac, then record again."
    public static let microphoneStoppedSending = "The microphone stopped sending audio."
    public static let dictationMicStoppedInserted = "The microphone stopped; what you said before it was inserted."
    public static let dictationStoppedInserted = "Dictation stopped early; what you said before it was inserted."
    public static let dictationHeldForLock = "Dictation stopped when your Mac locked or went to sleep. Parola didn't type anything."
    public static let dictationModelReady = "The model is ready. Hold the key to dictate."
    public static let systemAudioNotAllowed = "Couldn't capture system audio. Allow Parola in System Settings › Privacy & Security › Screen & System Audio Recording."
    public static let systemAudioRecordingNotAllowed = "Couldn't capture system audio. Allow Parola in System Settings › Privacy & Security › Screen & System Audio Recording › System Audio Recording Only."
    public static let systemAudioDidNotStart = "Parola couldn't start recording your Mac's audio. Try again."
    public static let appAudioDidNotStart = "Parola couldn't start recording that app's audio. Try again."
    public static let downloadOffline = "The network isn't reachable."
    public static let downloadDiskFull = "The disk is full."
    public static let downloadIntercepted = "Something on this network answers in place of the server."
    public static let downloadCancelled = "The download was canceled."
    public static let modelFetchedElsewhere = "Another program is downloading this model. Stop it there, or wait until it is done."
    public static let modelsFolderAway = "The models folder can't be reached. Connect the disk it is on, or choose another folder."
    public static let recordingDiskFull = "the disk is full"
    public static let recordingNotWritten = "could not write the recording to disk"
    public static let appAudioNotAllowed = "Couldn't capture that app's audio. Allow Parola in System Settings › Privacy & Security › Screen & System Audio Recording › System Audio Recording Only."
    public static let videoMissing = "video file does not exist"
    public static let appleIntelligenceUnsupportedDevice = "This device doesn't support Apple Intelligence."
    public static let appleIntelligenceOff = "Apple Intelligence is off. Turn it on in Settings to use this feature."
    public static let appleIntelligencePreparing = "Apple Intelligence is still preparing its model. Try again in a little while."
    public static let appleIntelligenceUnavailable = "Apple Intelligence isn't available right now."
    public static let appleIntelligenceNeedsNewerOS = "Apple Intelligence needs macOS 26 or iOS 26 or newer."

    public static let appNotPlayingAudioSuffix = " isn't playing any audio. Try again once it is."

    public static func appNotPlayingAudio(_ app: String) -> String {
        app + appNotPlayingAudioSuffix
    }

    public static let systemAudioStopped = "The system audio stopped."
    public static let appQuitSuffix = " quit."

    public static func appQuit(_ app: String) -> String {
        app + appQuitSuffix
    }

    public static let appStoppedSendingSuffix = " stopped sending audio."

    public static func appStoppedSending(_ app: String) -> String {
        app + appStoppedSendingSuffix
    }

    public static func engineDisabled(_ engineName: String) -> String {
        "The \(engineName) engine is disabled by a managed policy."
    }

    public static func unknownWhisperLanguage(_ typed: String) -> String {
        "Whisper doesn't know the language \"\(typed)\". Use a code such as en, it or fr."
    }

    public static func cannotTranslate(_ engineName: String) -> String {
        "\(engineName) does not support translation."
    }

    public static let appleSpeechNoModelPrefix = "Apple Speech has no model for "
    public static let appleSpeechDownloadFailedPrefix = "Apple Speech couldn't download its model for "
    public static let appleSpeechDownloadFailedSuffix = ". Check your connection and try again."

    public static let appleSpeechStoppedListening = "Apple Speech stopped listening."
    public static let appleSpeechCouldNotStart = "Apple Speech couldn't start. Try again."

    public static func appleSpeechNoModel(_ locale: String) -> String {
        appleSpeechNoModelPrefix + locale + "."
    }

    public static func appleSpeechDownloadFailed(_ locale: String) -> String {
        appleSpeechDownloadFailedPrefix + locale + appleSpeechDownloadFailedSuffix
    }

    public static func cannotLabelSpeakers(_ engineName: String) -> String {
        "\(engineName) does not support speaker labels."
    }

    public static func documentTooNew(version: Int) -> String {
        "Parola document version \(version) is newer than this app understands."
    }
}
