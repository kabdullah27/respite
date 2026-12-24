import XCTest
@testable import RespiteCore

final class SSDHealthTests: XCTestCase {
    private func log(_ edit: (inout [UInt8]) -> Void = { _ in }) -> [UInt8] {
        var bytes = [UInt8](repeating: 0, count: 512)
        put(311, at: 1, size: 2, in: &bytes) // 38 °C
        bytes[3] = 100
        bytes[4] = 99 // ambang cadangan SSD Apple
        bytes[5] = 1
        edit(&bytes)
        return bytes
    }

    private func put(_ value: UInt64, at offset: Int, size: Int = 8, in bytes: inout [UInt8]) {
        for i in 0..<size { bytes[offset + i] = UInt8(truncatingIfNeeded: value >> UInt64(i * 8)) }
    }

    private func drive(_ edit: (inout [UInt8]) -> Void = { _ in }) throws -> SSDHealth {
        try XCTUnwrap(SSDHealth(id: 1, model: "TEST", isInternal: true, log: log(edit)))
    }

    func testParsesEveryField() throws {
        let ssd = try drive {
            put(219_892_247, at: 32, in: &$0)
            put(78_812_803, at: 48, in: &$0)
            put(269, at: 112, in: &$0)
            put(1_412, at: 128, in: &$0)
            put(7, at: 144, in: &$0)
        }
        XCTAssertEqual(ssd.temperatureCelsius, 38)
        XCTAssertEqual(ssd.availableSparePercent, 100)
        XCTAssertEqual(ssd.lifeLeftPercent, 99)
        XCTAssertEqual(ssd.bytesRead, 219_892_247 * 512_000)
        XCTAssertEqual(ssd.bytesWritten, 78_812_803 * 512_000)
        XCTAssertEqual(ssd.powerCycles, 269)
        XCTAssertEqual(ssd.powerOnHours, 1_412)
        XCTAssertEqual(ssd.unsafeShutdowns, 7)
        XCTAssertEqual(ssd.mediaErrors, 0)
        XCTAssertEqual(ssd.condition, .healthy)
    }

    func testRejectsShortOrEmptyLog() {
        XCTAssertNil(SSDHealth(id: 1, model: "T", isInternal: true, log: [1, 2, 3]))
        XCTAssertNil(SSDHealth(id: 1, model: "T", isInternal: true, log: [UInt8](repeating: 0, count: 512)))
    }

    func testCountersSaturateInsteadOfOverflowing() throws {
        let ssd = try drive {
            put(.max, at: 32, in: &$0)
            put(1, at: 56, in: &$0) // separuh atas counter 128-bit
        }
        XCTAssertEqual(ssd.bytesRead, .max)
        XCTAssertEqual(ssd.bytesWritten, .max)
    }

    func testMissingTemperatureIsNil() throws {
        XCTAssertNil(try drive { $0[1] = 0; $0[2] = 0 }.temperatureCelsius)
    }

    func testConditions() throws {
        XCTAssertEqual(try drive { $0[5] = 79 }.condition, .healthy)
        XCTAssertEqual(try drive { $0[5] = 80 }.condition, .aging)
        XCTAssertEqual(try drive { $0[5] = 100 }.condition, .attention)
        XCTAssertEqual(try drive { $0[160] = 1 }.condition, .attention)
        XCTAssertEqual(try drive { $0[0] = 0b10 }.condition, .attention)
        for bit in [0, 2, 3, 4] {
            XCTAssertEqual(try drive { $0[0] = 1 << UInt8(bit) }.condition, .failing, "bit \(bit)")
        }
    }

    func testLifeLeftNeverNegative() throws {
        XCTAssertEqual(try drive { $0[5] = 130 }.lifeLeftPercent, 0)
    }

    func testMinimumYearsLeft() throws {
        let now = Date()
        func ago(_ days: Double) -> Date { now.addingTimeInterval(-days * 86_400) }

        // 49% → dihitung 50%: sisa sama dengan yang sudah berjalan.
        let half = try drive { $0[5] = 49 }
        XCTAssertEqual(try XCTUnwrap(half.minimumYearsLeft(usedSince: ago(730.5), now: now)), 2, accuracy: 0.001)
        // Pemakaian ringan → dibatasi 10 tahun.
        XCTAssertEqual(try drive().minimumYearsLeft(usedSince: ago(518), now: now), 10)
        // Data belum cukup / umur rancangan habis / tanggal di masa depan.
        XCTAssertNil(half.minimumYearsLeft(usedSince: ago(10), now: now))
        XCTAssertNil(half.minimumYearsLeft(usedSince: ago(-5), now: now))
        XCTAssertNil(try drive { $0[5] = 100 }.minimumYearsLeft(usedSince: ago(700), now: now))
    }

    func testAverageWrites() throws {
        let now = Date()
        let ssd = try drive { put(1_000, at: 48, in: &$0) }
        XCTAssertEqual(ssd.averageBytesWrittenPerDay(since: now.addingTimeInterval(-100 * 86_400), now: now), 5_120_000)
        XCTAssertNil(ssd.averageBytesWrittenPerDay(since: now, now: now))
    }

    /// Hardware asli: tidak boleh crash; kalau ada SSD, nilainya masuk akal.
    func testReadAllOnThisMac() {
        for ssd in SSDHealth.readAll() {
            print("SSD:", ssd, ssd.condition)
            XCTAssertFalse(ssd.model.isEmpty)
            XCTAssertLessThanOrEqual(ssd.availableSparePercent, 100)
        }
    }
}
