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

    @Test("an introduction and an address the speaker answers are both kept, each with its whole sentence as the transcript has it")
    func keepsWhatTheTranscriptBearsOut() async throws {
        let found = try await find(Self.reply([
            ("Speaker 2", "Steve", "introduction", "hi, i'm Steve, I look after the design team"),
            ("Speaker 3", "Maria", "address", "Maria, what do you think about the budget?"),
        ]))

        #expect(found == [
            SpeakerNameSuggestion(
                label: "Speaker 2", name: "Steve", heard: "Steve", quote: "Hi, I'm Steve, I look after the design team.",
                segmentID: 1, evidence: .introduction
            ),
            SpeakerNameSuggestion(
                label: "Speaker 3", name: "Maria", heard: "Maria", quote: "Maria, what do you think about the budget?",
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

    @Test("a line that calls two people names neither, whoever answers")
    func addressToTwoPeople() async throws {
        let line = "Anna, Marco, which of you wants to start?"
        let transcript = Self.transcript([("Speaker 1", line), ("Speaker 2", "I'll go first.")])
        let found = try await find(
            Self.reply([("Speaker 2", "Anna", "address", line)]), in: transcript, unnamed: ["Speaker 1", "Speaker 2"]
        )
        #expect(found.isEmpty)
    }

    @Test("an address the speaker says to themselves is dropped")
    func addressBySameSpeaker() async throws {
        let found = try await find(Self.reply([("Speaker 1", "Maria", "address", "Maria, what do you think")]))
        #expect(found.isEmpty)
    }

    @Test("a name only mentioned, whatever mark follows it, or written lower case, is no call, even when the next speaker talks")
    func mentionInPassing() async throws {
        let found = try await find(Self.reply([
            ("Speaker 2", "Paolo", "address", "I spoke to Paolo yesterday about it."),
            ("Speaker 1", "everyone", "introduction", "Morning everyone"),
        ]))
        #expect(found.isEmpty)

        let mentions = [
            "Have you heard from Paolo?", "I spoke to Paolo, he agreed.", "Great, thanks, Paolo.", "See you, Paolo!",
            "Thanks, Paolo, that was clear.", "Meanwhile, Paolo, who is away, sent notes.",
            "Hai sentito Paolo?", "Ho parlato con Paolo, è d'accordo.",
            "Kennst du Paolo?", "Ich war bei Paolo, er ist einverstanden.",
            "¿Conoces a Paolo?", "Hablé con Paolo, está de acuerdo.",
            "Tu connais Paolo ?", "J'ai parlé à Paolo, il est d'accord.",
        ]
        for line in mentions {
            let transcript = Self.transcript([("Speaker 1", line), ("Speaker 2", "Not yet."), ("Speaker 1", "Fine.")])
            let kept = try await find(
                Self.reply([("Speaker 2", "Paolo", "address", line)]), in: transcript, unnamed: ["Speaker 1", "Speaker 2"]
            )
            #expect(kept.isEmpty, "kept \(line)")
        }
    }

    @Test("a call opens a sentence, or closes a question after a comma")
    func callsStandAtAnEdge() async throws {
        let calls = ["Paolo, what do you think?", "Right. Paolo, your turn.", "What do you think, Paolo?", "¿Y tú, Paolo?"]
        for line in calls {
            let transcript = Self.transcript([("Speaker 1", line), ("Speaker 2", "I agree."), ("Speaker 1", "Fine.")])
            let kept = try await find(
                Self.reply([("Speaker 2", "Paolo", "address", line)]), in: transcript, unnamed: ["Speaker 1", "Speaker 2"]
            )
            #expect(kept.map(\.name) == ["Paolo"], "dropped \(line)")
        }
    }

    @Test("a name followed by an apostrophe is someone else's: \"I'm Tom's brother\", \"This is Tom's idea\"")
    func possessives() async throws {
        let transcript = Self.transcript([
            ("Speaker 1", "Who is covering today?"),
            ("Speaker 2", "I'm Tom's brother, I'm covering for him."),
            ("Speaker 3", "Hi, this is Tom’s idea."),
            ("Speaker 1", "Anna's, what do you think?"),
            ("Speaker 4", "Good."),
        ])
        let unnamed: Set<String> = ["Speaker 1", "Speaker 2", "Speaker 3", "Speaker 4"]
        let claims = [
            ("Speaker 2", "Tom", "introduction", "I'm Tom"),
            ("Speaker 3", "Tom", "introduction", "Hi, this is Tom"),
            ("Speaker 4", "Anna", "address", "Anna's, what do you think?"),
        ]
        for claim in claims {
            let kept = try await find(Self.reply([claim]), in: transcript, unnamed: unnamed)
            #expect(kept.isEmpty, "kept \(claim.3)")
        }
    }

    @Test("an introduction phrase opens a sentence or follows a greeting; one that points at someone needs a greeting opening the turn")
    func introductionPhrasesOpenAClause() async throws {
        let transcript = Self.transcript([
            ("Speaker 1", "Welcome, everyone."),
            ("Speaker 1", "This is Tom, he joins us from sales."),
            ("Speaker 2", "Hi, this is Tom from support."),
            ("Speaker 3", "I responsabili sono Marco e Giulia."),
            ("Speaker 4", "Di cosa parla Marco?"),
            ("Speaker 5", "C'est Marie qui présente."),
            ("Speaker 6", "Ecco Marco, il nostro designer."),
            ("Speaker 7", "He said \"I'm Paul\" and left."),
            ("Speaker 8", "Ciao, sono Luca."),
            ("Speaker 9", "Bonjour, c'est Marie."),
            ("Speaker 10", "Io sono Giulia."),
            ("Speaker 11", "Hola a todos, me llamo Ana."),
        ])
        let unnamed = Set(transcript.uniqueSpeakers)
        let found = try await find(Self.reply([
            ("Speaker 1", "Tom", "introduction", "This is Tom, he joins us from sales."),
            ("Speaker 2", "Tom", "introduction", "Hi, this is Tom from support."),
            ("Speaker 3", "Marco", "introduction", "I responsabili sono Marco e Giulia."),
            ("Speaker 4", "Marco", "introduction", "Di cosa parla Marco?"),
            ("Speaker 5", "Marie", "introduction", "C'est Marie qui présente."),
            ("Speaker 6", "Marco", "introduction", "Ecco Marco, il nostro designer."),
            ("Speaker 7", "Paul", "introduction", "I'm Paul"),
            ("Speaker 8", "Luca", "introduction", "Ciao, sono Luca."),
            ("Speaker 9", "Marie", "introduction", "Bonjour, c'est Marie."),
            ("Speaker 10", "Giulia", "introduction", "Io sono Giulia."),
            ("Speaker 11", "Ana", "introduction", "me llamo Ana"),
        ]), in: transcript, unnamed: unnamed)

        #expect(found.map(\.label) == ["Speaker 2", "Speaker 8", "Speaker 9", "Speaker 10", "Speaker 11"])
        #expect(found.map(\.name) == ["Tom", "Luca", "Marie", "Giulia", "Ana"])
    }

    @Test("a phrase that points at someone counts only when the name ends the sentence or the speaker says where they are or speak from")
    func pointingNeedsTheNameToStand() async throws {
        let dropped = [
            "Hi everyone, this is Tom, our new designer.", "Bonjour, c'est Tom, notre graphiste.",
            "Ciao, ecco Tom, il nostro designer.", "Hallo, hier ist Tom, unser Designer.", "Hola, este es Tom, nuestro diseñador.",
            "Hi, this is Tom and Anna.",
        ]
        let kept = ["Hi, this is Tom.", "Hi, this is Tom from support.", "Hello, this is Tom speaking.", "Hallo, hier ist Tom."]
        for line in dropped + kept {
            let transcript = Self.transcript([("Speaker 1", "Who is there?"), ("Speaker 2", line)])
            let found = try await find(
                Self.reply([("Speaker 2", "Tom", "introduction", line)]), in: transcript, unnamed: ["Speaker 1", "Speaker 2"]
            )
            #expect(found.map(\.name) == (kept.contains(line) ? ["Tom"] : []), "\(line)")
        }
    }

    @Test("a name is someone else's when any word of it, as it runs on in the line, takes an apostrophe")
    func possessiveOnALaterWord() async throws {
        let transcript = Self.transcript([("Speaker 1", "Who is that?"), ("Speaker 2", "I'm Tom Smith's brother, covering for him.")])
        let found = try await find(
            Self.reply([("Speaker 2", "Tom", "introduction", "I'm Tom Smith's brother")]), in: transcript, unnamed: ["Speaker 1", "Speaker 2"]
        )
        #expect(found.isEmpty)
    }

    @Test("a sentence that asks is never an introduction, in any language")
    func questionsIntroduceNobody() async throws {
        for line in ["Parla Marco?", "Sono Giulia?", "I'm Tom?", "Ich bin Thomas?", "¿Soy Ana?", "Je suis Marie ?", "Anna here?"] {
            let name = line.split(whereSeparator: { !$0.isLetter }).first { $0.first?.isUppercase == true && !["Parla", "Sono", "I", "Ich", "Soy", "Je"].contains(String($0)) }.map(String.init) ?? ""
            let transcript = Self.transcript([("Speaker 1", "Who is there?"), ("Speaker 2", line)])
            let found = try await find(
                Self.reply([("Speaker 2", name, "introduction", line)]), in: transcript, unnamed: ["Speaker 1", "Speaker 2"]
            )
            #expect(found.isEmpty, "\(line)")
        }
    }

    @Test("a long sentence is shown around the name, with the cut marked")
    func longSentenceIsCut() async throws {
        let long = "Hi, I'm Steve and " + String(repeating: "I have been looking after the design of the new app for years ", count: 5) + "now."
        let transcript = Self.transcript([("Speaker 1", "Who is that?"), ("Speaker 2", long)])
        let found = try await find(
            Self.reply([("Speaker 2", "Steve", "introduction", "I'm Steve")]), in: transcript, unnamed: ["Speaker 1", "Speaker 2"]
        )
        let quote = try #require(found.first?.quote)
        #expect(quote.hasPrefix("Hi, I'm Steve and"))
        #expect(quote.hasSuffix(" …"))
        #expect(quote.count <= SpeakerNameCheck.longestQuote + 4)
        #expect(SpeakerNameCheck.holds(try #require(found.first), in: transcript, unnamed: ["Speaker 1", "Speaker 2"]))
    }

    @Test("\"Anna\" and \"Anna Rossi\" are one person for the conflict rules")
    func onePersonTwoSpellings() async throws {
        let transcript = Self.transcript([
            ("Speaker 1", "Anna Rossi, are you there?"),
            ("Speaker 3", "Yes, here."),
            ("Speaker 2", "Hi, I'm Anna."),
        ])
        let found = try await find(Self.reply([
            ("Speaker 3", "Anna Rossi", "address", "Anna Rossi, are you there?"),
            ("Speaker 2", "Anna", "introduction", "Hi, I'm Anna."),
        ]), in: transcript, unnamed: ["Speaker 1", "Speaker 2", "Speaker 3"])
        #expect(found.map(\.label) == ["Speaker 2"])
    }

    @Test("a run's findings join what the entry kept: a fresh one wins a tie, a conflict drops both, nothing is lost for finding nothing")
    func merging() {
        let steve = SpeakerNameSuggestion(
            label: "Speaker 2", name: "Steve", heard: "Steve", quote: "Hi, I'm Steve", segmentID: 1, evidence: .introduction
        )
        let maria = SpeakerNameSuggestion(
            label: "Speaker 3", name: "Maria", heard: "Maria", quote: "Maria, what do you think", segmentID: 2, evidence: .address
        )
        var fresher = steve
        fresher.quote = "Hi, I'm Steve, I look after the design team."
        let bob = SpeakerNameSuggestion(
            label: "Speaker 2", name: "Bob", heard: "Bob", quote: "I'm Bob", segmentID: 5, evidence: .introduction
        )
        #expect(SpeakerNameCheck.merged([steve], with: [], in: Self.meeting) == [steve])
        #expect(SpeakerNameCheck.merged([maria], with: [steve], in: Self.meeting) == [steve, maria])
        #expect(SpeakerNameCheck.merged([steve], with: [fresher], in: Self.meeting) == [fresher])
        #expect(SpeakerNameCheck.merged([steve, maria], with: [bob], in: Self.meeting) == [maria])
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
            ("Speaker 2", "Thanks. I'm Marta, actually."),
            ("Speaker 1", "Sorry. Giulia, over to you."),
            ("Speaker 2", "Happy to. My name is Marta, as I said."),
        ])
        let introductionWins = try await find(Self.reply([
            ("Speaker 2", "Maria", "address", "Maria, welcome."),
            ("Speaker 2", "Marta", "introduction", "I'm Marta"),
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
        #expect(found.map(\.quote) == ["Hi, I'm Steve, I look after the design team."])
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

    @Test("a kept suggestion meets the same rules as a new claim when its line is edited", arguments: [
        "Ask Steve tomorrow.", "Hi, I'm Steve's brother.", "He said \"Hi, I'm Steve\" and left.", "Thanks, though I'm Steve.",
        "Hi, I'm steve, from design.",
    ])
    func holdsTheSameRules(edit: String) {
        let short = SpeakerNameSuggestion(
            label: "Speaker 2", name: "Steve", heard: "Steve", quote: "Steve", segmentID: 1, evidence: .introduction
        )
        #expect(SpeakerNameCheck.holds(short, in: Self.meeting, unnamed: Self.allUnnamed))
        var edited = Self.meeting
        edited.segments[1].text = edit
        #expect(!SpeakerNameCheck.holds(short, in: edited, unnamed: Self.allUnnamed))

        let maria = SpeakerNameSuggestion(
            label: "Speaker 3", name: "Maria", heard: "Maria", quote: "Maria", segmentID: 2, evidence: .address
        )
        #expect(SpeakerNameCheck.holds(maria, in: Self.meeting, unnamed: Self.allUnnamed))
        var mentioned = Self.meeting
        mentioned.segments[2].text = "Thanks. Have you heard from Maria?"
        #expect(!SpeakerNameCheck.holds(maria, in: mentioned, unnamed: Self.allUnnamed))
    }

    @Test("a bundle taken in from outside leaves its name suggestions behind")
    func adoptDropsSuggestions() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("names-adopt-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let one = LibraryStore(libraryURL: root.appendingPathComponent("one"), extraIndexer: nil)
        let other = LibraryStore(libraryURL: root.appendingPathComponent("other"), extraIndexer: nil)
        let added = try await one.add(transcript: Self.meeting, audioSource: nil)
        let key = SpeakerNameSuggestions.key(of: Self.meeting)
        try await one.mutateSpeakerNameSuggestions(for: added.id) { kept in
            kept.offered = [SpeakerNameSuggestion(
                label: "Speaker 2", name: "Steve", heard: "Steve", quote: "Hi, I'm Steve", segmentID: 1, evidence: .introduction
            )]
            kept.dismissed = [DismissedSpeakerName(label: "Speaker 3", name: "Maria")]
            kept.readTranscript = key
        }
        #expect(try await one.load(added.id).entry.manifest.speakerNameSuggestions != nil)

        let adopted = try await other.adopt(parolaBundle: added.bundleURL)
        #expect(adopted.manifest.speakerNameSuggestions == nil)
        #expect(try ParolaDocument.read(at: adopted.bundleURL).manifest.speakerNameSuggestions == nil)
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
