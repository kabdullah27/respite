import XCTest
import Darwin
@testable import RespiteCore

final class RustBuildCacheTests: XCTestCase {
    private var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("respite-rust-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    @discardableResult
    private func file(_ relative: String, bytes: Int = 4096, hoursAgo: Double = 0) throws -> URL {
        let url = root.appendingPathComponent(relative)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(repeating: 7, count: bytes).write(to: url)
        let date = Date().addingTimeInterval(-hoursAgo * 3600)
        // Folder induk (fingerprint/incremental) ikut tanggal file-nya,
        // seperti yang terjadi saat Cargo menulis build.
        for path in [url, url.deletingLastPathComponent(), url.deletingLastPathComponent().deletingLastPathComponent()] {
            try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: path.path)
        }
        return url
    }

    /// Project "app": target/debug dengan serde dua varian (lama + baru),
    /// tokio satu varian lama (unik → harus dibiarkan), dan incremental.
    private func makeProject() throws -> URL {
        try file("app/Cargo.toml")
        try file("app/target/CACHEDIR.TAG")
        try file("app/target/debug/.cargo-lock", bytes: 0)
        // serde: varian lama (3 hari) + varian baru (sekarang).
        try file("app/target/debug/deps/libserde-aaaaaaaaaaaaaaaa.rlib", hoursAgo: 72)
        try file("app/target/debug/deps/serde-aaaaaaaaaaaaaaaa.d", hoursAgo: 72)
        try file("app/target/debug/deps/libserde-bbbbbbbbbbbbbbbb.rlib")
        try file("app/target/debug/.fingerprint/serde-aaaaaaaaaaaaaaaa/lib-serde", hoursAgo: 72)
        try file("app/target/debug/.fingerprint/serde-bbbbbbbbbbbbbbbb/lib-serde")
        // tokio: cuma satu varian, sudah tua — masih dipakai, jangan disentuh.
        try file("app/target/debug/deps/libtokio-cccccccccccccccc.rlib", hoursAgo: 200)
        // serde varian sedikit lebih tua tapi masih di sesi build terakhir (< 24 jam).
        try file("app/target/debug/deps/libserde-dddddddddddddddd.rlib", hoursAgo: 5)
        // incremental: dua folder untuk crate "app" (lama & baru).
        try file("app/target/debug/incremental/app-0abcdefghij12/s-old/dep-graph.bin", hoursAgo: 96)
        try file("app/target/debug/incremental/app-1zyxwvutsrq34/s-new/dep-graph.bin")
        // File top-level tanpa hash diabaikan.
        try file("app/target/debug/app", hoursAgo: 72)
        return root.appendingPathComponent("app/target")
    }

    func testMenemukanTargetCargo() throws {
        let target = try makeProject()
        // Folder "target" tanpa Cargo.toml / penanda Cargo bukan target Rust.
        try file("web/target/index.html")
        try file("other/Cargo.toml")
        let found = RustBuildCache.findTargets(under: root)
        XCTAssertEqual(found.map(\.standardizedFileURL), [target.standardizedFileURL])
    }

    func testHanyaVarianLamaYangSudahDigantikan() throws {
        let target = try makeProject()
        let analysis = RustBuildCache.analyze(target)
        let names = Set(analysis.staleItems.map(\.lastPathComponent))
        XCTAssertEqual(names, [
            "libserde-aaaaaaaaaaaaaaaa.rlib",
            "serde-aaaaaaaaaaaaaaaa.d",
            "serde-aaaaaaaaaaaaaaaa",          // .fingerprint
            "app-0abcdefghij12",               // incremental lama
        ])
        XCTAssertFalse(names.contains("libtokio-cccccccccccccccc.rlib"), "varian unik tetap dipakai")
        XCTAssertFalse(names.contains("libserde-dddddddddddddddd.rlib"), "masih di sesi build terakhir")
        XCTAssertGreaterThan(analysis.staleBytes, 0)
        XCTAssertFalse(analysis.isInactive)
    }

    func testStageMemindahkanKeSatuFolderDiDalamTarget() throws {
        let target = try makeProject()
        let analysis = RustBuildCache.analyze(target)
        let staging = try RustBuildCache.stage(analysis.staleItems, in: target)

        XCTAssertTrue(staging.path.hasPrefix(target.path + "/respite-old-builds-"))
        for item in analysis.staleItems {
            XCTAssertFalse(FileManager.default.fileExists(atPath: item.path))
        }
        XCTAssertTrue(FileManager.default.fileExists(
            atPath: staging.appendingPathComponent("debug/deps/libserde-aaaaaaaaaaaaaaaa.rlib").path
        ))
        // Build terbaru utuh.
        XCTAssertTrue(FileManager.default.fileExists(
            atPath: target.appendingPathComponent("debug/deps/libserde-bbbbbbbbbbbbbbbb.rlib").path
        ))
    }

    func testStageDitolakSaatCargoBerjalan() throws {
        let target = try makeProject()
        let analysis = RustBuildCache.analyze(target)
        let lock = target.appendingPathComponent("debug/.cargo-lock").path
        let fd = open(lock, O_RDONLY)
        XCTAssertGreaterThanOrEqual(fd, 0)
        defer { close(fd) }
        XCTAssertEqual(flock(fd, LOCK_EX | LOCK_NB), 0)

        XCTAssertThrowsError(try RustBuildCache.stage(analysis.staleItems, in: target)) { error in
            XCTAssertEqual(error as? RustBuildCache.StageError, .cargoRunning)
        }
        XCTAssertTrue(FileManager.default.fileExists(atPath: analysis.staleItems[0].path), "tidak ada yang dipindah")
    }

    func testStageTidakPernahKeluarDariTarget() throws {
        let target = try makeProject()
        let outside = try file("penting.txt")
        XCTAssertThrowsError(try RustBuildCache.stage([outside], in: target))
        XCTAssertTrue(FileManager.default.fileExists(atPath: outside.path))
    }

    func testRekomendasiAktifVsTidakAktif() {
        let url = URL(fileURLWithPath: "/tmp/proj/target")
        let stale = [url.appendingPathComponent("debug/deps/libx-aaaaaaaaaaaaaaaa.rlib")]
        let active = RustBuildCache.Analysis(totalBytes: 100, lastBuild: Date(), staleItems: stale, staleBytes: 40)
        let activeTargets = DevCacheScanner.rustTargets(for: url, analysis: active)
        XCTAssertEqual(activeTargets.map(\.kind), [.rustOldBuilds, .rustTarget])
        XCTAssertEqual(activeTargets.map(\.isSelectedByDefault), [true, false], "project aktif: hanya build lama")
        XCTAssertEqual(activeTargets[0].partialItems, stale)

        let old = RustBuildCache.Analysis(
            totalBytes: 100,
            lastBuild: Date().addingTimeInterval(-90 * 86_400),
            staleItems: stale,
            staleBytes: 40
        )
        let oldTargets = DevCacheScanner.rustTargets(for: url, analysis: old)
        XCTAssertEqual(oldTargets.map(\.kind), [.rustTarget])
        XCTAssertTrue(oldTargets[0].isSelectedByDefault, "project tidak aktif: seluruh target/")
    }

    func testNamaBerhash() {
        XCTAssertEqual(RustBuildCache.splitHashedName("libserde-1a2b3c4d5e6f7a8b.rlib")?.crate, "libserde")
        XCTAssertEqual(RustBuildCache.splitHashedName("a11y-15r6gadk533pb")?.hash, "15r6gadk533pb")
        XCTAssertNil(RustBuildCache.splitHashedName("proc-macro2"))
        XCTAssertNil(RustBuildCache.splitHashedName(".cargo-lock"))
        XCTAssertNil(RustBuildCache.splitHashedName("sevn-gui"))
    }

    func testToolchainDipakai() throws {
        let rustup = root.appendingPathComponent("rustup")
        for name in ["stable-aarch64-apple-darwin", "1.99.1-aarch64-apple-darwin",
                     "nightly-aarch64-apple-darwin", "nightly-2024-01-01-aarch64-apple-darwin"] {
            try FileManager.default.createDirectory(
                at: rustup.appendingPathComponent("toolchains/\(name)"), withIntermediateDirectories: true
            )
        }
        try "version = \"12\"\ndefault_toolchain = \"stable-aarch64-apple-darwin\"\n\n[overrides]\n\"/x/y\" = \"nightly-2024-01-01-aarch64-apple-darwin\"\n"
            .write(to: rustup.appendingPathComponent("settings.toml"), atomically: true, encoding: .utf8)

        let list = RustBuildCache.toolchains(rustupHome: rustup, pins: [("sven", "1.99.1")])
        let inUse = Dictionary(uniqueKeysWithValues: list.map { ($0.name, $0.isInUse) })
        XCTAssertEqual(inUse["stable-aarch64-apple-darwin"], true)
        XCTAssertEqual(inUse["1.99.1-aarch64-apple-darwin"], true)
        XCTAssertEqual(inUse["nightly-2024-01-01-aarch64-apple-darwin"], true, "override folder")
        XCTAssertEqual(inUse["nightly-aarch64-apple-darwin"], false)
    }

    func testChannelDariRustToolchain() throws {
        try "[toolchain]\nchannel = \"1.99.1\" # pinned\ncomponents = [\"clippy\"]\n"
            .write(to: try file("a/rust-toolchain.toml", bytes: 0), atomically: true, encoding: .utf8)
        try "nightly\n".write(to: try file("b/rust-toolchain", bytes: 0), atomically: true, encoding: .utf8)
        XCTAssertEqual(RustBuildCache.pinnedChannel(projectDir: root.appendingPathComponent("a")), "1.99.1")
        XCTAssertEqual(RustBuildCache.pinnedChannel(projectDir: root.appendingPathComponent("b")), "nightly")
        XCTAssertNil(RustBuildCache.pinnedChannel(projectDir: root))
    }

    func testUkuranHardLinkDihitungSekali() throws {
        let a = try file("hl/a.bin", bytes: 1_000_000)
        let b = root.appendingPathComponent("hl/b.bin")
        guard link(a.path, b.path) == 0 else { throw XCTSkip("hard link tidak didukung") }
        let size = FileTreeSizer.allocatedSize(of: root.appendingPathComponent("hl"))
        XCTAssertLessThan(size, 1_500_000)
        XCTAssertGreaterThanOrEqual(size, 1_000_000)
    }
}
