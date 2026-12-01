import Foundation
import Testing
@testable import ParolaCore

@Suite("Microphone order")
struct MicrophoneOrderTests {
    private static let builtIn = AudioInputDevice(uid: "built-in", name: "MacBook Pro Microphone", isDefault: true)
    private static let usb = AudioInputDevice(uid: "usb", name: "Shure MV7", isDefault: false)
    private static let headset = AudioInputDevice(uid: "headset", name: "AirPods", isDefault: false)

    struct Case: CustomTestStringConvertible, Sendable {
        let label: String
        let order: [String]
        let connected: [AudioInputDevice]
        let choice: String?
        let device: String?
        var testDescription: String { label }
    }

    static let cases: [Case] = [
        Case(label: "no order takes the system default", order: [], connected: [builtIn, usb], choice: nil, device: "built-in"),
        Case(label: "a connected first choice", order: ["usb"], connected: [builtIn, usb], choice: "usb", device: "usb"),
        Case(label: "the order wins over the default", order: ["usb", "built-in"], connected: [builtIn, usb], choice: "usb", device: "usb"),
        Case(label: "a missing first choice falls to the next", order: ["gone", "usb"], connected: [builtIn, usb], choice: "usb", device: "usb"),
        Case(label: "an unplugged first choice falls to the next", order: ["usb", "headset"], connected: [builtIn, headset], choice: "headset", device: "headset"),
        Case(label: "none connected takes the system default", order: ["gone", "usb"], connected: [builtIn], choice: nil, device: "built-in"),
        Case(label: "no inputs at all", order: ["usb"], connected: [], choice: nil, device: nil),
    ]

    @Test("the first connected microphone in the order, else the system default", arguments: cases)
    func picks(_ row: Case) {
        #expect(MicrophoneOrder.choice(order: row.order, connected: row.connected) == row.choice)
        #expect(MicrophoneOrder.device(order: row.order, connected: row.connected)?.uid == row.device)
    }

    @Test("a remembered microphone keeps its name through a save")
    func remembersName() throws {
        let saved = [PreferredMicrophone(uid: "usb", name: "Shure MV7")]
        let data = try JSONEncoder().encode(saved)
        #expect(try JSONDecoder().decode([PreferredMicrophone].self, from: data) == saved)
    }
}
