import Testing
@testable import KontrolPracticeCore

@Suite struct NoteNameTests {
    @Test func namesAndParses() {
        #expect(NoteName.name(60) == "C4")
        #expect(NoteName.name(36) == "C2")
        #expect(NoteName.name(97) == "C#7")
        #expect(NoteName.parse("C4") == 60)
        #expect(NoteName.parse("f#3") == 54)
        #expect(NoteName.parse("Bb2") == 46)
        #expect(NoteName.parse("C-1") == 0)
        #expect(NoteName.parse("72") == 72)
        #expect(NoteName.parse("H2") == nil)
        #expect(NoteName.parse("A9") == nil)
        for p in UInt8(0)...UInt8(127) { #expect(NoteName.parse(NoteName.name(p)) == p) }
    }
}
