import CoreGraphics
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import ParolaCore

@Suite("A person's photo")
struct PersonPhotoTests {
    /// A wide picture, red on the left half and blue on the right, as PNG.
    private static func picture(width: Int, height: Int) throws -> Data {
        let space = try #require(CGColorSpace(name: CGColorSpace.sRGB))
        let context = try #require(CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: space,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        context.setFillColor(red: 1, green: 0, blue: 0, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: width / 2, height: height))
        context.setFillColor(red: 0, green: 0, blue: 1, alpha: 1)
        context.fill(CGRect(x: width / 2, y: 0, width: width - width / 2, height: height))
        let image = try #require(context.makeImage())
        let data = NSMutableData()
        let destination = try #require(CGImageDestinationCreateWithData(data as CFMutableData, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, nil)
        #expect(CGImageDestinationFinalize(destination))
        return data as Data
    }

    private static func image(_ data: Data) throws -> CGImage {
        let source = try #require(CGImageSourceCreateWithData(data as CFData, nil))
        return try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
    }

    /// The red and blue of one pixel, 0…255.
    private static func redAndBlue(_ image: CGImage, x: Int, y: Int) throws -> (red: Int, blue: Int) {
        let space = try #require(CGColorSpace(name: CGColorSpace.sRGB))
        var pixel = [UInt8](repeating: 0, count: 4)
        let context = try #require(CGContext(
            data: &pixel, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4, space: space,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        context.draw(image, in: CGRect(x: -x, y: -(image.height - 1 - y), width: image.width, height: image.height))
        return (Int(pixel[0]), Int(pixel[2]))
    }

    @Test("a picture is cut to its middle square and scaled to the photo size, a small one too")
    func middleSquare() throws {
        let stored = try #require(PersonPhoto.square(from: try Self.picture(width: 1200, height: 600)))
        let image = try Self.image(stored)
        #expect(image.width == PersonPhoto.side && image.height == PersonPhoto.side)
        let left = try Self.redAndBlue(image, x: PersonPhoto.side / 4, y: PersonPhoto.side / 2)
        let right = try Self.redAndBlue(image, x: PersonPhoto.side * 3 / 4, y: PersonPhoto.side / 2)
        #expect(left.red > 200 && left.blue < 50)
        #expect(right.blue > 200 && right.red < 50)

        let small = try Self.image(try #require(PersonPhoto.square(from: try Self.picture(width: 60, height: 40))))
        #expect(small.width == PersonPhoto.side && small.height == PersonPhoto.side)
        #expect(PersonPhoto.square(from: Data("not a picture".utf8)) == nil)
    }

    private func makeStore() -> (PeopleStore, URL) {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("parola-photos-\(UUID().uuidString)", isDirectory: true)
        let url = folder.appendingPathComponent("People.json")
        return (PeopleStore(storageURL: url), folder)
    }

    @Test("a photo is kept beside the people file, goes with its person, and comes back with an undone delete")
    func storedBesideThePeople() async throws {
        let (store, folder) = makeStore()
        let ada = await store.recordUsage(name: "Ada")
        let stored = try #require(await store.setPhoto(try Self.picture(width: 300, height: 300), for: ada.id))

        let file = folder.appendingPathComponent("People Photos/\(ada.id.uuidString).png")
        #expect(FileManager.default.fileExists(atPath: file.path))
        #expect(await store.photos() == [ada.id: stored])
        #expect(await store.setPhoto(try Self.picture(width: 10, height: 10), for: UUID()) == nil)

        let before = try #require(await store.people.first)
        _ = await store.delete(ada.id)
        #expect(!FileManager.default.fileExists(atPath: file.path))
        #expect(await store.restore(before, at: 0, photo: stored))
        #expect(await store.photo(for: ada.id) == stored)

        await store.removePhoto(for: ada.id)
        #expect(await store.photos().isEmpty)
    }

    @Test("a merge moves the photo to the kept person, whose own photo wins")
    func mergeMovesThePhoto() async throws {
        let (store, _) = makeStore()
        let ada = await store.recordUsage(name: "Ada")
        let grace = await store.recordUsage(name: "Grace")
        let linus = await store.recordUsage(name: "Linus")
        let adas = try #require(await store.setPhoto(try Self.picture(width: 300, height: 300), for: ada.id))
        let graces = try #require(await store.setPhoto(try Self.picture(width: 400, height: 300), for: grace.id))
        let linuses = try #require(await store.setPhoto(try Self.picture(width: 300, height: 500), for: linus.id))

        _ = await store.merge(ada.id, into: grace.id)
        #expect(await store.photos() == [grace.id: graces, linus.id: linuses])

        let bob = await store.recordUsage(name: "Bob")
        _ = await store.setPhoto(adas, for: bob.id)
        let bobs = try #require(await store.photo(for: bob.id))
        await store.removePhoto(for: grace.id)
        _ = await store.merge(bob.id, into: grace.id)
        #expect(await store.photo(for: grace.id) == bobs)
        #expect(await store.photo(for: bob.id) == nil)

        _ = await store.rename(linus.id, to: "Grace")
        #expect(await store.photo(for: grace.id) == bobs)
        #expect(await store.photo(for: linus.id) == nil)
    }
}
