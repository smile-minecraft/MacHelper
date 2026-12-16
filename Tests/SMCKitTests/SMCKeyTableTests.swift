import Testing
@testable import SMCKit

/// Reading the SMC key table walks every index. An index the SMC rejects used to throw out of
/// the whole walk, so a single transient rejection came back as an empty table — which is how
/// temperature key discovery froze on an empty result. The walk now skips what it cannot read.
@Suite struct SMCKeyTableTests {
    @Test func aRejectedIndexIsSkippedInsteadOfFailingTheWalk() {
        let readable: [FourCC] = ["TC0P", "Tg0G", "F0Ac"]
        let table = SMC.keyTable(count: 4) { index in
            if index == 2 { throw SMCError.keyNotFound(FourCC("TB0T")) }
            return readable[index < 2 ? index : index - 1]
        }
        let expected: [FourCC] = ["TC0P", "Tg0G", "F0Ac"]
        #expect(table == expected, "every readable index is kept, the rejected one is skipped")
    }

    @Test func anEmptyTableHasNoKeys() {
        #expect(SMC.keyTable(count: 0) { _ in FourCC("TC0P") }.isEmpty)
    }

    @Test func aWalkWhereEveryIndexFailsHasNoKeys() {
        #expect(SMC.keyTable(count: 3) { _ in throw SMCError.keyNotFound(FourCC("TC0P")) }.isEmpty)
    }

    @Test func aNegativeCountHasNoKeys() {
        #expect(SMC.keyTable(count: -1) { _ in FourCC("TC0P") }.isEmpty)
    }
}
