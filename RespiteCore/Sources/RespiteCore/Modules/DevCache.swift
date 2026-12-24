import Foundation

/// Satu target cache developer yang bisa dibersihin.
public struct DevCacheTarget: Identifiable, Sendable, Equatable {
    public enum Kind: String, CaseIterable, Sendable, Equatable {
        case xcodeDerivedData
        case xcodeArchives
        case cocoapodsCache
        case spmCache
        case homebrewCache
        case nodeModules
        case composerCache
        case goBuildCache
        case goModCache
        case cargoRegistry
        case cargoGitCache
        /// Seluruh `target/` project Rust (direkomendasikan kalau project
        /// sudah lama tidak di-build).
        case rustTarget
        /// Build lama di `target/` yang sudah digantikan salinan lebih baru —
        /// build terakhir tetap utuh (`partialItems`).
        case rustOldBuilds
        /// Toolchain rustup yang tidak dipakai project mana pun.
        case rustToolchain
        case gradleCache
        /// Distribusi Gradle lama di ~/.gradle/wrapper/dists (per versi).
        case gradleWrapper
        case mavenRepo
        case npmCache
        case yarnCache
        case bunCache
        case pubCache
        case pipCache
        case uvCache
        /// Virtualenv Python (folder berisi pyvenv.cfg) di folder project.
        case pythonVenv
        /// File sesi login Odoo lokal (`<data_dir>/sessions`).
        case odooSessions
        /// Filestore Odoo yang databasenya sudah di-drop.
        case odooFilestore
        /// Log aplikasi AI lokal (Ollama, LM Studio) — LOG doang,
        /// model (GB-an, mahal diunduh ulang) TIDAK PERNAH jadi target.
        case aiLogs
    }

    public let id: UUID
    public let kind: Kind
    public let url: URL
    /// Nama project/app pemilik (untuk label UI).
    public let title: String
    public let sizeBytes: Int64
    public let lastModified: Date
    public let isSelectedByDefault: Bool
    /// Kalau tidak kosong: yang dibersihkan HANYA item ini (di dalam `url`),
    /// bukan seluruh folder — dipakai `rustOldBuilds`.
    public let partialItems: [URL]

    public init(
        kind: Kind,
        url: URL,
        title: String,
        sizeBytes: Int64,
        lastModified: Date,
        isSelectedByDefault: Bool,
        partialItems: [URL] = []
    ) {
        self.id = UUID()
        self.kind = kind
        self.url = url
        self.title = title
        self.sizeBytes = sizeBytes
        self.lastModified = lastModified
        self.isSelectedByDefault = isSelectedByDefault
        self.partialItems = partialItems
    }
}

public enum DevCacheEvent: Sendable {
    case found(DevCacheTarget)
    case finished(count: Int, totalBytes: Int64)
}

/// Deteksi tool yang keinstall DULU (TRD §4.6) — jangan nawarin bersih-bersih
/// Docker kalau Docker-nya nggak ada. Path injectable buat test.
public enum DevTools {
    public struct Tool: Identifiable, Sendable, Equatable {
        public enum Kind: String, Sendable, Equatable {
            case xcode, homebrew, docker, node, composer, go, rust, python, flutter, gradle, odoo
        }

        public let kind: Kind
        public let isInstalled: Bool
        public var id: String { kind.rawValue }

        public init(kind: Kind, isInstalled: Bool) {
            self.kind = kind
            self.isInstalled = isInstalled
        }
    }

    public static func detect(
        xcodePaths: [URL] = [URL(fileURLWithPath: "/Applications/Xcode.app")],
        brewPaths: [URL] = [
            URL(fileURLWithPath: "/opt/homebrew/bin/brew"),
            URL(fileURLWithPath: "/usr/local/bin/brew"),
        ],
        dockerPaths: [URL] = [
            URL(fileURLWithPath: "/usr/local/bin/docker"),
            URL(fileURLWithPath: "/opt/homebrew/bin/docker"),
            URL(fileURLWithPath: "/Applications/Docker.app"),
        ],
        nodePaths: [URL] = [
            URL(fileURLWithPath: "/usr/local/bin/node"),
            URL(fileURLWithPath: "/opt/homebrew/bin/node"),
        ],
        composerPaths: [URL] = [
            URL(fileURLWithPath: "/usr/local/bin/composer"),
            URL(fileURLWithPath: "/opt/homebrew/bin/composer"),
            FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".composer/composer.phar"),
            // Cache-nya sendiri juga jadi sinyal "pernah dipakai".
            FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".composer/cache"),
        ],
        goPaths: [URL] = [
            URL(fileURLWithPath: "/usr/local/go/bin/go"),
            URL(fileURLWithPath: "/opt/homebrew/bin/go"),
            FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Caches/go-build"),
            FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("go/pkg/mod"),
        ],
        rustPaths: [URL] = [
            FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".cargo/bin/cargo"),
            URL(fileURLWithPath: "/opt/homebrew/bin/cargo"),
            FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".cargo/registry"),
        ],
        pythonPaths: [URL] = [
            URL(fileURLWithPath: "/opt/homebrew/bin/python3"),
            URL(fileURLWithPath: "/usr/local/bin/python3"),
            FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Caches/pip"),
            FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".cache/uv"),
        ],
        flutterPaths: [URL] = [
            FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".pub-cache"),
            URL(fileURLWithPath: "/opt/homebrew/bin/flutter"),
        ],
        gradlePaths: [URL] = [
            FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".gradle"),
            FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".m2"),
        ],
        odooPaths: [URL] = OdooData.configFiles(home: FileManager.default.homeDirectoryForCurrentUser)
            + OdooData.dataDirs()
    ) -> [Tool] {
        func installed(_ paths: [URL]) -> Bool {
            paths.contains { FileManager.default.fileExists(atPath: $0.path) }
        }
        return [
            Tool(kind: .xcode, isInstalled: installed(xcodePaths)),
            Tool(kind: .homebrew, isInstalled: installed(brewPaths)),
            Tool(kind: .docker, isInstalled: installed(dockerPaths)),
            Tool(kind: .node, isInstalled: installed(nodePaths)),
            Tool(kind: .composer, isInstalled: installed(composerPaths)),
            Tool(kind: .go, isInstalled: installed(goPaths)),
            Tool(kind: .rust, isInstalled: installed(rustPaths)),
            Tool(kind: .python, isInstalled: installed(pythonPaths)),
            Tool(kind: .flutter, isInstalled: installed(flutterPaths)),
            Tool(kind: .gradle, isInstalled: installed(gradlePaths)),
            Tool(kind: .odoo, isInstalled: installed(odooPaths)),
        ]
    }
}

/// Scanner cache developer — semua target filesystem (tanpa shell out;
/// pembacaan `docker system df` & `brew cleanup` nyusul bareng eksekusi
/// command yang di-gate). Roots injectable buat unit test.
public struct DevCacheScanner {
    public struct Roots: Sendable {
        public var derivedData: URL?
        public var archives: URL?
        public var cocoapodsCache: URL?
        public var spmCache: URL?
        public var homebrewCache: URL?
        /// Folder project pilihan user — dicari node_modules DAN `target/` Rust.
        public var nodeModulesSearchRoots: [URL]
        /// ~/.rustup — toolchain yang tidak dipakai project mana pun.
        public var rustupHome: URL?
        /// Cache satu-folder lain (Gradle, npm, Bun, pip, …).
        public var simpleCaches: [(kind: DevCacheTarget.Kind, title: String, url: URL)] = []
        /// ~/.gradle/wrapper/dists — tiap versi Gradle jadi item sendiri.
        public var gradleWrapperDists: URL?
        /// data_dir Odoo + daftar database yang masih ada (nil = tak bisa dicek).
        public var odooDataDirs: [URL] = []
        public var odooDatabases: (@Sendable () -> Set<String>?)?
        public var composerCache: URL?
        public var goBuildCache: URL?
        public var goModCache: URL?
        /// Registry + git deps Cargo — `~/.cargo/bin` (toolchain) TIDAK PERNAH
        /// jadi target.
        public var cargoRegistry: URL?
        public var cargoGitCache: URL?
        /// Log Ollama & LM Studio (muncul di hasil kalau foldernya ada).
        public var aiLogsRoots: [(title: String, url: URL)] = []

        public init(
            derivedData: URL? = nil,
            archives: URL? = nil,
            cocoapodsCache: URL? = nil,
            spmCache: URL? = nil,
            homebrewCache: URL? = nil,
            nodeModulesSearchRoots: [URL] = [],
            composerCache: URL? = nil,
            goBuildCache: URL? = nil,
            goModCache: URL? = nil,
            cargoRegistry: URL? = nil,
            cargoGitCache: URL? = nil,
            rustupHome: URL? = nil,
            simpleCaches: [(kind: DevCacheTarget.Kind, title: String, url: URL)] = [],
            gradleWrapperDists: URL? = nil,
            odooDataDirs: [URL] = [],
            odooDatabases: (@Sendable () -> Set<String>?)? = nil,
            aiLogsRoots: [(title: String, url: URL)] = []
        ) {
            self.rustupHome = rustupHome
            self.simpleCaches = simpleCaches
            self.gradleWrapperDists = gradleWrapperDists
            self.odooDataDirs = odooDataDirs
            self.odooDatabases = odooDatabases
            self.derivedData = derivedData
            self.archives = archives
            self.cocoapodsCache = cocoapodsCache
            self.spmCache = spmCache
            self.homebrewCache = homebrewCache
            self.nodeModulesSearchRoots = nodeModulesSearchRoots
            self.composerCache = composerCache
            self.goBuildCache = goBuildCache
            self.goModCache = goModCache
            self.cargoRegistry = cargoRegistry
            self.cargoGitCache = cargoGitCache
            self.aiLogsRoots = aiLogsRoots
        }

        public static func standard(
            home: URL = FileManager.default.homeDirectoryForCurrentUser,
            nodeRoots: [URL] = []
        ) -> Roots {
            let dev = home.appendingPathComponent("Library/Developer/Xcode")
            let caches = home.appendingPathComponent("Library/Caches")
            return Roots(
                derivedData: dev.appendingPathComponent("DerivedData"),
                archives: dev.appendingPathComponent("Archives"),
                cocoapodsCache: caches.appendingPathComponent("CocoaPods"),
                spmCache: caches.appendingPathComponent("org.swift.swiftpm"),
                homebrewCache: caches.appendingPathComponent("Homebrew"),
                nodeModulesSearchRoots: nodeRoots,
                composerCache: home.appendingPathComponent(".composer/cache"),
                goBuildCache: caches.appendingPathComponent("go-build"),
                goModCache: home.appendingPathComponent("go/pkg/mod"),
                cargoRegistry: home.appendingPathComponent(".cargo/registry"),
                cargoGitCache: home.appendingPathComponent(".cargo/git"),
                rustupHome: home.appendingPathComponent(".rustup"),
                simpleCaches: [
                    (.gradleCache, "Gradle", home.appendingPathComponent(".gradle/caches")),
                    (.mavenRepo, "Maven", home.appendingPathComponent(".m2/repository")),
                    (.npmCache, "npm", home.appendingPathComponent(".npm/_cacache")),
                    (.yarnCache, "Yarn", caches.appendingPathComponent("Yarn")),
                    (.bunCache, "Bun", home.appendingPathComponent(".bun/install/cache")),
                    (.pubCache, "Flutter / Dart (pub)", home.appendingPathComponent(".pub-cache")),
                    (.pipCache, "pip", caches.appendingPathComponent("pip")),
                    (.uvCache, "uv", home.appendingPathComponent(".cache/uv")),
                ],
                gradleWrapperDists: home.appendingPathComponent(".gradle/wrapper/dists"),
                odooDataDirs: OdooData.dataDirs(home: home),
                odooDatabases: { OdooData.existingDatabases(connection: OdooData.connection(home: home)) },
                aiLogsRoots: [
                    ("Ollama — log", home.appendingPathComponent(".ollama/logs")),
                    ("Ollama — log", home.appendingPathComponent("Library/Logs/Ollama")),
                    ("LM Studio — log", home.appendingPathComponent(".lmstudio/logs")),
                    ("LM Studio — log", home.appendingPathComponent("Library/Logs/LM Studio")),
                ]
            )
        }
    }

    public let roots: Roots
    public let whitelist: UserWhitelist
    public let recencyDays: Int

    public init(
        roots: Roots = .standard(),
        whitelist: UserWhitelist = .load(),
        recencyDays: Int = RecencyGuard.thresholdDays()
    ) {
        self.roots = roots
        self.whitelist = whitelist
        self.recencyDays = recencyDays
    }

    public func scan() -> AsyncThrowingStream<DevCacheEvent, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                // Kumpulkan SEMUA job dulu (listing top-level murah), urutan
                // dipertahankan; yang mahal (deep size) dihitung PARALEL.
                struct Job: Sendable {
                    let url: URL?
                    let kind: DevCacheTarget.Kind
                    let recencyDays: Int
                    let titleOverride: String?
                }
                var jobs: [Job] = []

                // Xcode DerivedData: per project.
                if let derivedData = roots.derivedData {
                    for child in topLevelChildren(derivedData) {
                        jobs.append(Job(url: child, kind: .xcodeDerivedData, recencyDays: recencyDays, titleOverride: nil))
                    }
                }
                // Xcode Archives: Recency Guard 90 hari — arsip build
                // terakhir jangan ikut kehapus (TRD §4.6).
                if let archives = roots.archives {
                    for child in topLevelChildren(archives) {
                        jobs.append(Job(url: child, kind: .xcodeArchives, recencyDays: 90, titleOverride: nil))
                    }
                }
                // Cache satuan (CocoaPods / SPM / Homebrew / Composer / Go / Cargo).
                jobs.append(contentsOf: [
                    Job(url: roots.cocoapodsCache, kind: .cocoapodsCache, recencyDays: recencyDays, titleOverride: "CocoaPods"),
                    Job(url: roots.spmCache, kind: .spmCache, recencyDays: recencyDays, titleOverride: "Swift Package Manager"),
                    Job(url: roots.homebrewCache, kind: .homebrewCache, recencyDays: recencyDays, titleOverride: "Homebrew"),
                    Job(url: roots.composerCache, kind: .composerCache, recencyDays: recencyDays, titleOverride: "Composer (PHP)"),
                    Job(url: roots.goBuildCache, kind: .goBuildCache, recencyDays: recencyDays, titleOverride: "Go — build cache"),
                    Job(url: roots.goModCache, kind: .goModCache, recencyDays: recencyDays, titleOverride: "Go — module cache"),
                    Job(url: roots.cargoRegistry, kind: .cargoRegistry, recencyDays: recencyDays, titleOverride: "Cargo — registry"),
                    Job(url: roots.cargoGitCache, kind: .cargoGitCache, recencyDays: recencyDays, titleOverride: "Cargo — dependensi git"),
                ])
                // node_modules + target/ Rust: cuma di folder yang user pilih
                // (TRD §4.6 — jangan full-disk otomatis), jangan turun ke
                // dalam node_modules lain (nested).
                var rustTargets: [URL] = []
                for searchRoot in roots.nodeModulesSearchRoots {
                    let found = findProjectArtifacts(under: searchRoot)
                    for url in found.nodeModules {
                        jobs.append(Job(url: url, kind: .nodeModules, recencyDays: recencyDays, titleOverride: nil))
                    }
                    for url in found.venvs {
                        // "proyek/.venv" → judul "proyek (.venv)".
                        let title = "\(url.deletingLastPathComponent().lastPathComponent) (\(url.lastPathComponent))"
                        jobs.append(Job(url: url, kind: .pythonVenv, recencyDays: recencyDays, titleOverride: title))
                    }
                    rustTargets += RustBuildCache.findTargets(under: searchRoot)
                }
                // Cache satu-folder lain (Gradle, Maven, npm, Yarn, Bun, pub, pip, uv).
                for cache in roots.simpleCaches {
                    jobs.append(Job(url: cache.url, kind: cache.kind, recencyDays: recencyDays, titleOverride: cache.title))
                }
                // Distribusi Gradle: tiap versi terpisah — yang lama bisa dibuang
                // tanpa mengganggu versi yang masih dipakai project.
                if let dists = roots.gradleWrapperDists {
                    for child in topLevelChildren(dists) {
                        jobs.append(Job(url: child, kind: .gradleWrapper, recencyDays: recencyDays, titleOverride: nil))
                    }
                }
                // Odoo: sesi selalu boleh; filestore HANYA kalau databasenya
                // terbukti sudah tidak ada di PostgreSQL.
                if !roots.odooDataDirs.isEmpty {
                    let databases = roots.odooDatabases?()
                    for dataDir in roots.odooDataDirs {
                        jobs.append(Job(
                            url: dataDir.appendingPathComponent("sessions"),
                            kind: .odooSessions, recencyDays: recencyDays, titleOverride: "Odoo"
                        ))
                        for filestore in OdooData.orphanedFilestores(in: dataDir, databases: databases) {
                            jobs.append(Job(url: filestore, kind: .odooFilestore, recencyDays: recencyDays, titleOverride: nil))
                        }
                    }
                }
                for target in Set(rustTargets.map(\.standardizedFileURL)).sorted(by: { $0.path < $1.path }) {
                    jobs.append(Job(url: target, kind: .rustTarget, recencyDays: recencyDays, titleOverride: nil))
                }
                // Toolchain yang tidak dikunci project mana pun & bukan default.
                if let rustupHome = roots.rustupHome {
                    let pins = rustTargets.compactMap { target -> (project: String, channel: String)? in
                        RustBuildCache.pinnedChannel(projectDir: target.deletingLastPathComponent())
                            .map { (RustBuildCache.projectName(of: target), $0) }
                    }
                    for toolchain in RustBuildCache.toolchains(rustupHome: rustupHome, pins: pins) where !toolchain.isInUse {
                        jobs.append(Job(url: toolchain.url, kind: .rustToolchain, recencyDays: recencyDays, titleOverride: toolchain.name))
                    }
                }
                // Log aplikasi AI lokal — LOG saja, model tidak pernah disentuh.
                for aiRoot in roots.aiLogsRoots {
                    jobs.append(Job(url: aiRoot.url, kind: .aiLogs, recencyDays: recencyDays, titleOverride: aiRoot.title))
                }

                // Bounded pool: deep size tiap target = IO-bound, paralel
                // lumayan ngejar DerivedData/SPM yang isinya ratusan ribu file.
                let workers = max(2, ProcessInfo.processInfo.activeProcessorCount)
                var measured = [Int: [DevCacheTarget]]()
                var nextIndex = 0
                await withTaskGroup(of: (Int, [DevCacheTarget]).self) { group in
                    while nextIndex < jobs.count && nextIndex < workers {
                        let index = nextIndex
                        let job = jobs[index]
                        group.addTask { (index, self.evaluate(job.url, kind: job.kind, recencyDays: job.recencyDays, titleOverride: job.titleOverride)) }
                        nextIndex += 1
                    }
                    while let (index, targets) = await group.next() {
                        measured[index] = targets
                        if Task.isCancelled { group.cancelAll(); continue }
                        if nextIndex < jobs.count {
                            let index2 = nextIndex
                            let job2 = jobs[index2]
                            group.addTask { (index2, self.evaluate(job2.url, kind: job2.kind, recencyDays: job2.recencyDays, titleOverride: job2.titleOverride)) }
                            nextIndex += 1
                        }
                    }
                }

                var count = 0
                var totalBytes: Int64 = 0
                for index in jobs.indices {
                    if Task.isCancelled { break }
                    for target in measured[index] ?? [] {
                        count += 1
                        totalBytes += target.sizeBytes
                        continuation.yield(.found(target))
                    }
                }

                continuation.yield(.finished(count: count, totalBytes: totalBytes))
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    // MARK: Bantu

    /// "MyProject-abcdefghij" → "MyProject" (hash Xcode dibuang); kalau
    /// formatnya nggak cocok, kembalikan apa adanya.
    static func prettyDerivedDataName(_ name: String) -> String {
        guard let dash = name.range(of: "-", options: .backwards) else { return name }
        let suffix = String(name[dash.upperBound...])
        if suffix.count >= 10, suffix.allSatisfy({ $0.isLetter || $0.isNumber }) {
            return String(name[..<dash.lowerBound])
        }
        return name
    }

    private func topLevelChildren(_ root: URL) -> [URL] {
        guard let children = try? FileManager.default.contentsOfDirectory(
            at: root,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: []
        ) else { return [] }
        return children.filter { !whitelist.isExcluded($0) }
    }

    /// Ditampilkan tapi tidak pernah dicentang otomatis.
    static let neverPreselectedKinds: Set<DevCacheTarget.Kind> = [.rustToolchain, .pythonVenv]

    /// Cache murni yang murah dibangun ulang — selalu masuk rekomendasi.
    static let alwaysRecommendedKinds: Set<DevCacheTarget.Kind> = [
        .cocoapodsCache, .spmCache, .homebrewCache, .goBuildCache, .aiLogs,
        // Cache unduhan murni — diisi ulang otomatis oleh tool-nya.
        .npmCache, .yarnCache, .bunCache, .pipCache,
        // Sesi login Odoo lokal & filestore database yang sudah di-drop.
        .odooSessions, .odooFilestore,
    ]

    /// Satu job → 0, 1, atau 2 target (Rust `target/` bisa menghasilkan
    /// "build lama" + "seluruh folder").
    private func evaluate(
        _ url: URL?,
        kind: DevCacheTarget.Kind,
        recencyDays: Int,
        titleOverride: String?
    ) -> [DevCacheTarget] {
        guard kind == .rustTarget else {
            return measure(url, kind: kind, recencyDays: recencyDays, titleOverride: titleOverride).map { [$0] } ?? []
        }
        guard let url,
              !whitelist.isExcluded(url),
              !ProtectedList.isProtected(url) else { return [] }
        return Self.rustTargets(for: url, analysis: RustBuildCache.analyze(url))
    }

    /// Pure (diuji): project tidak aktif → seluruh `target/` direkomendasikan;
    /// project aktif → yang direkomendasikan hanya build lama, seluruh folder
    /// tetap ditawarkan tapi tidak dicentang.
    static func rustTargets(for url: URL, analysis: RustBuildCache.Analysis) -> [DevCacheTarget] {
        guard analysis.totalBytes > 0 else { return [] }
        let project = RustBuildCache.projectName(of: url)
        var results: [DevCacheTarget] = []
        if !analysis.isInactive, analysis.staleBytes > 0 {
            results.append(DevCacheTarget(
                kind: .rustOldBuilds,
                url: url,
                title: project,
                sizeBytes: analysis.staleBytes,
                lastModified: analysis.lastBuild,
                isSelectedByDefault: true,
                partialItems: analysis.staleItems
            ))
        }
        results.append(DevCacheTarget(
            kind: .rustTarget,
            url: url,
            title: project,
            sizeBytes: analysis.totalBytes,
            lastModified: analysis.lastBuild,
            isSelectedByDefault: analysis.isInactive
        ))
        return results
    }

    private func measure(
        _ url: URL?,
        kind: DevCacheTarget.Kind,
        recencyDays: Int,
        titleOverride: String? = nil
    ) -> DevCacheTarget? {
        guard let url,
              FileManager.default.fileExists(atPath: url.path),
              !whitelist.isExcluded(url),
              !ProtectedList.isProtected(url) else { return nil }
        let measured = FileTreeSizer.sizeAndLatestModified(of: url)
        guard measured.sizeBytes > 0 else { return nil }
        // Cache murni yang murah dibangun ulang → SELALU direkomendasikan.
        // Recency Guard cuma buat yang mahal kalau masih aktif dipakai:
        // DerivedData project aktif, arsip, node_modules, dan cache
        // dependensi yang harus diunduh ulang (Go mod / Cargo / Composer).
        // Toolchain mahal diunduh ulang (±1 GB) & bisa dipakai lewat +nama →
        // tidak pernah dicentang otomatis.
        // Virtualenv: dipakai tidak mengubah tanggal file-nya (tanggal = saat
        // instal), dan bisa berisi paket yang dipasang manual.
        let isSelectedByDefault = Self.neverPreselectedKinds.contains(kind)
            ? false
            : Self.alwaysRecommendedKinds.contains(kind)
            ? true
            : RecencyGuard.shouldSelectByDefault(
                lastModified: measured.lastModified, days: recencyDays
            )
        // Folder DerivedData bentuknya "NamaProject-hash10karakter" —
        // hash-nya noise buat user, dibuang biar keliatan nama projectnya.
        let title: String
        if kind == .xcodeDerivedData, titleOverride == nil {
            title = Self.prettyDerivedDataName(url.lastPathComponent)
        } else {
            title = titleOverride ?? url.lastPathComponent
        }
        return DevCacheTarget(
            kind: kind,
            url: url,
            title: title,
            sizeBytes: measured.sizeBytes,
            lastModified: measured.lastModified,
            isSelectedByDefault: isSelectedByDefault
        )
    }

    /// Cari node_modules & virtualenv Python (folder berisi `pyvenv.cfg`)
    /// maksimal 4 level. Tidak turun ke dalam keduanya, ke `target/` Cargo,
    /// atau folder hidden (kecuali `.venv`).
    func findProjectArtifacts(under root: URL) -> (nodeModules: [URL], venvs: [URL]) {
        var nodeModules: [URL] = []
        var venvs: [URL] = []
        func walk(_ dir: URL, depth: Int) {
            guard depth <= 4, let children = try? FileManager.default.contentsOfDirectory(
                at: dir,
                includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey],
                options: []
            ) else { return }
            for child in children {
                let values = try? child.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
                guard values?.isDirectory == true, values?.isSymbolicLink != true else { continue }
                let name = child.lastPathComponent
                if name == "node_modules" {
                    nodeModules.append(child)
                } else if FileManager.default.fileExists(atPath: child.appendingPathComponent("pyvenv.cfg").path) {
                    venvs.append(child)
                } else if name.hasPrefix(".") || name == "Library" || name.hasSuffix(".app")
                            || RustBuildCache.isCargoTargetDir(child) {
                    // target/ Cargo bisa berisi ratusan ribu file — jangan dijelajahi.
                    continue
                } else {
                    walk(child, depth: depth + 1)
                }
            }
        }
        walk(root, depth: 0)
        return (nodeModules, venvs)
    }
}
