import AppKit
import CoreGraphics
import Foundation
import ImageIO
import SwiftUI
import Testing
import UniformTypeIdentifiers
@testable import Parola
import ParolaCore
import ParolaTestSupport

@MainActor
@Suite("A person's photo in the app", .serialized)
struct PersonPhotoViewTests {
    private static func pictureFile() throws -> URL {
        let space = try #require(CGColorSpace(name: CGColorSpace.sRGB))
        let context = try #require(CGContext(
            data: nil, width: 120, height: 80, bitsPerComponent: 8, bytesPerRow: 0, space: space,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        context.setFillColor(red: 0.2, green: 0.5, blue: 0.8, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 120, height: 80))
        let image = try #require(context.makeImage())
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("parola-photo-\(UUID().uuidString).png")
        let destination = try #require(CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, nil)
        #expect(CGImageDestinationFinalize(destination))
        return url
    }

    private func makeModel(_ label: String, picker: TestFilePicker = TestFilePicker()) -> AppModel {
        AppModel(skipBootstrap: true, defaults: temporaryDefaults(), filePicker: picker, libraryURL: makeTempLibraryURL("photo-\(label)"))
    }

    private func titles(_ menu: NSMenu) -> [String] {
        menu.items.map { $0.isSeparatorItem ? "|" : $0.title }
    }

    @Test("Choose Photo… takes a picture from a file into the library's folder; Remove Photo is offered once there is one")
    func chooseAndRemove() async throws {
        let picker = TestFilePicker()
        let model = makeModel("choose", picker: picker)
        await model.peopleController.addPerson(named: "Ada")
        let ada = try #require(model.peopleController.person(named: "Ada"))
        let menu = NSHostingMenu(rootView: PersonPhotoMenuItems(person: ada).environment(model))
        menu.update()
        #expect(titles(menu) == ["Choose Photo…"])

        await picker.queueInputResponse([try Self.pictureFile()])
        menu.performActionForItem(at: 0)
        #expect(await waitUntil { model.peopleController.personPhotos[ada.id] != nil })
        let file = model.library.libraryURL.appendingPathComponent("People Photos/\(ada.id.uuidString).png")
        #expect(FileManager.default.fileExists(atPath: file.path))
        let photo = model.peopleController.personPhotos[ada.id]
        #expect(photo?.size == NSSize(width: PersonPhoto.side, height: PersonPhoto.side))

        menu.update()
        #expect(titles(menu) == ["Choose Photo…", "Remove Photo"])
        menu.performActionForItem(at: 1)
        #expect(await waitUntil { model.peopleController.personPhotos[ada.id] == nil })
        #expect(!FileManager.default.fileExists(atPath: file.path))
    }

    @Test("a dropped picture becomes the photo; a dropped file that isn't one is turned down")
    func dropTakesOnlyPictures() async throws {
        let model = makeModel("drop")
        await model.peopleController.addPerson(named: "Ada")
        let ada = try #require(model.peopleController.person(named: "Ada"))
        let text = FileManager.default.temporaryDirectory.appendingPathComponent("parola-photo-\(UUID().uuidString).txt")
        try Data("hello".utf8).write(to: text)

        #expect(!model.peopleController.dropPersonPhoto([text], for: ada.id))
        #expect(model.peopleController.dropPersonPhoto([text, try Self.pictureFile()], for: ada.id))
        #expect(await waitUntil { model.peopleController.personPhotos[ada.id] != nil })
    }

    @Test("the photo goes with a deleted person and comes back with the undo; a merge moves it to the kept person")
    func photoFollowsThePerson() async throws {
        let model = makeModel("follow")
        await model.peopleController.addPerson(named: "Ada")
        await model.peopleController.addPerson(named: "Grace")
        let ada = try #require(model.peopleController.person(named: "Ada"))
        let grace = try #require(model.peopleController.person(named: "Grace"))
        await model.peopleController.setPersonPhoto(from: try Self.pictureFile(), for: ada.id)
        let undo = UndoManager()
        undo.groupsByEvent = false
        model.undoManager = undo

        await model.peopleController.deletePerson(ada.id)
        #expect(model.peopleController.personPhotos[ada.id] == nil)
        undo.undo()
        await model.peopleController.personRenameTask?.value
        #expect(model.peopleController.personPhotos[ada.id] != nil)

        await model.peopleController.mergePerson(ada.id, into: grace.id)
        #expect(model.peopleController.personPhotos[ada.id] == nil)
        #expect(model.peopleController.personPhotos[grace.id] != nil)
    }

    @Test("the People list, the sidebar, a person's page and the transcript's People list draw the photo in place of the mark")
    func photoTakesTheMarksPlace() throws {
        let path = #filePath.replacingOccurrences(of: "ParolaAppTests/PersonPhotoViewTests.swift", with: "ParolaApp/")
        for file in ["Views/People/ManagePeopleSheet", "Views/People/PeopleSidebarSection", "Views/Library/LibraryPageHeader"] {
            let source = try String(contentsOfFile: path + file + ".swift", encoding: .utf8)
            #expect(source.contains("photo: "), "\(file)")
        }
        let people = try String(contentsOfFile: path + "Views/Transcript/OverviewPeople.swift", encoding: .utf8)
        #expect(people.contains("personPhotos["))
    }
}
