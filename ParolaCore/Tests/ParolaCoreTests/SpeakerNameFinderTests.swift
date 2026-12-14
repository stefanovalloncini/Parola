import Foundation
import Testing
@testable import ParolaCore

@Suite("Speaker names from the conversation")
struct SpeakerNameFinderTests {
    private static func transcript(_ lines: [(String?, String)]) -> Transcript {
        Transcript(
            segments: lines.enumerated().map { index, line in
                TranscriptSegment(id: index, start: Double(index) * 5, end: Double(index) * 5 + 4, text: line.1, speaker: line.0)
            },
            language: "en",
            modelName: "stub"
        )
    }

    private static func reply(_ claims: [(speaker: String, name: String, kind: String, line: String)]) -> String {
        let objects: [[String: String]] = claims.map { ["speaker": $0.speaker, "name": $0.name, "kind": $0.kind, "line": $0.line] }
        let data = try? JSONSerialization.data(withJSONObject: objects, options: [.sortedKeys])
        return data.map { String(decoding: $0, as: UTF8.self) } ?? "[]"
    }

    private static let meeting = transcript([
        ("Speaker 1", "Morning everyone, shall we start?"),
        ("Speaker 2", "Hi, I'm Steve, I look after the design team."),
        ("Speaker 1", "Thanks. Maria, what do you think about the budget?"),
        ("Speaker 3", "I think it is too tight for the second half."),
        ("Speaker 1", "I spoke to Paolo yesterday about it."),
        ("Speaker 2", "Fair enough."),
    ])

    private static let allUnnamed: Set<String> = ["Speaker 1", "Speaker 2", "Speaker 3"]

    private func find(
        _ reply: String,
        in transcript: Transcript = meeting,
        unnamed: Set<String> = allUnnamed,
        guests: [SpeakerCandidate] = [],
        dismissed: [DismissedSpeakerName] = []
    ) async throws -> [SpeakerNameSuggestion] {
        let model = MockLanguageModel(scriptedResponses: [reply])
        let request = SpeakerNameRequest(transcript: transcript, unnamed: unnamed, guests: guests, dismissed: dismissed)
        return try await SpeakerNameFinder(budget: TokenBudget(tokens: 100_000), features: .all)
            .suggestions(for: request, model: model)
    }

    @Test("an introduction and an address the speaker answers are both kept, with the line as the transcript has it")
    func keepsWhatTheTranscriptBearsOut() async throws {
        let found = try await find(Self.reply([
            ("Speaker 2", "Steve", "introduction", "hi, i'm Steve, I look after the design team"),
            ("Speaker 3", "Maria", "address", "Maria, what do you think about the budget?"),
        ]))

        #expect(found == [
            SpeakerNameSuggestion(
                label: "Speaker 2", name: "Steve", heard: "Steve", quote: "Hi, I'm Steve, I look after the design team",
                segmentID: 1, evidence: .introduction
            ),
            SpeakerNameSuggestion(
                label: "Speaker 3", name: "Maria", heard: "Maria", quote: "Maria, what do you think about the budget",
                segmentID: 2, evidence: .address
            ),
        ])
    }

    @Test("a line the transcript doesn't have is dropped")
    func madeUpQuote() async throws {
        let found = try await find(Self.reply([("Speaker 2", "Steve", "introduction", "Hello, my name is Steve.")]))
        #expect(found.isEmpty)
    }

    @Test("a line that doesn't hold the name is dropped")
    func quoteWithoutTheName() async throws {
        let found = try await find(Self.reply([("Speaker 2", "Steven", "introduction", "I look after the design team")]))
        #expect(found.isEmpty)
    }

    @Test("an introduction another speaker said is dropped, even when the named speaker talks next")
    func introductionFromAnotherSpeaker() async throws {
        let found = try await find(Self.reply([("Speaker 1", "Steve", "introduction", "Hi, I'm Steve")]))
        #expect(found.isEmpty)
    }

    @Test("an address answered by someone else is dropped")
    func addressAnsweredBySomeoneElse() async throws {
        let found = try await find(Self.reply([("Speaker 2", "Maria", "address", "Maria, what do you think about the budget?")]))
        #expect(found.isEmpty)
    }

    @Test("an address the speaker says to themselves is dropped")
    func addressBySameSpeaker() async throws {
        let found = try await find(Self.reply([("Speaker 1", "Maria", "address", "Maria, what do you think")]))
        #expect(found.isEmpty)
    }

    @Test("a name only mentioned, or written lower case in the transcript, is dropped when no speaker answers to it")
    func mentionInPassing() async throws {
        let found = try await find(Self.reply([
            ("Speaker 2", "Paolo", "address", "I spoke to Paolo yesterday about it."),
            ("Speaker 1", "everyone", "introduction", "Morning everyone"),
        ]))
        #expect(found.isEmpty)
    }

    @Test("an introduction gives the name as the speaker's own; calling someone, or 'ci sono', is not one")
    func introductionsSayTheName() async throws {
        let transcript = Self.transcript([
            ("Speaker 1", "Buongiorno a tutti. Giulia, vuoi cominciare tu con i dati?"),
            ("Speaker 2", "Certo. Ci sono Marco e Luca con me."),
            ("Speaker 3", "Ich bin der Thomas, aus dem Vertrieb."),
            ("Speaker 4", "Sorry. Anna here, I was muted."),
        ])
        let unnamed: Set<String> = ["Speaker 1", "Speaker 2", "Speaker 3", "Speaker 4"]
        let found = try await find(Self.reply([
            ("Speaker 1", "Giulia", "introduction", "Giulia, vuoi cominciare tu con i dati?"),
            ("Speaker 2", "Marco", "introduction", "Ci sono Marco e Luca con me."),
            ("Speaker 3", "Thomas", "introduction", "Ich bin der Thomas, aus dem Vertrieb."),
            ("Speaker 4", "Anna", "introduction", "Anna here, I was muted."),
        ]), in: transcript, unnamed: unnamed)

        #expect(found.map(\.label) == ["Speaker 3", "Speaker 4"])
        #expect(found.map(\.name) == ["Thomas", "Anna"])
    }

    @Test("a claim with the name where the label goes takes the label its line gives, and is checked the same way")
    func nameInPlaceOfTheLabel() async throws {
        let found = try await find(Self.reply([
            ("Steve", "Steve", "introduction", "Hi, I'm Steve, I look after the design team."),
            ("Maria", "Maria", "address", "Maria, what do you think about the budget?"),
            ("Paolo", "Paolo", "address", "I spoke to Paolo yesterday about it."),
        ]))
        #expect(found.map(\.label) == ["Speaker 2", "Speaker 3"])
        #expect(found.map(\.name) == ["Steve", "Maria"])
    }

    @Test("a speaker already named, the user's own side and a taken name are never suggested")
    func namedLabelsAreLeftAlone() async throws {
        let transcript = Self.transcript([
            ("Me", "Hi, I'm Stefano. Anna, are you there?"),
            ("Anna Rossi", "Yes, I'm here, this is Anna."),
            ("Speaker 2", "And I'm Anna too, from sales."),
            ("Me", "Great. Luca, you're next."),
            ("Speaker 3", "Hello, Luca here."),
        ])
        let found = try await find(Self.reply([
            ("Me", "Stefano", "introduction", "Hi, I'm Stefano."),
            ("Anna Rossi", "Anna", "introduction", "this is Anna"),
            ("Speaker 2", "Anna", "introduction", "And I'm Anna too, from sales."),
            ("Speaker 3", "Luca", "address", "Luca, you're next."),
        ]), in: transcript, unnamed: ["Speaker 2", "Speaker 3"])

        #expect(found.map(\.label) == ["Speaker 3"])
        #expect(found.map(\.name) == ["Luca"])
    }

    @Test("one name on two speakers: the introduction wins over the address, two of a kind drop both")
    func oneNameOnTwoSpeakers() async throws {
        let transcript = Self.transcript([
            ("Speaker 1", "Steve, can you hear us?"),
            ("Speaker 2", "Yes. I'm Steve, by the way."),
            ("Speaker 1", "Good. Steve, go ahead."),
            ("Speaker 3", "Thanks."),
        ])
        let introductionWins = try await find(Self.reply([
            ("Speaker 3", "Steve", "address", "Good. Steve, go ahead."),
            ("Speaker 2", "Steve", "introduction", "I'm Steve, by the way."),
        ]), in: transcript)
        #expect(introductionWins.map(\.label) == ["Speaker 2"])

        let twoAddresses = try await find(Self.reply([
            ("Speaker 2", "Steve", "address", "Steve, can you hear us?"),
            ("Speaker 3", "Steve", "address", "Steve, go ahead."),
        ]), in: transcript)
        #expect(twoAddresses.isEmpty)
    }

    @Test("two names on one speaker: the introduction wins over the address, two of a kind drop both")
    func twoNamesOnOneSpeaker() async throws {
        let transcript = Self.transcript([
            ("Speaker 1", "Maria, welcome."),
            ("Speaker 2", "Thanks, though I'm Marta actually."),
            ("Speaker 1", "Sorry. Giulia, over to you."),
            ("Speaker 2", "Happy to. My name is Marta, as I said."),
        ])
        let introductionWins = try await find(Self.reply([
            ("Speaker 2", "Maria", "address", "Maria, welcome."),
            ("Speaker 2", "Marta", "introduction", "I'm Marta actually"),
        ]), in: transcript, unnamed: ["Speaker 1", "Speaker 2"])
        #expect(introductionWins.map(\.name) == ["Marta"])

        let twoAddresses = try await find(Self.reply([
            ("Speaker 2", "Maria", "address", "Maria, welcome."),
            ("Speaker 2", "Giulia", "address", "Giulia, over to you."),
        ]), in: transcript, unnamed: ["Speaker 1", "Speaker 2"])
        #expect(twoAddresses.isEmpty)
    }

    @Test("a first name that is one guest's takes the guest's full name; one shared by two guests stays as heard")
    func guestNames() async throws {
        let one = try await find(
            Self.reply([("Speaker 2", "Steve", "introduction", "I'm Steve")]),
            guests: [SpeakerCandidate(name: "Steve Rogers", email: "steve@example.com"), SpeakerCandidate(name: "Maria Hill")]
        )
        #expect(one.map(\.name) == ["Steve Rogers"])
        #expect(one.map(\.heard) == ["Steve"])

        let two = try await find(
            Self.reply([("Speaker 2", "Steve", "introduction", "I'm Steve")]),
            guests: [SpeakerCandidate(name: "Steve Rogers"), SpeakerCandidate(name: "Steve Jobs")]
        )
        #expect(two.map(\.name) == ["Steve"])
    }

    @Test("a name turned down for a speaker is not offered to it again")
    func dismissedNames() async throws {
        let found = try await find(
            Self.reply([("Speaker 2", "Steve", "introduction", "I'm Steve")]),
            dismissed: [DismissedSpeakerName(label: "Speaker 2", name: "steve")]
        )
        #expect(found.isEmpty)
    }

    @Test("the answer is read through prose, code fences, a wrapping object, other key names and a trailing comma")
    func junkAroundTheAnswer() {
        let reply = """
        Sure! Here are the names I found:
        ```json
        {"names": [
          {"Speaker_Label": "Speaker 2", "name": "Steve", "type": "Introduction", "quote": "I'm Steve"},
          {"speaker": "Speaker 3", "name": "Maria", "kind": "address", "line": "Maria, what do you think",},
        ]}
        ```
        Let me know if you need anything else.
        """
        #expect(SpeakerNameFinder.parse(reply) == [
            SpeakerNameClaim(label: "Speaker 2", name: "Steve", line: "I'm Steve", evidence: .introduction),
            SpeakerNameClaim(label: "Speaker 3", name: "Maria", line: "Maria, what do you think", evidence: .address),
        ])
        #expect(SpeakerNameFinder.parse("No names are given away here.").isEmpty)
        #expect(SpeakerNameFinder.parse("[]").isEmpty)
    }

    @Test("a line copied with its speaker label in front still counts")
    func labelInFrontOfTheLine() async throws {
        let found = try await find(Self.reply([("Speaker 2", "Steve", "introduction", "Speaker 2: Hi, I'm Steve")]))
        #expect(found.map(\.quote) == ["Hi, I'm Steve"])
    }

    @Test("a long transcript is read a window at a time, and what each window finds is checked against the whole")
    func windowsMerge() async throws {
        let filler = String(repeating: "and then we went over the numbers again ", count: 6)
        var lines: [(String?, String)] = [("Speaker 1", "Hello, my name is Anna and I chair this.")]
        for index in 0..<40 { lines.append((index.isMultiple(of: 2) ? "Speaker 1" : "Speaker 2", filler)) }
        lines.append(("Speaker 1", "Bruno, your view?"))
        lines.append(("Speaker 2", "I agree with the plan."))
        let transcript = Self.transcript(lines)
        let instructions = TokenBudget.estimateTokens(SpeakerNameFinder.instructions)
        let budget = TokenBudget(tokens: instructions + 600)
        let model = MockLanguageModel(scriptedResponses: [Self.reply([("Speaker 1", "Anna", "introduction", "my name is Anna")])])
        let windows = await TranscriptWindows.split(
            transcript, budget: budget, instructions: SpeakerNameFinder.instructions, line: SpeakerNameFinder.line(for:),
            render: { SpeakerNameFinder.prompt(for: $0, unnamed: ["Speaker 1", "Speaker 2"]) }
        )
        #expect(windows.count > 2)
        for _ in 1..<(windows.count - 1) { await model.enqueue("[]") }
        await model.enqueue(Self.reply([("Speaker 2", "Bruno", "address", "Bruno, your view?")]))

        let found = try await SpeakerNameFinder(budget: budget, features: .all).suggestions(
            for: SpeakerNameRequest(transcript: transcript, unnamed: ["Speaker 1", "Speaker 2"]), model: model
        )

        #expect(await model.receivedPrompts.count == windows.count)
        #expect(found.map(\.name) == ["Anna", "Bruno"])
        #expect(found.map(\.segmentID) == [0, 41])
    }

    @Test("each call runs through the caller's turn, so it can be held back")
    func turnWrapsEveryCall() async throws {
        let calls = Counter()
        let model = MockLanguageModel(scriptedResponses: [Self.reply([("Speaker 2", "Steve", "introduction", "I'm Steve")])])
        let found = try await SpeakerNameFinder(budget: TokenBudget(tokens: 100_000), features: .all).suggestions(
            for: SpeakerNameRequest(transcript: Self.meeting, unnamed: Self.allUnnamed), model: model,
            turn: { call in
                await calls.increment()
                return try await call()
            }
        )
        #expect(await calls.value == 1)
        #expect(found.map(\.name) == ["Steve"])
    }

    @Test("a kept suggestion stops holding when its speaker is named, its line changes hands or its line is gone")
    func holds() async throws {
        let steve = SpeakerNameSuggestion(
            label: "Speaker 2", name: "Steve", heard: "Steve", quote: "Hi, I'm Steve", segmentID: 1, evidence: .introduction
        )
        let maria = SpeakerNameSuggestion(
            label: "Speaker 3", name: "Maria", heard: "Maria", quote: "Maria, what do you think", segmentID: 2, evidence: .address
        )
        #expect(SpeakerNameCheck.holds(steve, in: Self.meeting, unnamed: Self.allUnnamed))
        #expect(SpeakerNameCheck.holds(maria, in: Self.meeting, unnamed: Self.allUnnamed))

        #expect(!SpeakerNameCheck.holds(steve, in: Self.meeting, unnamed: ["Speaker 1", "Speaker 3"]))
        let renamed = Self.meeting.renamingSpeaker("Speaker 2", to: "Bob")
        #expect(!SpeakerNameCheck.holds(steve, in: renamed, unnamed: ["Speaker 1", "Speaker 3"]))

        var relabelled = Self.meeting
        relabelled.segments[3].speaker = "Speaker 4"
        #expect(!SpeakerNameCheck.holds(maria, in: relabelled, unnamed: Self.allUnnamed.union(["Speaker 4"])))

        var edited = Self.meeting
        edited.segments[1].text = "Hi, I look after the design team."
        #expect(!SpeakerNameCheck.holds(steve, in: edited, unnamed: Self.allUnnamed))

        var shorter = Self.meeting
        shorter.segments.remove(at: 1)
        #expect(!SpeakerNameCheck.holds(steve, in: shorter, unnamed: Self.allUnnamed))

        let stevePeople = Self.meeting.renamingSpeaker("Speaker 1", to: "Steve Rogers")
        #expect(!SpeakerNameCheck.holds(steve, in: stevePeople, unnamed: ["Speaker 2", "Speaker 3"]))
    }

    @Test("the transcript key moves with the words and their speakers, nothing else")
    func transcriptKey() {
        var moved = Self.meeting
        moved.segments[0].start = 0.5
        #expect(SpeakerNameSuggestions.key(of: moved) == SpeakerNameSuggestions.key(of: Self.meeting))
        var said = Self.meeting
        said.segments[0].text = "Morning all."
        #expect(SpeakerNameSuggestions.key(of: said) != SpeakerNameSuggestions.key(of: Self.meeting))
        let renamed = Self.meeting.renamingSpeaker("Speaker 3", to: "Speaker 4")
        #expect(SpeakerNameSuggestions.key(of: renamed) != SpeakerNameSuggestions.key(of: Self.meeting))
    }

    @Test("a manifest without suggestions reads as before, and one with them reads them back; a broken field reads as none")
    func manifestField() throws {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let plain = ParolaDocument.Manifest(
            createdAt: Date(timeIntervalSince1970: 1_800_000_000), originalAudioName: "a.wav", modelName: "stub", language: "en"
        )
        let plainJSON = try encoder.encode(plain)
        #expect(!String(decoding: plainJSON, as: UTF8.self).contains("speakerNameSuggestions"))
        #expect(try decoder.decode(ParolaDocument.Manifest.self, from: plainJSON) == plain)

        var kept = plain
        kept.speakerNameSuggestions = SpeakerNameSuggestions(
            offered: [SpeakerNameSuggestion(label: "Speaker 2", name: "Steve", heard: "Steve", quote: "I'm Steve", segmentID: 1, evidence: .introduction)],
            dismissed: [DismissedSpeakerName(label: "Speaker 3", name: "Maria")],
            readTranscript: "abc"
        )
        #expect(try decoder.decode(ParolaDocument.Manifest.self, from: try encoder.encode(kept)) == kept)

        var object = try #require(try JSONSerialization.jsonObject(with: plainJSON) as? [String: Any])
        object["speakerNameSuggestions"] = ["offered": "not a list", "readTranscript": 4]
        let broken = try JSONSerialization.data(withJSONObject: object)
        let read = try decoder.decode(ParolaDocument.Manifest.self, from: broken)
        #expect(read.speakerNameSuggestions?.offered == [])
        #expect(read.originalAudioName == "a.wav")
    }
}

private actor Counter {
    private(set) var value = 0
    func increment() { value += 1 }
}
