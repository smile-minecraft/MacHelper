import Testing
@testable import SMCKit

@Suite struct FourCCTests {
    @Test func roundTrip() {
        #expect(FourCC("F0Ac").description == "F0Ac")
        #expect(FourCC("flt").description == "flt ")
        #expect(FourCC("#KEY").rawValue == 0x234B_4559)
    }
}

@Suite struct SMCCodecTests {
    @Test func floatLittleEndian() throws {
        let bytes = try #require(SMCCodec.encode(1234.5, type: "flt ", size: 4))
        #expect(bytes == [0x00, 0x50, 0x9A, 0x44])
        #expect(SMCCodec.decode(type: "flt ", bytes: bytes) == 1234.5)
    }

    @Test func fpe2() throws {
        // 2000 rpm in fpe2 = 2000 * 4 = 0x1F40
        #expect(SMCCodec.decode(type: "fpe2", bytes: [0x1F, 0x40]) == 2000)
        #expect(SMCCodec.encode(2000, type: "fpe2", size: 2) == [0x1F, 0x40])
    }

    @Test func sp78Signed() {
        #expect(SMCCodec.decode(type: "sp78", bytes: [0x2A, 0x80]) == 42.5)
        #expect(SMCCodec.decode(type: "sp78", bytes: [0xFF, 0x00]) == -1)
    }

    @Test func integers() {
        #expect(SMCCodec.decode(type: "ui8 ", bytes: [3]) == 3)
        #expect(SMCCodec.decode(type: "ui32", bytes: [0, 0, 0x05, 0x39]) == 1337)
        #expect(SMCCodec.decode(type: "si16", bytes: [0xFF, 0xFE]) == -2)
        #expect(SMCCodec.encode(1, type: "ui8 ", size: 1) == [1])
        #expect(SMCCodec.encode(256, type: "ui8 ", size: 1) == nil)
        #expect(SMCCodec.encode(-1, type: "ui8 ", size: 1) == nil)
        #expect(SMCCodec.encode(-2, type: "si16", size: 2) == [0xFF, 0xFE])
    }

    @Test func unknownTypeIsNil() {
        #expect(SMCCodec.decode(type: "ch8*", bytes: [0x41]) == nil)
        #expect(SMCCodec.encode(1, type: "{fds", size: 16) == nil)
    }
}

@Suite struct ChipTests {
    @Test func parse() {
        #expect(ChipFamily.parse(brand: "Apple M4") == .apple(generation: 4, variant: nil))
        #expect(ChipFamily.parse(brand: "Apple M3 Max") == .apple(generation: 3, variant: "Max"))
        #expect(ChipFamily.parse(brand: "Intel(R) Core(TM) i9-9880H CPU @ 2.30GHz") == .intel)
    }
}

@Suite struct SMCSafetyBoundsTests {
    @Test func encodeRejectsZeroAndNegativeSize() {
        #expect(SMCCodec.encode(1, type: "si16", size: 0) == nil)
        #expect(SMCCodec.encode(1, type: "si8 ", size: 0) == nil)
        #expect(SMCCodec.encode(1, type: "ui8 ", size: 0) == nil)
        #expect(SMCCodec.encode(1, type: "flt ", size: 0) == nil)
        #expect(SMCCodec.encode(1, type: "flag", size: 0) == nil)
        #expect(SMCCodec.encode(-1, type: "si16", size: -1) == nil)
        #expect(SMCCodec.encode(1, type: "si16", size: -8) == nil)
    }

    @Test func validatedDataSizeRejectsOutOfRange() {
        #expect(throws: SMCError.self) { try validatedDataSize(key: "F0Tg", declaredSize: 0) }
        #expect(throws: SMCError.self) { try validatedDataSize(key: "F0Tg", declaredSize: -1) }
        #expect(throws: SMCError.self) { try validatedDataSize(key: "F0Tg", declaredSize: 33) }
        #expect(throws: SMCError.self) { try validatedDataSize(key: "F0Tg", declaredSize: 64) }
        #expect(throws: SMCError.self) { try validatedDataSize(key: "F0Tg", declaredSize: 4, providedSize: 3) }
        #expect(throws: SMCError.self) { try validatedDataSize(key: "F0Tg", declaredSize: 4, providedSize: 5) }
        #expect(try! validatedDataSize(key: "F0Tg", declaredSize: 1) == 1)
        #expect(try! validatedDataSize(key: "F0Tg", declaredSize: 32) == 32)
        #expect(try! validatedDataSize(key: "F0Tg", declaredSize: 32, providedSize: 32) == 32)
    }

    @Test func intValueRejectsNonFiniteAndOutOfRange() {
        #expect(intValue(.nan) == nil)
        #expect(intValue(.infinity) == nil)
        #expect(intValue(-.infinity) == nil)
        #expect(intValue(1e30) == nil)
        #expect(intValue(-1e30) == nil)
        #expect(intValue(0) == 0)
        #expect(intValue(42) == 42)
        #expect(intValue(-7) == -7)
        #expect(intValue(3.9) == 3)
        #expect(intValue(-3.9) == -3)
        #expect(intValue(5, in: 0...16) == 5)
        #expect(intValue(17, in: 0...16) == nil)
        #expect(intValue(-1, in: 0...16) == nil)
    }

    @Test func clampedFanCountClampsToZeroThroughSixteen() {
        #expect(clampedFanCount(0) == 0)
        #expect(clampedFanCount(2) == 2)
        #expect(clampedFanCount(16) == 16)
        #expect(clampedFanCount(17) == 16)
        #expect(clampedFanCount(1000) == 16)
        #expect(clampedFanCount(-1) == 0)
        #expect(clampedFanCount(-100) == 0)
        #expect(clampedFanCount(.nan) == nil)
        #expect(clampedFanCount(.infinity) == nil)
        #expect(clampedFanCount(1e30) == nil)
    }

    @Test func fanLimitValidationRejectsUnreadableAndInvalid() {
        #expect(FanDriver.isValidFanLimits(minRPM: 1000, maxRPM: 5000))
        #expect(FanDriver.isValidFanLimits(minRPM: 1000, maxRPM: 1000))
        #expect(!FanDriver.isValidFanLimits(minRPM: 0, maxRPM: 0))
        #expect(!FanDriver.isValidFanLimits(minRPM: 0, maxRPM: 5000))
        #expect(!FanDriver.isValidFanLimits(minRPM: 2000, maxRPM: 1000))
        #expect(!FanDriver.isValidFanLimits(minRPM: .nan, maxRPM: 5000))
        #expect(!FanDriver.isValidFanLimits(minRPM: 1000, maxRPM: .nan))
        #expect(!FanDriver.isValidFanLimits(minRPM: 1000, maxRPM: .infinity))
        #expect(!FanDriver.isValidFanLimits(minRPM: -.infinity, maxRPM: 5000))
        #expect(!FanDriver.isValidFanLimits(minRPM: -100, maxRPM: 5000))
    }

    @Test func validatedTargetFailsClosedOnBadLimits() {
        let good = FanReading(id: 0, actualRPM: 2000, targetRPM: 2000, minRPM: 1000, maxRPM: 5000, mode: .automatic)
        #expect(try! FanDriver.validatedTarget(fan: 0, rpm: 2500, reading: good) == 2500)
        #expect(try! FanDriver.validatedTarget(fan: 0, rpm: 0, reading: good) == 1000)
        #expect(try! FanDriver.validatedTarget(fan: 0, rpm: 99999, reading: good) == 5000)
        let zeroLimits = FanReading(id: 0, actualRPM: 0, targetRPM: 0, minRPM: 0, maxRPM: 0, mode: .automatic)
        #expect(throws: SMCError.self) { try FanDriver.validatedTarget(fan: 0, rpm: 2000, reading: zeroLimits) }
        let inverted = FanReading(id: 1, actualRPM: 0, targetRPM: 0, minRPM: 3000, maxRPM: 1000, mode: .automatic)
        #expect(throws: SMCError.self) { try FanDriver.validatedTarget(fan: 1, rpm: 2000, reading: inverted) }
        let nanLimits = FanReading(id: 0, actualRPM: 0, targetRPM: 0, minRPM: .nan, maxRPM: 5000, mode: .automatic)
        #expect(throws: SMCError.self) { try FanDriver.validatedTarget(fan: 0, rpm: 2000, reading: nanLimits) }
        #expect(throws: SMCError.self) { try FanDriver.validatedTarget(fan: 0, rpm: .nan, reading: good) }
        #expect(throws: SMCError.self) { try FanDriver.validatedTarget(fan: 0, rpm: .infinity, reading: good) }
    }

    @Test func clampIsDefensiveWhenLoExceedsHi() {
        #expect(clamp(1500.0, 1000.0, 5000.0) == 1500.0)
        #expect(clamp(0.0, 1000.0, 5000.0) == 1000.0)
        #expect(clamp(9999.0, 1000.0, 5000.0) == 5000.0)
        #expect(clamp(2000.0, 3000.0, 1000.0) == 2000.0)
        #expect(clamp(500.0, 3000.0, 1000.0) == 500.0)
    }
}
