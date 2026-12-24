import XCTest
@testable import RespiteCore

/// Cache developer tambahan: Gradle/Maven/npm/Yarn/Bun/pub/pip/uv,
/// virtualenv Python, dan sisa data Odoo.
final class DevCacheExtrasTests: XCTestCase {
    private var home: URL!

    override func setUpWithError() throws {
        home = FileManager.default.temporaryDirectory
            .appendingPathComponent("respite-devx-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: home)
    }

    private func makeFile(_ relative: String, size: Int = 500, daysAgo: Int = 60) throws {
        let url = home.appendingPathComponent(relative)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(count: size).write(to: url)
        try FileManager.default.setAttributes(
            [.modificationDate: Date().addingTimeInterval(-Double(daysAgo) * 86_400)],
            ofItemAtPath: url.path
        )
    }

    private func scan(_ roots: DevCacheScanner.Roots) async throws -> [DevCacheTarget] {
        var targets: [DevCacheTarget] = []
        for try await event in DevCacheScanner(roots: roots, whitelist: UserWhitelist(patterns: []), recencyDays: 7).scan() {
            if case .found(let target) = event { targets.append(target) }
        }
        return targets
    }

    func testCacheBaruKetemuDanAturanCentang() async throws {
        try makeFile(".gradle/caches/modules-2/files.bin", daysAgo: 60)
        try makeFile(".gradle/wrapper/dists/gradle-7.6-bin/abc/gradle.zip", daysAgo: 200)
        try makeFile(".gradle/wrapper/dists/gradle-8.10-bin/def/gradle.zip", daysAgo: 1)
        try makeFile(".m2/repository/org/x.jar", daysAgo: 60)
        try makeFile(".npm/_cacache/index", daysAgo: 1)
        try makeFile("Library/Caches/Yarn/v6/x", daysAgo: 1)
        try makeFile(".bun/install/cache/x", daysAgo: 1)
        try makeFile(".pub-cache/hosted/pub.dev/x", daysAgo: 1)
        try makeFile("Library/Caches/pip/http/x", daysAgo: 1)
        try makeFile(".cache/uv/archive/x", daysAgo: 60)

        let targets = try await scan(.standard(home: home))
        let byKind = Dictionary(grouping: targets, by: \.kind)

        for kind: DevCacheTarget.Kind in [.gradleCache, .mavenRepo, .npmCache, .yarnCache, .bunCache, .pubCache, .pipCache, .uvCache] {
            XCTAssertEqual(byKind[kind]?.count, 1, "\(kind) harus ditemukan")
        }
        // Cache unduhan murni selalu direkomendasikan walau baru dipakai.
        XCTAssertEqual(byKind[.npmCache]?.first?.isSelectedByDefault, true)
        XCTAssertEqual(byKind[.pipCache]?.first?.isSelectedByDefault, true)
        // pub-cache dipakai kemarin → Recency Guard, tidak dicentang.
        XCTAssertEqual(byKind[.pubCache]?.first?.isSelectedByDefault, false)
        // Distribusi Gradle per versi: yang lama dicentang, yang baru tidak.
        let wrappers = Dictionary(uniqueKeysWithValues: (byKind[.gradleWrapper] ?? []).map { ($0.title, $0.isSelectedByDefault) })
        XCTAssertEqual(wrappers["gradle-7.6-bin"], true)
        XCTAssertEqual(wrappers["gradle-8.10-bin"], false)
    }

    func testVirtualenvDitemukanTapiTidakPernahDicentang() async throws {
        try makeFile("code/odoo17/.venv/pyvenv.cfg", daysAgo: 300)
        try makeFile("code/odoo17/.venv/lib/python3.12/site-packages/x.py", daysAgo: 300)
        try makeFile("code/api/venv/pyvenv.cfg", daysAgo: 300)
        // Folder bernama venv tanpa pyvenv.cfg bukan virtualenv.
        try makeFile("code/docs/venv/readme.md", daysAgo: 300)
        // Hidden lain tidak dijelajahi.
        try makeFile("code/.git/venv/pyvenv.cfg", daysAgo: 300)

        let targets = try await scan(.standard(home: home, nodeRoots: [home.appendingPathComponent("code")]))
        let venvs = targets.filter { $0.kind == .pythonVenv }
        XCTAssertEqual(Set(venvs.map(\.title)), ["odoo17 (.venv)", "api (venv)"])
        XCTAssertTrue(venvs.allSatisfy { !$0.isSelectedByDefault }, "venv bisa berisi paket manual")
    }

    // MARK: Odoo

    private func odooRoots(databases: Set<String>?) -> DevCacheScanner.Roots {
        var roots = DevCacheScanner.Roots()
        roots.odooDataDirs = [home.appendingPathComponent("Odoo")]
        roots.odooDatabases = { databases }
        return roots
    }

    func testFilestoreYatimHanyaKalauDatabasenyaTerbuktiHilang() async throws {
        try makeFile("Odoo/filestore/prod_copy/ab/abc123", daysAgo: 1)
        try makeFile("Odoo/filestore/dropped_test/cd/cde456", daysAgo: 1)
        try makeFile("Odoo/sessions/werkzeug_x.sess", daysAgo: 1)

        let targets = try await scan(odooRoots(databases: ["prod_copy", "postgres"]))
        let filestores = targets.filter { $0.kind == .odooFilestore }
        XCTAssertEqual(filestores.map(\.title), ["dropped_test"], "filestore database yang masih ada tidak boleh muncul")
        XCTAssertEqual(filestores.first?.isSelectedByDefault, true)
        XCTAssertEqual(targets.filter { $0.kind == .odooSessions }.count, 1)
    }

    func testFilestoreTidakDitawarkanKalauPostgresTidakBisaDicek() async throws {
        try makeFile("Odoo/filestore/apa_saja/ab/abc123", daysAgo: 1)
        try makeFile("Odoo/sessions/werkzeug_x.sess", daysAgo: 1)
        let targets = try await scan(odooRoots(databases: nil))
        XCTAssertTrue(targets.filter { $0.kind == .odooFilestore }.isEmpty)
        XCTAssertEqual(targets.filter { $0.kind == .odooSessions }.count, 1, "sesi tetap aman ditawarkan")
    }

    func testKonfigOdoo() throws {
        let text = """
        [options]
        ; komentar
        data_dir = ~/odoo-data
        db_host = False
        db_port = 5433
        db_user = odoo
        db_password = rahasia
        """
        try text.write(to: home.appendingPathComponent(".odoorc"), atomically: true, encoding: .utf8)
        try FileManager.default.createDirectory(at: home.appendingPathComponent(".local/share/Odoo"), withIntermediateDirectories: true)

        let connection = OdooData.connection(home: home)
        XCTAssertEqual(connection, .init(host: nil, port: "5433", user: "odoo", password: "rahasia"))
        // ~/odoo-data tidak ada → hanya lokasi default yang ada yang dipakai.
        XCTAssertEqual(OdooData.dataDirs(home: home).map(\.lastPathComponent), ["Odoo"])
    }

    func testDaftarDatabaseDariPsql() {
        let output = """
        odoo17|odoo|UTF8|libc|C|C|||
        postgres|postgres|UTF8|libc|C|C|||
        template0|postgres|UTF8|libc|C|C||=c/postgres
        postgres=CTc/postgres
        """
        XCTAssertEqual(OdooData.parseDatabaseList(output), ["odoo17", "postgres", "template0"])
    }

    func testPsqlTidakAdaBerartiTidakBisaDicek() {
        XCTAssertNil(OdooData.existingDatabases(connection: .init(), psqlPath: nil))
        XCTAssertNil(OdooData.existingDatabases(connection: .init(), psqlPath: "/tidak/ada/psql"))
    }
}
