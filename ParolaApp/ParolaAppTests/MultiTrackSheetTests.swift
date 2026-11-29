import AppKit
import Foundation
import SwiftUI
import Testing
@testable import Parola
import ParolaCore
import ParolaTestSupport

@MainActor
@Suite("Multi-track sheet", .serialized)
struct MultiTrackSheetTests {
    private func makeModel(_ label: String, speakers: [String]) -> AppModel {
        let model = AppModel(skipBootstrap: true, defaults: temporaryDefaults(), libraryURL: makeTempLibraryURL(label))
        model.conversationDraft = ConversationDraft(files: speakers.map { URL(fileURLWithPath: "/tmp/MultiTrackSheetTests/\($0).wav") })
        return model
    }

    /// At the height the sheet asks for, as a sheet window opens: a taller host would hand the list room it never gets.
    private func host(_ model: AppModel) -> HostedWindow {
        let sheet = MultiTrackSheet().environment(model)
        let height = NSHostingView(rootView: sheet).fittingSize.height
        return HostedWindow(sheet, width: 540, height: height)
    }

    private func elements(endingWith leaf: String, in hosted: HostedWindow) -> [HostedAccessibility.Element] {
        HostedAccessibility.elements(in: hosted.host).filter { $0.identifier?.hasSuffix(leaf) == true }
    }

    @Test("with two tracks of their own names Transcribe is on and no reason shows beside it")
    func validTracksCanStart() throws {
        let model = makeModel("multitrack-valid", speakers: ["Anna", "Marco"])
        let hosted = host(model)
        defer { hosted.close() }
        let transcribe = try #require(elements(endingWith: "MultiTrack.Button.Transcribe", in: hosted).first)
        #expect(transcribe.isEnabled)
        #expect(elements(endingWith: "MultiTrack.Text.Reason", in: hosted).isEmpty)
    }

    @Test("with two tracks of the same name Transcribe is off and the reason says why")
    func sameNameKeepsTranscribeOff() throws {
        let model = makeModel("multitrack-same", speakers: ["Anna", "Marco"])
        model.conversationDraft?.rows[1].speaker = "anna"
        let hosted = host(model)
        defer { hosted.close() }
        let transcribe = try #require(elements(endingWith: "MultiTrack.Button.Transcribe", in: hosted).first)
        #expect(!transcribe.isEnabled)
        let reason = try #require(elements(endingWith: "MultiTrack.Text.Reason", in: hosted).first)
        #expect(reason.words == ["Two tracks are named anna. Give each speaker a different name."])
    }

    @Test("eight tracks all show whole in the list, the last one too")
    func eightTracksShowWhole() throws {
        let speakers = ["host", "guest-one", "guest-two", "producer", "caller-a", "caller-b", "remote", "room"]
        let model = makeModel("multitrack-eight", speakers: speakers)
        let hosted = host(model)
        defer { hosted.close() }
        let list = try #require(elements(endingWith: "MultiTrack.List.Tracks", in: hosted).first)
        for position in 1...speakers.count {
            let field = try #require(elements(endingWith: "MultiTrack.Row.Field.Speaker.\(position)", in: hosted).first)
            let remove = try #require(elements(endingWith: "MultiTrack.Row.Button.Remove.\(position)", in: hosted).first)
            #expect(list.frame.contains(field.frame), "track \(position)'s name sits outside the list")
            #expect(list.frame.contains(remove.frame), "track \(position)'s remove button sits outside the list")
        }
    }

    @Test("the empty list's line has its own identifier, and only the list carries the list's")
    func emptyLineHasItsOwnIdentifier() throws {
        let model = makeModel("multitrack-empty", speakers: [])
        let hosted = host(model)
        defer { hosted.close() }
        let empty = elements(endingWith: "MultiTrack.Text.Empty", in: hosted)
        #expect(empty.count == 1)
        #expect(empty.first?.words == ["Add one file per speaker."])
        let lists = elements(endingWith: "MultiTrack.List.Tracks", in: hosted)
        #expect(lists.count == 1)
        #expect(lists.first?.words.contains("Add one file per speaker.") == false)
    }
}
