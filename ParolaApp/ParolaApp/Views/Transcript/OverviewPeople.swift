import SwiftUI
import ParolaCore

/// Who spoke. A row only asks for something when its speaker isn't anyone yet.
struct OverviewPeople: View {
    @Environment(AppModel.self) private var model
    @State private var speakerRows: [(label: String, count: Int)] = []
    @State private var firstLines: [String: TranscriptSegment] = [:]

    var body: some View {
        OverviewSection(title: Text("People"), menu: SectionMenu(label: "People Options", leaf: "Inspector.Menu.People")) {
            ForEach(speakerRows, id: \.label) { row in
                SpeakerPersonRow(label: row.label, segmentCount: row.count, firstLine: firstLines[row.label])
            }
            NameSuggestionStatus()
        } actions: {
            PeopleActions()
        }
        // Counting walks every segment; the body re-runs on the favourites toggle and on translation
        // progress, neither of which can change the count.
        .task(id: model.transcriptVersion) {
            speakerRows = model.peopleController.speakerSegmentCounts
            firstLines = SpeakerFirstLine.lines(in: model.transcript?.segments ?? [])
        }
    }
}

/// In the place of the people while nobody has told the voices apart.
struct OverviewDetectSpeakers: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        OverviewSection(title: Text("People")) {
            VStack(alignment: .leading, spacing: DS.Spacing.small) {
                Text("Choose Detect Speakers to see who says what.")
                    .font(DS.Font.secondary)
                    .foregroundStyle(DS.Color.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
                Button("Detect Speakers…") { model.openDetectSpeakersAgain() }
                    .sheetButton()
                    .controlSize(.small)
                    .axLeaf("Overview.Button.DetectSpeakers")
            }
            .inspectorRow(vertical: DS.Spacing.small)
        }
    }
}

/// The line each speaker's play button plays: their first of about two seconds, or their first when none is that long.
enum SpeakerFirstLine {
    static let minimumSeconds = 1.95

    static func lines(in segments: [TranscriptSegment]) -> [String: TranscriptSegment] {
        var first: [String: TranscriptSegment] = [:]
        var long: [String: TranscriptSegment] = [:]
        for segment in segments {
            guard let speaker = segment.speaker, !speaker.isEmpty else { continue }
            if first[speaker] == nil { first[speaker] = segment }
            if long[speaker] == nil, segment.end - segment.start >= minimumSeconds { long[speaker] = segment }
        }
        return first.merging(long) { _, long in long }
    }
}

/// A run reading the open entry for names, or what the last one asked for came to.
private struct NameSuggestionStatus: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let suggester = model.peopleController.nameSuggester
        if suggester.isReadingOpenEntry {
            OverviewProgressRow(text: "Looking for names…", leaf: "Inspector.Button.StopSuggestingNames") {
                suggester.stopReadingOpenEntry()
            }
        } else if let note = suggester.openEntryNote {
            Label {
                Text(verbatim: note.message)
                    .fixedSize(horizontal: false, vertical: true)
            } icon: {
                Image(systemName: note.failed ? "exclamationmark.triangle.fill" : NameSuggestionMark.symbol)
            }
            .font(DS.Font.secondary)
            .foregroundStyle(note.failed ? DS.Color.dangerText : DS.Color.secondaryText)
            .inspectorRow()
        }
    }
}

/// The People ⋯ menu: names from the conversation, and the two sheets that rename labels and look after the directory.
struct PeopleActions: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Button { model.peopleController.nameSuggester.suggestNamesForOpenEntry() } label: {
            Label("Suggest Names", systemImage: NameSuggestionMark.symbol)
        }
        .disabled(!model.peopleController.nameSuggester.canSuggestForOpenEntry)
        .axLeaf("Inspector.Button.SuggestNames")
        Button { model.showingSpeakersSheet = true } label: { Label("Rename Speakers…", systemImage: "pencil") }
            .axLeaf("Inspector.Button.RenameSpeakers")
        Button { model.peopleController.showingPeopleSheet = true } label: { Label("Manage People…", systemImage: DS.Symbol.people) }
            .axLeaf("Inspector.Button.ManagePeople")
    }
}

/// What a speaker row adds after the label: naming the person again next to an identical label says nothing.
enum SpeakerRowState: Equatable {
    case unassigned
    case assigned
    case person(String)

    static func of(person: Person?, label: String) -> SpeakerRowState {
        guard let person else { return .unassigned }
        return person.name == label ? .assigned : .person(person.name)
    }
}

/// One speaker in this transcript, as a row of its well: its circle, its name and how much of it there is. An assigned row opens the same menu on click.
struct SpeakerPersonRow: View {
    let label: String
    let segmentCount: Int
    var firstLine: TranscriptSegment?

    @Environment(AppModel.self) private var model
    @State private var naming = false
    @State private var draftName = ""
    @State private var hovering = false

    private var person: Person? { model.peopleController.person(forSpeaker: label) }
    private var state: SpeakerRowState { SpeakerRowState.of(person: person, label: label) }
    private var playsFirstLine: Bool { firstLine != nil && model.player != nil }

    /// The person whose name Parola gave this speaker by voice, while the user hasn't answered.
    private var voiceNamed: UUID? {
        guard let person, model.openEntryVoiceNames[person.id] != nil else { return nil }
        return person.id
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            speakerLine
            if let voiceNamed {
                VoiceNameMark(person: voiceNamed, leafPrefix: "Inspector.Button")
                    .padding(.leading, DS.Spacing.regular + DS.Library.avatarSidebar + DS.Spacing.small)
                    .padding(.trailing, DS.Spacing.regular)
                    .padding(.bottom, DS.Spacing.snug)
            } else if state == .unassigned, let suggestion = model.peopleController.nameSuggester.suggestion(for: label) {
                NameSuggestionMark(suggestion: suggestion, leafPrefix: "Inspector.Button")
                    .padding(.leading, DS.Spacing.regular + DS.Library.avatarSidebar + DS.Spacing.small)
                    .padding(.trailing, DS.Spacing.regular)
                    .padding(.bottom, DS.Spacing.snug)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .contain)
        .axLeaf("Inspector.People.Row.\(label)")
        .onTranscriptReplaced { naming = false }
        .alert("Assign speaker", isPresented: $naming) {
            TextField("Name", text: $draftName)
            Button("Cancel", role: .cancel) {}
            Button("Assign") { Task { await model.peopleController.assignSpeaker(label: label, toNewPersonNamed: draftName) } }
        }
    }

    /// The row's insets sit inside the menu, so an assigned row answers a click anywhere but on play.
    private var speakerLine: some View {
        HStack(spacing: 0) {
            speakerMenu
            if let firstLine, model.player != nil {
                FirstLineButton(label: label, line: firstLine)
                    .padding(.trailing, DS.Spacing.snug)
            }
        }
    }

    @ViewBuilder private var speakerMenu: some View {
        if state == .unassigned {
            identity {
                Menu { choices } label: {
                    Text("Assign…")
                        .font(DS.Font.secondary)
                        .foregroundStyle(DS.Color.accentInk)
                }
                .menuStyle(.button)
                .buttonStyle(.quiet)
                .menuIndicator(.hidden)
                .fixedSize()
                .layoutPriority(1)
                .accessibilityLabel(Text("Assign \(label)…"))
                .axLeaf("Inspector.Menu.Assign")
            }
            .modifier(SpeakerRowInsets(beforePlay: playsFirstLine))
        } else {
            Menu { choices } label: {
                identity { EmptyView() }
                    .modifier(SpeakerRowInsets(beforePlay: playsFirstLine))
                    .contentShape(Rectangle())
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
            .inspectorRowHover(hovering)
            .onHover { hovering = $0 }
            .accessibilityLabel(Text(verbatim: spokenName))
            .axLeaf("Inspector.Menu.Person")
        }
    }

    /// The label, the person when the label doesn't already say it, and the count in words.
    private var spokenName: String {
        var parts = [label]
        if case .person(let name) = state { parts.append(name) }
        if voiceNamed != nil { parts.append(VoiceNameAnswers.spokenMark) }
        parts.append(SegmentCount.label(segmentCount))
        return parts.joined(separator: ", ")
    }

    /// The count stays at the trailing edge on every row, so `accessory` goes between the name and it.
    private func identity<Accessory: View>(@ViewBuilder accessory: () -> Accessory) -> some View {
        let photo = person.flatMap { model.peopleController.personPhotos[$0.id] }
        let tint = model.peopleController.speakerTint(for: label)
        return HStack(spacing: DS.Spacing.small) {
            PersonAvatar(name: person?.name ?? label, tint: tint, side: DS.Library.avatarSidebar, photo: photo)
                .overlay {
                    if photo != nil {
                        Circle().strokeBorder(tint.color, lineWidth: 1.5)
                    }
                }
            Text(verbatim: label)
                .font(DS.Font.body)
                .foregroundStyle(DS.Color.primaryText)
                .lineLimit(1)
            if case .person(let name) = state {
                Text(verbatim: name)
                    .font(DS.Font.secondary)
                    .foregroundStyle(DS.Color.secondaryText)
                    .lineLimit(1)
            }
            Spacer(minLength: DS.Spacing.small)
            accessory()
            Text(verbatim: AppFormat.integer(segmentCount))
                .font(DS.Font.secondaryDigits)
                .foregroundStyle(DS.Color.secondaryText)
                .help(Text(verbatim: SegmentCount.label(segmentCount)))
                .accessibilityLabel(Text(verbatim: SegmentCount.label(segmentCount)))
        }
    }

    @ViewBuilder
    private var choices: some View {
        if let voiceNamed {
            ForEach(VoiceNameAnswers.items(person: voiceNamed, model: model, leafPrefix: "Inspector.MenuItem")) { item in
                Button(action: item.perform) { item.title }
                    .axLeaf(item.leaf)
            }
            Divider()
        }
        let choices = model.peopleController.personMenuChoices(limit: 10)
        ForEach(choices.top) { candidate in
            Toggle(isOn: Binding(
                get: { person?.id == candidate.id },
                set: { _ in Task { await model.peopleController.assignSpeaker(label: label, to: candidate) } }
            )) {
                Text(verbatim: candidate.name)
            }
            .axLeaf("Inspector.MenuItem.AssignPerson.\(candidate.name)")
        }
        MorePeopleMenu(people: choices.more) { candidate in
            Task { await model.peopleController.assignSpeaker(label: label, to: candidate) }
        }
        Button("New Person…") {
            draftName = ""
            naming = true
        }
        .axLeaf("Inspector.MenuItem.NewPerson")
        if let person {
            Divider()
            Button("Unassign \(person.name)") { Task { await model.peopleController.unassignSpeaker(label: label) } }
                .axLeaf("Inspector.MenuItem.UnassignPerson")
            Button("Remove Speaker from All Segments") { Task { await model.peopleController.clearSpeaker(label: label) } }
                .axLeaf("Inspector.MenuItem.ClearSpeaker")
        }
        Divider()
        Button("Manage People…") { model.peopleController.showingPeopleSheet = true }
            .axLeaf("Inspector.MenuItem.ManagePeople")
    }
}

/// Plays a speaker's first line on the entry's own player, or stops it while it plays.
struct FirstLineButton: View {
    let label: String
    let line: TranscriptSegment
    var leaf = "Inspector.Button.PlayFirstLine"
    @Environment(AppModel.self) private var model

    var body: some View {
        let playback = model.playback
        let playing = playback.playingLine == line.id && playback.isPlaying
        Button {
            if playing { playback.stopLine() } else { playback.playLine(line) }
        } label: {
            Image(systemName: playing ? "stop.fill" : "play.fill")
                .font(DS.Font.caption)
                .foregroundStyle(DS.Color.secondaryText)
        }
        .buttonStyle(GlyphButtonStyle(side: 24))
        .help(playing ? Text("Stop") : Text("Play the first line of \(label)"))
        .accessibilityLabel(playing ? Text("Stop") : Text("Play the first line of \(label)"))
        .axLeaf(leaf)
    }
}

/// A speaker row's insets in its well; beside play the trailing one shrinks, since play's own frame already holds its glyph off the edge.
private struct SpeakerRowInsets: ViewModifier {
    let beforePlay: Bool

    func body(content: Content) -> some View {
        content
            .frame(minHeight: DS.Layout.inspectorRowHeight)
            .padding(.leading, DS.Spacing.regular)
            .padding(.trailing, beforePlay ? DS.Spacing.tight : DS.Spacing.regular)
    }
}
