#!/usr/bin/env swift
import AVFoundation
import Foundation

// Builds one demo clip for the first-run introduction. Run it through scripts/build-intro-clip.sh, which resolves the repo root and the CLI for it.

let levelRate = 20.0
let alignmentLookAhead = 4
let defaultTakes = 4
let outputDirectory = URL(fileURLWithPath: "ParolaApp/ParolaApp/Resources/Introduction", isDirectory: true)
let cliPath = "ParolaCore/.build/debug/parola"
let preferredModels = ["openai_whisper-large-v3_turbo", "openai_whisper-tiny"]

let firstWordLatest = 0.3
let lastWordLatestBeforeEnd = 0.6
let longestGap = 0.8
let longestGapAfterSentence = 1.2
let sentenceEnds: Set<Character> = [".", "!", "?"]
let allowedDuration = 5.0...10.0

let englishText = """
    This is Parola. It listens to a recording and writes down every word, right here on your Mac. \
    Nothing leaves this computer.
    """

let italianText = """
    Questa è Parola. Ascolta una registrazione e la scrive tutta, qui sul tuo Mac. \
    Niente esce da questo computer.
    """

/// `spoken` goes to the voice and `reference` is what the screen shows, so a respelling of a word the voice gets wrong goes in `spoken` alone.
struct Clip {
    let spoken: String
    let reference: String
    let speaker: String
    let pack: String
    let voice: String
}

let clips = [
    "en": Clip(spoken: englishText, reference: englishText, speaker: "Speaker 1", pack: "pocket-tts-english", voice: "alba"),
    "it": Clip(spoken: italianText, reference: italianText, speaker: "Speaker 1", pack: "pocket-tts-italian", voice: "giovanni"),
]

struct CLIWord: Decodable {
    var word: String
    var start: Double
    var end: Double
}

struct CLISegment: Decodable {
    var words: [CLIWord]?
}

struct CLITranscript: Decodable {
    var segments: [CLISegment]
}

struct DemoWord: Encodable {
    var text: String
    var start: Double
    var end: Double
}

struct DemoScriptFile: Encodable {
    var text: String
    var speaker: String
    var duration: Double
    var levelRate: Double
    var levels: [Double]
    var words: [DemoWord]
    var voice: String?
}

/// What `IntroClipBuilder` wrote about a take, measured on its WAV before the AAC encode.
struct TakeInfo: Decodable {
    var file: String
    var seconds: Double
    var speechLevelDB: Double
    var peak: Double
}

struct Measured {
    var levels: [Double]
    var duration: Double
    var speechLevelDB: Double?
    var peak: Double
}

struct Take {
    var number: Int
    var clip: URL
    var measured: Measured
    var words: [DemoWord]
    var heard: String
    var reasons: [String]
    var duration: Double { rounded(measured.duration, places: 3) }
}

struct Shipment {
    var clip: URL
    var duration: Double
    var levels: [Double]
    var words: [DemoWord]
    var reference: [String]
    var voice: String?
    var model: String
}

nonisolated(unsafe) var workDirectory: URL?

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data("✘ \(message)\n".utf8))
    if let workDirectory { try? FileManager.default.removeItem(at: workDirectory) }
    exit(1)
}

/// Both streams go to files, so a chatty child never blocks on a full pipe.
@discardableResult
func run(_ executable: String, _ arguments: [String], environment: [String: String]? = nil) -> String {
    let scratch = (workDirectory ?? FileManager.default.temporaryDirectory)
        .appendingPathComponent("run-\(UUID().uuidString)", isDirectory: true)
    do {
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
    } catch {
        fail("could not create \(scratch.path): \(error.localizedDescription)")
    }
    defer { try? FileManager.default.removeItem(at: scratch) }
    let outURL = scratch.appendingPathComponent("stdout")
    let errURL = scratch.appendingPathComponent("stderr")
    FileManager.default.createFile(atPath: outURL.path, contents: nil)
    FileManager.default.createFile(atPath: errURL.path, contents: nil)

    let process = Process()
    process.executableURL = URL(fileURLWithPath: executable)
    process.arguments = arguments
    if let environment { process.environment = environment }
    guard let out = try? FileHandle(forWritingTo: outURL), let err = try? FileHandle(forWritingTo: errURL) else {
        fail("could not open the output files for \(executable)")
    }
    process.standardOutput = out
    process.standardError = err
    do {
        try process.run()
    } catch {
        fail("could not run \(executable): \(error.localizedDescription)")
    }
    process.waitUntilExit()
    let printed = (try? String(contentsOf: outURL, encoding: .utf8)) ?? ""
    guard process.terminationStatus == 0 else {
        let errors = (try? String(contentsOf: errURL, encoding: .utf8)) ?? ""
        let tail = (printed.split(separator: "\n").suffix(15) + errors.split(separator: "\n").suffix(15)).joined(separator: "\n")
        fail("\(executable) exited with \(process.terminationStatus)\n\(tail)")
    }
    return printed
}

func which(_ tool: String) -> String {
    for directory in ["/usr/bin", "/bin", "/usr/local/bin", "/usr/sbin"] {
        let path = directory + "/" + tool
        if FileManager.default.isExecutableFile(atPath: path) { return path }
    }
    fail("could not find \(tool)")
}

func rounded(_ value: Double, places: Int) -> Double {
    let scale = pow(10.0, Double(places))
    return (value * scale).rounded() / scale
}

/// Turns a word whose letters spell "parola" into "Parola" in Whisper's lower-cased transcript, punctuation kept.
func capitalisingAppName(_ text: String) -> String {
    let letters = text.trimmingCharacters(in: CharacterSet.letters.inverted)
    guard letters.lowercased() == "parola" else { return text }
    return text.replacingOccurrences(of: letters, with: "Parola")
}

func comparable(_ word: String) -> String {
    String(String.UnicodeScalarView(word.lowercased().unicodeScalars.filter(CharacterSet.alphanumerics.contains)))
}

/// The app's name ships as one word, so a hyphenated respelling never lands; the reference keeps its casing.
func shippingSpelling(_ token: String) -> String {
    guard comparable(token) == comparable("Parola") else { return token }
    let head = String(token.prefix { !($0.isLetter || $0.isNumber) })
    let tail = String(token.reversed().prefix { !($0.isLetter || $0.isNumber) }.reversed())
    let letters = String(token.dropFirst(head.count).dropLast(tail.count).filter { $0.isLetter || $0.isNumber })
    return head + letters + tail
}

/// Gives each word the casing and punctuation of the reference word it matches, with a look-ahead.
func aligned(_ words: [DemoWord], to referenceWords: [String]) -> (words: [DemoWord], matched: Int) {
    var cursor = 0
    var matched = 0
    let rewritten = words.map { word -> DemoWord in
        let heard = comparable(word.text)
        guard !heard.isEmpty else { return word }
        let rest = cursor..<referenceWords.count
        let window = cursor..<min(cursor + alignmentLookAhead, referenceWords.count)
        var hit = window.first { comparable(referenceWords[$0]) == heard }
        if hit == nil {
            // A skipped clause is longer than the look-ahead: jump to the word only if it is the
            // one candidate left, so a "the" further on cannot drag the rest of the clip with it.
            let candidates = rest.filter { comparable(referenceWords[$0]) == heard }
            hit = candidates.count == 1 ? candidates.first : nil
        }
        guard let hit else { return word }
        cursor = hit + 1
        matched += 1
        return DemoWord(text: shippingSpelling(referenceWords[hit]), start: word.start, end: word.end)
    }
    return (rewritten, matched)
}

func referenceWords(of text: String?) -> [String] {
    (text ?? "")
        .split(whereSeparator: \.isWhitespace)
        .map(String.init)
        .filter { !comparable($0).isEmpty }
}

func installedModel(environment: [String: String]) -> String {
    var installed: Set<String> = []
    for line in run(cliPath, ["models", "list"], environment: environment).split(separator: "\n") {
        let fields = line.split(separator: " ", omittingEmptySubsequences: true)
        guard fields.first == "✓", fields.count > 1 else { continue }
        installed.insert(String(fields[1]))
    }
    guard let model = preferredModels.first(where: installed.contains) else {
        fail("no Whisper model installed — run: \(cliPath) models download openai_whisper-tiny")
    }
    return model
}

func timings(model: String, clip: URL, language: String, environment: [String: String]) -> [DemoWord] {
    let printed = run(cliPath, [
        "transcribe", "--word-timestamps", "--format", "json",
        "--model", model, "--language", language, clip.path,
    ], environment: environment)
    guard let transcript = try? JSONDecoder().decode(CLITranscript.self, from: Data(printed.utf8)) else {
        fail("could not read the transcript the CLI printed")
    }
    return transcript.segments.flatMap { $0.words ?? [] }.map {
        DemoWord(
            text: $0.word.trimmingCharacters(in: .whitespacesAndNewlines),
            start: rounded($0.start, places: 3),
            end: rounded($0.end, places: 3)
        )
    }
}

/// The JSON stores the rounded duration and the app asserts every word ends inside it, so clamp to that.
func clampedAndSorted(_ words: [DemoWord], duration: Double) -> [DemoWord] {
    words
        .map { DemoWord(text: $0.text, start: min(max($0.start, 0), duration), end: min(max($0.end, 0), duration)) }
        .sorted { $0.start < $1.start }
}

/// Mean power in dBFS of the 10 ms blocks above −50 dBFS, the way the app's `SpeechMeasure` reads it.
func speechLevel(of samples: [Double], sampleRate: Double) -> Double? {
    let block = max(1, Int(sampleRate * 0.01))
    let gatePower = pow(10, -50.0 / 10)
    var power = 0.0
    var frames = 0
    var start = 0
    while start < samples.count {
        let end = min(start + block, samples.count)
        let sum = samples[start..<end].reduce(0) { $0 + $1 * $1 }
        if sum / Double(end - start) > gatePower {
            power += sum
            frames += end - start
        }
        start = end
    }
    return frames > 0 ? 10 * log10(power / Double(frames)) : nil
}

/// RMS per 50 ms window over the mono mix, normalised so the loudest window reads full scale.
func measure(_ url: URL) -> Measured {
    guard let file = try? AVAudioFile(forReading: url) else { fail("could not read \(url.path)") }
    let format = file.processingFormat
    guard file.length > 0, let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(file.length)) else {
        fail("\(url.lastPathComponent) holds no audio")
    }
    do {
        try file.read(into: buffer)
    } catch {
        fail("could not decode \(url.lastPathComponent): \(error.localizedDescription)")
    }
    guard let channels = buffer.floatChannelData else { fail("\(url.lastPathComponent) is not float audio") }

    let channelCount = Int(format.channelCount)
    let frameCount = Int(buffer.frameLength)
    let mono = (0..<frameCount).map { frame in
        (0..<channelCount).reduce(0.0) { $0 + Double(channels[$1][frame]) } / Double(channelCount)
    }
    let windowFrames = max(1, Int((format.sampleRate / levelRate).rounded()))
    var values: [Double] = []
    var start = 0
    while start < frameCount {
        let end = min(start + windowFrames, frameCount)
        let sum = mono[start..<end].reduce(0) { $0 + $1 * $1 }
        values.append((sum / Double(end - start)).squareRoot())
        start = end
    }

    let peak = values.max() ?? 0
    let scale = peak > 0 ? 1 / peak : 1
    return Measured(
        levels: values.map { rounded(min(1, max(0, $0 * scale)), places: 3) },
        duration: Double(file.length) / format.sampleRate,
        speechLevelDB: speechLevel(of: mono, sampleRate: format.sampleRate),
        peak: mono.map(abs).max() ?? 0
    )
}

func encode(_ source: URL, to target: URL) {
    try? FileManager.default.removeItem(at: target)
    run(which("afconvert"), ["-f", "m4af", "-d", "aac@44100", "-b", "96000", source.path, target.path])
}

/// A copy of the models folder the app uses, behind a temporary home, for the `parola` processes alone.
func cliEnvironment(in folder: URL) -> [String: String] {
    let fileManager = FileManager.default
    let support = fileManager.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/Parola", isDirectory: true)
    var source = support.appendingPathComponent("Models", isDirectory: true)
    if let named = try? String(contentsOf: support.appendingPathComponent("models-path.txt"), encoding: .utf8) {
        let path = named.trimmingCharacters(in: .whitespacesAndNewlines)
        if !path.isEmpty { source = URL(fileURLWithPath: (path as NSString).expandingTildeInPath, isDirectory: true) }
    }
    guard fileManager.fileExists(atPath: source.path) else { fail("no models folder at \(source.path)") }

    let home = folder.appendingPathComponent("home", isDirectory: true)
    let clone = folder.appendingPathComponent("models", isDirectory: true)
    let sharedFile = home.appendingPathComponent("Library/Application Support/Parola/models-path.txt")
    let managed = home.appendingPathComponent("managed.plist")
    do {
        try fileManager.createDirectory(at: sharedFile.deletingLastPathComponent(), withIntermediateDirectories: true)
        try ([:] as NSDictionary).write(to: managed)
        try clone.path.write(to: sharedFile, atomically: true, encoding: .utf8)
    } catch {
        fail("could not set up the CLI's temporary home: \(error.localizedDescription)")
    }
    run(which("cp"), ["-Rc", source.path, clone.path])

    var environment = ProcessInfo.processInfo.environment
    environment["HOME"] = home.path
    environment["CFFIXED_USER_HOME"] = home.path
    environment["PAROLA_MANAGED_PLIST"] = managed.path
    let reported = run(cliPath, ["models", "path"], environment: environment).trimmingCharacters(in: .whitespacesAndNewlines)
    guard URL(fileURLWithPath: reported).resolvingSymlinksInPath().path == clone.resolvingSymlinksInPath().path else {
        fail("the CLI reports \(reported) as its models folder, not the copy at \(clone.path)")
    }
    return environment
}

extension Array {
    subscript(safe index: Int) -> Element? { indices.contains(index) ? self[index] : nil }
}

func problems(of words: [DemoWord], duration: Double, reference: [String]) -> [String] {
    var reasons: [String] = []
    let heard = words.map { comparable($0.text) }
    let expected = reference.map(comparable)
    if heard.isEmpty {
        reasons.append("no words heard")
    } else if heard != expected {
        let index = (0..<max(heard.count, expected.count)).first { heard[safe: $0] != expected[safe: $0] } ?? 0
        let counts = heard.count == expected.count ? "" : "heard \(heard.count) of \(expected.count) words, "
        reasons.append("\(counts)word \(index + 1) is \"\(heard[safe: index] ?? "nothing")\", expected \"\(expected[safe: index] ?? "nothing")\"")
    }
    if let first = words.first, first.start > firstWordLatest {
        reasons.append(String(format: "first word starts at %.2f s", first.start))
    }
    if let last = words.last, duration - last.end > lastWordLatestBeforeEnd {
        reasons.append(String(format: "last word ends %.2f s before the end", duration - last.end))
    }
    let isAligned = heard == expected
    for (index, (previous, next)) in zip(words, words.dropFirst()).enumerated() {
        let endsSentence = isAligned && (reference[index].last.map(sentenceEnds.contains) ?? false)
        let limit = endsSentence ? longestGapAfterSentence : longestGap
        if next.start - previous.end > limit {
            reasons.append(String(format: "%.2f s gap after \"%@\" (limit %.1f s)", next.start - previous.end, previous.text, limit))
        }
    }
    if !allowedDuration.contains(duration) {
        reasons.append(String(format: "runs %.2f s", duration))
    }
    return reasons
}

func largestGap(in words: [DemoWord]) -> Double {
    zip(words, words.dropFirst()).map { $1.start - $0.end }.max() ?? 0
}

func printTable(_ takes: [Take]) {
    print("take  length   level   peak  words  first   last  max gap  result")
    for take in takes {
        let verdict = take.reasons.isEmpty ? "pass" : "FAIL: " + take.reasons.joined(separator: "; ")
        print(String(
            format: "%4d  %5.2f s  %6.1f  %5.3f  %5d  %5.2f  %5.2f  %5.2f s  %@",
            take.number, take.duration, take.measured.speechLevelDB ?? 0, take.measured.peak, take.words.count,
            take.words.first?.start ?? 0, take.words.last?.end ?? 0, largestGap(in: take.words), verdict
        ))
    }
    for take in takes where !take.reasons.isEmpty {
        print("take \(take.number) heard: \(take.heard)")
    }
}

/// The passing take whose length is closest to the median length of the passing takes, the lowest take number on a tie.
func pick(from passing: [Take]) -> Take? {
    let lengths = passing.map(\.duration).sorted()
    guard !lengths.isEmpty else { return nil }
    let middle = lengths.count / 2
    let median = lengths.count.isMultiple(of: 2) ? (lengths[middle - 1] + lengths[middle]) / 2 : lengths[middle]
    func distance(_ take: Take) -> Int { Int((abs(take.duration - median) * 1_000_000).rounded()) }
    return passing.min { (distance($0), $0.number) < (distance($1), $1.number) }
}

func shipmentFromRecording(_ recording: URL, language: String, referenceText: String?, in folder: URL) -> Shipment {
    guard FileManager.default.isReadableFile(atPath: recording.path) else { fail("cannot read \(recording.path)") }
    print("speaking: \(recording.lastPathComponent)")
    let encoded = folder.appendingPathComponent("recording.m4a")
    encode(recording, to: encoded)
    let measured = measure(encoded)
    let environment = cliEnvironment(in: folder)
    let model = installedModel(environment: environment)
    print("transcribing with \(model)…")
    let words = clampedAndSorted(
        timings(model: model, clip: encoded, language: language, environment: environment),
        duration: rounded(measured.duration, places: 3)
    )
    guard !words.isEmpty else { fail("the transcript has no word timings") }
    return Shipment(
        clip: encoded, duration: rounded(measured.duration, places: 3), levels: measured.levels, words: words,
        reference: referenceWords(of: referenceText), voice: nil, model: model
    )
}

func shipmentFromTakes(
    language: String, clip: Clip, voiceName: String?, takeCount: Int, referenceText: String?, in folder: URL
) -> Shipment {
    let voice = "\(clip.pack)/\(voiceName ?? clip.voice)"
    let takesDirectory = folder.appendingPathComponent("takes", isDirectory: true)
    var builder = ProcessInfo.processInfo.environment
    builder["PAROLA_BUILD_INTRO_CLIP"] = "1"
    builder["PAROLA_INTRO_CLIP_VOICE"] = voice
    builder["PAROLA_INTRO_CLIP_LANGUAGE"] = language
    builder["PAROLA_INTRO_CLIP_TEXT"] = referenceText ?? clip.spoken
    builder["PAROLA_INTRO_CLIP_TAKES"] = String(takeCount)
    builder["PAROLA_INTRO_CLIP_OUT"] = takesDirectory.path
    print("rendering \(takeCount) takes with \(voice)…")
    run(which("taskpolicy"), ["-b", which("swift"), "test", "--package-path", "ParolaCore", "--filter", "IntroClipBuilder"], environment: builder)

    guard let data = try? Data(contentsOf: takesDirectory.appendingPathComponent("takes.json")),
          let infos = try? JSONDecoder().decode([TakeInfo].self, from: data),
          infos.count == takeCount
    else {
        fail("the builder did not list \(takeCount) takes in takes.json, so the test filter may have matched nothing")
    }

    let reference = referenceWords(of: referenceText ?? clip.reference)
    let environment = cliEnvironment(in: folder)
    let model = installedModel(environment: environment)
    print("transcribing with \(model)…")
    var takes: [Take] = []
    for (index, info) in infos.enumerated() {
        let source = takesDirectory.appendingPathComponent(info.file)
        guard FileManager.default.isReadableFile(atPath: source.path) else { fail("take \(index + 1) has no file at \(source.path)") }
        let encoded = folder.appendingPathComponent("take-\(index + 1).m4a")
        encode(source, to: encoded)
        let measured = measure(encoded)
        let duration = rounded(measured.duration, places: 3)
        let heard = clampedAndSorted(
            timings(model: model, clip: encoded, language: language, environment: environment)
                .filter { !comparable($0.text).isEmpty },
            duration: duration
        )
        takes.append(Take(
            number: index + 1, clip: encoded, measured: measured, words: heard,
            heard: heard.map(\.text).joined(separator: " "),
            reasons: problems(of: heard, duration: duration, reference: reference)
        ))
    }
    printTable(takes)
    guard let chosen = pick(from: takes.filter { $0.reasons.isEmpty }) else {
        fail("no take passed, so nothing under \(outputDirectory.path) changed")
    }
    let info = infos[chosen.number - 1]
    print(String(
        format: "shipping take %d: %.2f s, speech level %.1f dBFS and peak %.3f in the builder's WAV",
        chosen.number, chosen.duration, info.speechLevelDB, info.peak
    ))
    return Shipment(
        clip: chosen.clip, duration: chosen.duration, levels: chosen.measured.levels, words: chosen.words,
        reference: reference, voice: voice, model: model
    )
}

var positional: [String] = []
var voiceOverride: String?
var takesOverride: Int?
var referenceText: String?
var arguments = Array(CommandLine.arguments.dropFirst())
while let argument = arguments.first {
    arguments.removeFirst()
    switch argument {
    case "--voice":
        guard let name = arguments.first, !name.contains("/") else { fail("--voice needs a voice name such as alba") }
        voiceOverride = name
        arguments.removeFirst()
    case "--takes":
        guard let count = arguments.first.flatMap({ Int($0) }), count > 0 else { fail("--takes needs a positive number") }
        takesOverride = count
        arguments.removeFirst()
    case "--text":
        guard let sentence = arguments.first else { fail("--text needs the sentence the clip says") }
        referenceText = sentence
        arguments.removeFirst()
    case "-h", "--help":
        print("""
        Usage: scripts/build-intro-clip.sh <en|it> [recording] [--text "what the clip says"] [--voice NAME] [--takes N]

        Without a recording, Parola's Pocket voice for the language (Alba in English, Giovanni in Italian)
        reads the introduction's sentence N times (4 by default). Whisper listens to each take, and the
        script ships the one that passes its checks and runs closest to the median length. If none
        passes, it prints why and changes nothing. --voice picks another voice of the same pack, by the
        name the voice chooser shows (michael for English). --text replaces both the sentence the voice
        reads and the reference the screen shows.

        With a recording the script ships that take. --text is then the reference: each transcribed word
        takes the casing and punctuation of the reference word it matches, anything unmatched keeps what
        the model heard, and the count of matches is printed. Write it the way it should read on screen,
        since that is what ships. Without --text the only edit is the app's name, which is written
        "Parola" wherever it is heard. --voice and --takes are an error with a recording.
        """)
        exit(0)
    default:
        positional.append(argument)
    }
}

guard let language = positional.first, let clip = clips[language], positional.count <= 2 else {
    fail("first argument must be en or it, optionally followed by a recording")
}
if positional.count > 1, voiceOverride != nil || takesOverride != nil {
    fail("--voice and --takes only apply when the script renders the clip itself")
}

let work = FileManager.default.temporaryDirectory.appendingPathComponent("parola-intro-clip-\(UUID().uuidString)", isDirectory: true)
do {
    try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
} catch {
    fail("could not create \(work.path): \(error.localizedDescription)")
}
workDirectory = work
defer { try? FileManager.default.removeItem(at: work) }

let shipment = positional.count > 1
    ? shipmentFromRecording(URL(fileURLWithPath: positional[1]), language: language, referenceText: referenceText, in: work)
    : shipmentFromTakes(
        language: language, clip: clip, voiceName: voiceOverride, takeCount: takesOverride ?? defaultTakes,
        referenceText: referenceText, in: work
    )

var words = shipment.words
if shipment.reference.isEmpty {
    words = words.map { DemoWord(text: capitalisingAppName($0.text), start: $0.start, end: $0.end) }
} else {
    let alignment = aligned(words, to: shipment.reference)
    words = alignment.words
    print("aligned \(alignment.matched) of \(words.count) words to the reference text")
}

let script = DemoScriptFile(
    text: words.map(\.text).joined(separator: " "),
    speaker: clip.speaker,
    duration: shipment.duration,
    levelRate: levelRate,
    levels: shipment.levels,
    words: words,
    voice: shipment.voice
)

let encoder = JSONEncoder()
encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
guard let data = try? encoder.encode(script) else { fail("could not encode the script") }

let clipURL = outputDirectory.appendingPathComponent("demo-\(language).m4a")
let scriptURL = outputDirectory.appendingPathComponent("demo-\(language).json")
do {
    try FileManager.default.createDirectory(at: outputDirectory, withIntermediateDirectories: true)
    let staged = work.appendingPathComponent("demo-\(language).json")
    try data.write(to: staged)
    try? FileManager.default.removeItem(at: clipURL)
    try? FileManager.default.removeItem(at: scriptURL)
    try FileManager.default.moveItem(at: shipment.clip, to: clipURL)
    try FileManager.default.moveItem(at: staged, to: scriptURL)
} catch {
    fail("could not write the clip: \(error.localizedDescription)")
}

for word in words {
    print(String(format: "%7.2f %7.2f  %@", word.start, word.end, word.text))
}
let ordered = script.levels.sorted()
print("""
\nwrote \(clipURL.path) (\(String(format: "%.2f", script.duration)) s)
wrote \(scriptURL.path) with \(shipment.model) (\(words.count) words, \(script.levels.count) levels; \
min \(ordered.first ?? 0), median \(ordered[ordered.count / 2]), max \(ordered.last ?? 0))
""")
if words.count > 3 {
    print(String(format: "the fourth word ends at %.2f s", words[3].end))
}
