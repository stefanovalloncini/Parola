import Foundation
import Testing
@testable import Parola

@Suite("Bridge line reader")
struct BridgeLineReaderTests {

    private func line(_ text: String) -> Data { Data(text.utf8) }

    private func overflows(_ reader: inout BridgeLineReader) -> Bool {
        do {
            _ = try reader.nextLine()
            return false
        } catch is BridgeLineReader.LineTooLong {
            return true
        } catch {
            return false
        }
    }

    @Test("a line split across chunks comes back whole, with the lines around it and no empty ones")
    func splitLine() throws {
        var reader = BridgeLineReader()

        reader.append(line("{\"a\":1}\n{\"b\""))
        #expect(try reader.nextLine() == line("{\"a\":1}"))
        #expect(try reader.nextLine() == nil)

        reader.append(line(":2"))
        #expect(try reader.nextLine() == nil)

        reader.append(line("}\n\n\n{\"c\":3}\n"))
        #expect(try reader.nextLine() == line("{\"b\":2}"))
        #expect(try reader.nextLine() == line("{\"c\":3}"))
        #expect(try reader.nextLine() == nil)
    }

    @Test("a line past the limit throws, finished or not, and one at the limit does not")
    func capIsEnforced() throws {
        var unfinished = BridgeLineReader(limit: 8)
        unfinished.append(line("12345678"))
        #expect(try unfinished.nextLine() == nil)
        unfinished.append(line("9"))
        #expect(overflows(&unfinished))

        var finished = BridgeLineReader(limit: 8)
        finished.append(line("123456789\n"))
        #expect(overflows(&finished))

        var exact = BridgeLineReader(limit: 8)
        exact.append(line("12345678\nok\n"))
        #expect(try exact.nextLine() == line("12345678"))
        #expect(try exact.nextLine() == line("ok"))
    }
}
