import XCTest
@testable import RespiteCore

final class DiskGrowthTests: XCTestCase {
    private let gb: Int64 = 1_000_000_000
    private var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("disk-growth-\(UUID().uuidString)").resolvingSymlinksInPath()
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    private func snapshot(_ sizes: [String: Int64], used: Int64 = 0, skipped: [String] = [], roots: [String] = ["/h"]) -> DiskSnapshot {
        DiskSnapshot(date: Date(), usedBytes: used, roots: roots, folders: sizes.mapValues { $0 * gb }, skipped: skipped)
    }

    @discardableResult
    private func write(_ path: String, megabytes: Int) throws -> URL {
        let url = root.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(repeating: 7, count: megabytes * 1_000_000).write(to: url)
        return url
    }

    // MARK: Bandingkan

    func testPointsAtTheMostSpecificFolder() {
        let old = snapshot(["/h": 50, "/h/p": 20, "/h/p/app": 10, "/h/p/app/target": 5])
        let new = snapshot(["/h": 75, "/h/p": 45, "/h/p/app": 35, "/h/p/app/target": 30])
        let result = DiskGrowth.changes(from: old, to: new)
        XCTAssertEqual(result.grown, [FolderChange(path: "/h/p/app/target", deltaBytes: 25 * gb, currentBytes: 30 * gb)])
        XCTAssertTrue(result.shrunk.isEmpty)
    }

    func testReportsParentWhenChildrenDoNotExplainIt() {
        let old = snapshot(["/h": 10, "/h/Downloads": 1, "/h/Downloads/x": 1])
        let new = snapshot(["/h": 20, "/h/Downloads": 11, "/h/Downloads/x": 2])
        XCTAssertEqual(DiskGrowth.changes(from: old, to: new).grown.map(\.path), ["/h/Downloads"])
    }

    func testGrowthAndShrinkThatCancelOutAreBothReported() {
        let old = snapshot(["/h": 30, "/h/a": 10, "/h/b": 20])
        let new = snapshot(["/h": 30, "/h/a": 20, "/h/b": 10])
        let result = DiskGrowth.changes(from: old, to: new)
        XCTAssertEqual(result.grown.map(\.path), ["/h/a"])
        XCTAssertEqual(result.shrunk.map(\.path), ["/h/b"])
        XCTAssertEqual(result.shrunk.first?.deltaBytes, -10 * gb)
    }

    func testNewAndDeletedFolders() {
        let old = snapshot(["/h": 9, "/h/gone": 5])
        let new = snapshot(["/h": 11, "/h/new": 7])
        let result = DiskGrowth.changes(from: old, to: new)
        XCTAssertEqual(result.grown.map(\.path), ["/h/new"])
        XCTAssertEqual(result.shrunk.map(\.path), ["/h/gone"])
        XCTAssertEqual(result.shrunk.first?.currentBytes, 0)
    }

    /// Izin akses baru diberikan → folder yang tadinya dilewati "muncul".
    /// Itu bukan pertumbuhan, dan induknya juga tidak sebanding.
    func testNewlyReadableFolderIsNotGrowth() {
        let old = snapshot(["/h": 10, "/h/a": 5], skipped: ["/h/Library/Containers"])
        let new = snapshot(["/h": 70, "/h/a": 15, "/h/Library": 50, "/h/Library/Containers": 50, "/h/Library/Containers/x": 50])
        XCTAssertEqual(DiskGrowth.changes(from: old, to: new).grown.map(\.path), ["/h/a"])
    }

    func testLargestWorksWithoutBaseline() {
        let now = snapshot(["/h": 50, "/h/a": 30, "/h/b": 19], skipped: ["/h/c"])
        XCTAssertEqual(DiskGrowth.largest(in: now).map(\.path), ["/h/a", "/h/b"])
    }

    func testUnexplained() {
        let old = snapshot(["/h": 10], used: 100 * gb)
        let new = snapshot(["/h": 14], used: 110 * gb)
        XCTAssertEqual(DiskGrowth.unexplainedBytes(from: old, to: new), 6 * gb)
        XCTAssertEqual(DiskGrowth.unmeasuredBytes(in: new), 96 * gb)
        // Izin baru diberikan: 50 GB yang baru terbaca bukan perubahan.
        let locked = snapshot(["/h": 10], used: 100 * gb, skipped: ["/h/x"])
        let unlocked = snapshot(["/h": 60, "/h/x": 50], used: 100 * gb)
        XCTAssertEqual(DiskGrowth.unexplainedBytes(from: locked, to: unlocked), 0)
    }

    // MARK: Ukur

    func testMeasuresFoldersAndTreatsUnitsAsOne() throws {
        try write("proj/target/debug/deps/big.o", megabytes: 30)
        try write("small/file", megabytes: 1)
        let result = try XCTUnwrap(DiskGrowth.measure(roots: [root.path]))
        let target = try XCTUnwrap(result.folders[root.path + "/proj/target"])
        XCTAssertGreaterThanOrEqual(target, 30_000_000)
        XCTAssertLessThan(target, 31_000_000)
        XCTAssertNil(result.folders[root.path + "/proj/target/debug"], "isi target/ tidak dirinci")
        XCTAssertNil(result.folders[root.path + "/small"], "folder kecil tidak dicatat")
        XCTAssertGreaterThan(try XCTUnwrap(result.folders[root.path]), target)
        XCTAssertTrue(result.skipped.isEmpty)
    }

    func testHardLinksCountOnceAndSymlinksAreNotFollowed() throws {
        let file = try write("a/file", megabytes: 25)
        try FileManager.default.linkItem(at: file, to: root.appendingPathComponent("a/again"))
        try FileManager.default.createSymbolicLink(
            at: root.appendingPathComponent("loop"), withDestinationURL: root
        )
        let result = try XCTUnwrap(DiskGrowth.measure(roots: [root.path]))
        XCTAssertLessThan(try XCTUnwrap(result.folders[root.path]), 26_000_000)
    }

    func testExcludedAndUnreadableFoldersAreRecordedAsSkipped() throws {
        try write("secret/file", megabytes: 25)
        try write("locked/file", megabytes: 25)
        try write("ok/file", megabytes: 25)
        let locked = root.appendingPathComponent("locked").path
        chmod(locked, 0)
        defer { chmod(locked, 0o700) }
        let result = try XCTUnwrap(DiskGrowth.measure(roots: [root.path], excluding: [root.path + "/secret"]))
        XCTAssertEqual(Set(result.skipped), [locked, root.path + "/secret"])
        XCTAssertNil(result.folders[root.path + "/secret"])
        XCTAssertNotNil(result.folders[root.path + "/ok"])
        XCTAssertLessThan(try XCTUnwrap(result.folders[root.path]), 26_000_000)
    }

    func testCancel() throws {
        for i in 0..<600 {
            try FileManager.default.createDirectory(at: root.appendingPathComponent("d\(i)"), withIntermediateDirectories: true)
        }
        XCTAssertNil(DiskGrowth.measure(roots: [root.path], isCancelled: { true }))
    }

    // MARK: Peringatan

    func testLowSpaceWarning() {
        let now = Date()
        XCTAssertEqual(DiskGrowth.lowSpaceThreshold(totalBytes: 250 * gb), 15 * gb)
        XCTAssertEqual(DiskGrowth.lowSpaceThreshold(totalBytes: 1_000 * gb), 50 * gb)
        func warn(_ free: Int64, _ last: Date?) -> Bool {
            DiskGrowth.shouldWarn(availableBytes: free * gb, totalBytes: 250 * gb, lastWarning: last, now: now)
        }
        XCTAssertFalse(warn(20, nil))
        XCTAssertTrue(warn(10, nil))
        XCTAssertFalse(warn(10, now.addingTimeInterval(-3_600)))
        XCTAssertTrue(warn(10, now.addingTimeInterval(-90_000)))
        XCTAssertFalse(DiskGrowth.shouldWarn(availableBytes: 0, totalBytes: 0, lastWarning: nil))
    }

    // MARK: Simpan

    func testStoreRoundTripAndBaseline() throws {
        let store = DiskSnapshotStore(directory: root.appendingPathComponent("disk"))
        XCTAssertEqual(store.dates(), [])
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        for days in [0.0, 1, 6, 30] {
            let date = now.addingTimeInterval(-days * 86_400)
            try store.save(DiskSnapshot(date: date, usedBytes: 1, roots: ["/h"], folders: ["/h": 5], skipped: []), now: now)
        }
        XCTAssertEqual(store.dates().count, 4)
        XCTAssertEqual(store.load(now)?.folders, ["/h": 5])
        let week = DiskSnapshotStore.baseline(in: store.dates(), before: now, days: 7)
        XCTAssertEqual(week, now.addingTimeInterval(-6 * 86_400))
        XCTAssertNil(DiskSnapshotStore.baseline(in: [now], before: now, days: 7))
    }

    func testStoredDateMatchesFileDate() throws {
        let store = DiskSnapshotStore(directory: root.appendingPathComponent("disk"))
        let date = Date(timeIntervalSince1970: 1_800_000_000.75)
        try store.save(DiskSnapshot(date: date, usedBytes: 1, roots: [], folders: [:], skipped: []), now: date)
        let stored = try XCTUnwrap(store.dates().first)
        XCTAssertEqual(store.load(stored)?.date, stored)
    }

    func testRetention() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let dates = (0..<400).map { now.addingTimeInterval(-Double($0) * 43_200) } // 2× sehari, 200 hari
        let expired = Set(DiskSnapshotStore.expired(dates, now: now))
        let kept = dates.filter { !expired.contains($0) }
        XCTAssertTrue(kept.contains(now))
        XCTAssertLessThanOrEqual(kept.count, 28)
        XCTAssertGreaterThanOrEqual(kept.count, 22)
        XCTAssertLessThanOrEqual(now.timeIntervalSince(kept.min()!), 90 * 86_400)
        // Catatan tunggal yang sudah tua tetap disimpan.
        XCTAssertEqual(DiskSnapshotStore.expired([now.addingTimeInterval(-200 * 86_400)], now: now), [])
    }
}
