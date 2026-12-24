import Foundation
import Darwin

/// Cache build Rust: folder `target/` per project + toolchain rustup.
///
/// Masalah utamanya bukan "file lama", tapi BUILD GANDA: tiap kombinasi
/// fitur/flag/versi dependensi menghasilkan salinan baru di `deps/`,
/// `incremental/`, `build/`, `.fingerprint/` dengan hash berbeda — Cargo
/// tidak pernah menghapus salinan lama. Di workspace aktif, `target/` bisa
/// tumbuh puluhan GB walau project-nya dipakai tiap hari.
///
/// Aturan "masih dipakai" (mirip cargo-sweep, tapi lebih hati-hati):
/// sebuah build lama hanya dianggap sisa kalau (1) ada salinan LEBIH BARU
/// dari crate yang sama, DAN (2) lebih tua dari sesi build terakhir
/// (jendela 24 jam sebelum artefak terbaru di profil itu). Build yang
/// masih unik dibiarkan walau tua. Semua isi `target/` bisa dibangun ulang
/// oleh Cargo — kalau keliru, akibatnya cuma kompilasi ulang, bukan data hilang.
public enum RustBuildCache {
    /// Jendela "sesi build terakhir".
    public static let sessionWindow: TimeInterval = 24 * 3600
    /// `target/` yang tidak di-build selama ini → project dianggap tidak aktif.
    public static let inactiveDays = 30

    // MARK: Menemukan target/

    /// Folder `target/` milik project Rust di bawah `root` (Cargo.toml +
    /// `target/` yang punya penanda Cargo). Tidak turun ke folder hidden,
    /// node_modules, `target/` lain, atau ~/Library.
    public static func findTargets(under root: URL, maxDepth: Int = 5) -> [URL] {
        var results: [URL] = []
        func walk(_ dir: URL, depth: Int) {
            guard depth <= maxDepth else { return }
            let fm = FileManager.default
            if fm.fileExists(atPath: dir.appendingPathComponent("Cargo.toml").path) {
                let target = dir.appendingPathComponent("target")
                if isCargoTargetDir(target) {
                    results.append(target)
                }
            }
            guard let children = try? fm.contentsOfDirectory(
                at: dir,
                includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey],
                options: [.skipsHiddenFiles]
            ) else { return }
            for child in children {
                let values = try? child.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
                guard values?.isDirectory == true, values?.isSymbolicLink != true else { continue }
                let name = child.lastPathComponent
                if ["target", "node_modules", "Library"].contains(name) || name.hasSuffix(".app") { continue }
                walk(child, depth: depth + 1)
            }
        }
        walk(root, depth: 0)
        return results
    }

    /// Penanda yang selalu ditulis Cargo di `target/`.
    static func isCargoTargetDir(_ url: URL) -> Bool {
        let fm = FileManager.default
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: url.path, isDirectory: &isDir), isDir.boolValue else { return false }
        return fm.fileExists(atPath: url.appendingPathComponent("CACHEDIR.TAG").path)
            || fm.fileExists(atPath: url.appendingPathComponent(".rustc_info.json").path)
    }

    /// Nama project untuk label: nama folder induk `target/`.
    public static func projectName(of target: URL) -> String {
        target.deletingLastPathComponent().lastPathComponent
    }

    // MARK: Analisis

    public struct Analysis: Sendable, Equatable {
        public let totalBytes: Int64
        /// Artefak terbaru di seluruh `target/` (≈ kapan terakhir di-build).
        public let lastBuild: Date
        /// Build lama yang sudah digantikan salinan lebih baru.
        public let staleItems: [URL]
        public let staleBytes: Int64

        public var isInactive: Bool {
            lastBuild < Date().addingTimeInterval(-Double(RustBuildCache.inactiveDays) * 86_400)
        }
    }

    public static func analyze(_ target: URL, sessionWindow: TimeInterval = sessionWindow) -> Analysis {
        var stale: [URL] = []
        var staleBytes: Int64 = 0
        // Hard-link dihitung sekali (lintas item build lama).
        var seen = Set<Data>()
        var lastBuild = Date.distantPast

        for profile in profileDirs(in: target) {
            // Bucket per subfolder: deps, incremental, build, .fingerprint.
            var entries: [(bucket: String, crate: String, hash: String, url: URL, mtime: Date)] = []
            var profileNewest = Date.distantPast
            for bucket in ["deps", "incremental", "build", ".fingerprint"] {
                let dir = profile.appendingPathComponent(bucket)
                guard let children = try? FileManager.default.contentsOfDirectory(
                    at: dir,
                    includingPropertiesForKeys: [.contentModificationDateKey],
                    options: []
                ) else { continue }
                for child in children {
                    guard let (rawCrate, hash) = splitHashedName(child.lastPathComponent) else { continue }
                    let crate = bucket == "deps" ? libraryCrateName(rawCrate, fileName: child.lastPathComponent) : rawCrate
                    let mtime = newestModification(child, deep: bucket == "incremental")
                    entries.append((bucket, crate, hash, child, mtime))
                    if mtime > profileNewest { profileNewest = mtime }
                }
            }
            if profileNewest > lastBuild { lastBuild = profileNewest }

            let cutoff = profileNewest.addingTimeInterval(-sessionWindow)
            // Per (bucket, crate): waktu salinan terbaru tiap hash.
            var newestPerCrate: [String: Date] = [:]
            var hashTime: [String: Date] = [:]
            for entry in entries {
                let crateKey = entry.bucket + "/" + entry.crate
                let hashKey = crateKey + "/" + entry.hash
                newestPerCrate[crateKey] = max(newestPerCrate[crateKey] ?? .distantPast, entry.mtime)
                hashTime[hashKey] = max(hashTime[hashKey] ?? .distantPast, entry.mtime)
            }
            for entry in entries {
                let crateKey = entry.bucket + "/" + entry.crate
                let variantTime = hashTime[crateKey + "/" + entry.hash] ?? entry.mtime
                let newest = newestPerCrate[crateKey] ?? variantTime
                // Sisa = lebih tua dari sesi terakhir DAN sudah ada salinan lebih baru.
                guard variantTime < cutoff, variantTime < newest else { continue }
                stale.append(entry.url)
                staleBytes += FileTreeSizer.allocatedSize(of: entry.url, seen: &seen)
            }
        }

        return Analysis(
            totalBytes: FileTreeSizer.allocatedSize(of: target),
            lastBuild: lastBuild,
            staleItems: stale,
            staleBytes: staleBytes
        )
    }

    /// Folder profil = punya `deps/`: target/debug, target/release,
    /// target/<triple>/debug, profil kustom, dst.
    static func profileDirs(in target: URL) -> [URL] {
        let fm = FileManager.default
        func subdirs(_ url: URL) -> [URL] {
            ((try? fm.contentsOfDirectory(at: url, includingPropertiesForKeys: [.isDirectoryKey], options: [])) ?? [])
                .filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true }
        }
        var profiles: [URL] = []
        for level1 in subdirs(target) {
            if fm.fileExists(atPath: level1.appendingPathComponent("deps").path) {
                profiles.append(level1)
            } else {
                for level2 in subdirs(level1) where fm.fileExists(atPath: level2.appendingPathComponent("deps").path) {
                    profiles.append(level2)
                }
            }
        }
        return profiles
    }

    /// "libserde-1a2b3c4d5e6f7a8b.rlib" → ("libserde", "1a2b3c4d5e6f7a8b").
    /// Hash Cargo (deps/build/.fingerprint) = 16 hex; folder incremental rustc
    /// = 10–16 karakter base36 ("a11y-15r6gadk533pb"). Nama lain (file
    /// top-level, lock, `.cargo-lock`) diabaikan.
    static func splitHashedName(_ name: String) -> (crate: String, hash: String)? {
        let base = name.split(separator: ".", maxSplits: 1).first.map(String.init) ?? name
        guard let dash = base.lastIndex(of: "-") else { return nil }
        let hash = base[base.index(after: dash)...]
        let isCargoHash = hash.count == 16 && hash.allSatisfy(\.isHexDigit)
        let isRustcHash = (10...16).contains(hash.count)
            && hash.allSatisfy { $0.isNumber || ("a"..."z").contains($0) }
            && hash.contains(where: \.isNumber)
        guard isCargoHash || isRustcHash else { return nil }
        let crate = String(base[..<dash])
        guard !crate.isEmpty else { return nil }
        return (crate, String(hash))
    }

    /// File library diberi awalan "lib" ("libserde-….rlib") sementara `.d`,
    /// biner, & object-nya tidak ("serde-….d") — samakan supaya satu crate.
    static func libraryCrateName(_ crate: String, fileName: String) -> String {
        let ext = fileName.split(separator: ".").last.map(String.init) ?? ""
        guard ["rlib", "rmeta", "dylib", "a", "so"].contains(ext), crate.hasPrefix("lib"), crate.count > 3 else {
            return crate
        }
        return String(crate.dropFirst(3))
    }

    /// mtime item; untuk folder incremental: sesi terbaru di dalamnya
    /// (mtime folder induk saja bisa menipu).
    static func newestModification(_ url: URL, deep: Bool) -> Date {
        let own = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast
        guard deep, let children = try? FileManager.default.contentsOfDirectory(
            at: url, includingPropertiesForKeys: [.contentModificationDateKey], options: []
        ) else { return own }
        return children.reduce(own) { latest, child in
            max(latest, (try? child.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast)
        }
    }

    // MARK: Membersihkan sebagian

    public enum StageError: LocalizedError {
        case cargoRunning
        case nothingMoved

        public var errorDescription: String? {
            switch self {
            case .cargoRunning:
                return NSLocalizedString("Cargo sedang berjalan di project ini — coba lagi setelah build selesai.", comment: "")
            case .nothingMoved:
                return NSLocalizedString("Tidak ada build lama yang bisa dipindahkan.", comment: "")
            }
        }
    }

    /// Kumpulkan build lama ke SATU folder di dalam `target/` (rename di
    /// volume yang sama = instan), lalu folder itu yang dipindah ke Trash —
    /// satu entri Trash & ledger, bukan ribuan. Ditolak kalau Cargo sedang
    /// memegang lock build.
    public static func stage(_ items: [URL], in target: URL, now: Date = Date()) throws -> URL {
        let fm = FileManager.default
        let targetPath = target.standardizedFileURL.path
        // Kunci semua profil yang tersentuh selama memindah — sama dengan
        // lock yang dipakai Cargo, jadi build yang sedang jalan tidak terganggu.
        var locks: [Int32] = []
        defer { locks.forEach { flock($0, LOCK_UN); close($0) } }
        let profiles = Set(items.map { $0.deletingLastPathComponent().deletingLastPathComponent() })
        for profile in profiles {
            let lockPath = profile.appendingPathComponent(".cargo-lock").path
            guard fm.fileExists(atPath: lockPath) else { continue }
            let fd = open(lockPath, O_RDONLY)
            guard fd >= 0 else { continue }
            if flock(fd, LOCK_EX | LOCK_NB) != 0 {
                close(fd)
                throw StageError.cargoRunning
            }
            locks.append(fd)
        }

        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        let staging = target.appendingPathComponent("respite-old-builds-\(formatter.string(from: now))")
        try fm.createDirectory(at: staging, withIntermediateDirectories: true)

        var moved = 0
        for item in items {
            let path = item.standardizedFileURL.path
            // Hanya isi target/ ini — jangan pernah memindah di luarnya.
            guard path.hasPrefix(targetPath + "/"), fm.fileExists(atPath: path) else { continue }
            let relative = String(path.dropFirst(targetPath.count + 1))
            let destination = staging.appendingPathComponent(relative)
            do {
                try fm.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
                try fm.moveItem(at: item, to: destination)
                moved += 1
            } catch {
                continue
            }
        }
        guard moved > 0 else {
            try? fm.removeItem(at: staging)
            throw StageError.nothingMoved
        }
        return staging
    }

    // MARK: Toolchain rustup

    public struct Toolchain: Sendable, Equatable {
        public let name: String
        public let url: URL
        public let isDefault: Bool
        /// Project yang mengunci toolchain ini lewat rust-toolchain(.toml).
        public let pinnedBy: [String]

        public var isInUse: Bool { isDefault || !pinnedBy.isEmpty }
    }

    /// Toolchain terpasang + siapa yang memakainya. `pins` = channel dari
    /// file rust-toolchain di project yang ditemukan (nama project → channel).
    public static func toolchains(rustupHome: URL, pins: [(project: String, channel: String)]) -> [Toolchain] {
        let dir = rustupHome.appendingPathComponent("toolchains")
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: dir.path) else { return [] }
        let settings = (try? String(contentsOf: rustupHome.appendingPathComponent("settings.toml"), encoding: .utf8)) ?? ""
        let defaultName = tomlValue("default_toolchain", in: settings)
        // Override per-folder (`rustup override set`) juga dihitung "dipakai".
        let overrides = Set(settings.split(separator: "\n").compactMap { line -> String? in
            let parts = line.split(separator: "=", maxSplits: 1)
            guard parts.count == 2, line.trimmingCharacters(in: .whitespaces).hasPrefix("\"") else { return nil }
            return parts[1].trimmingCharacters(in: .whitespaces).trimmingCharacters(in: CharacterSet(charactersIn: "\""))
        })
        return names.filter { !$0.hasPrefix(".") }.sorted().map { name in
            let pinnedBy = pins.filter { matches(toolchain: name, channel: $0.channel) }.map(\.project)
                + (overrides.contains(name) ? ["rustup override"] : [])
            return Toolchain(
                name: name,
                url: dir.appendingPathComponent(name),
                isDefault: name == defaultName || (defaultName.map { matches(toolchain: name, channel: $0) } ?? false),
                pinnedBy: pinnedBy
            )
        }
    }

    /// "1.99.1" cocok dengan "1.99.1-aarch64-apple-darwin"; "nightly" dengan
    /// "nightly-aarch64-apple-darwin" (tapi bukan "nightly-2024-01-01-…").
    static func matches(toolchain name: String, channel: String) -> Bool {
        if name == channel { return true }
        guard name.hasPrefix(channel + "-") else { return false }
        let rest = name.dropFirst(channel.count + 1)
        // Sisa harus berupa target triple, bukan tanggal nightly.
        return !(rest.first?.isNumber ?? false)
    }

    /// Channel dari rust-toolchain.toml (`channel = "…"`) atau rust-toolchain polos.
    public static func pinnedChannel(projectDir: URL) -> String? {
        for file in ["rust-toolchain.toml", "rust-toolchain"] {
            guard let text = try? String(contentsOf: projectDir.appendingPathComponent(file), encoding: .utf8) else { continue }
            if let value = tomlValue("channel", in: text) { return value }
            let plain = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if !plain.isEmpty, !plain.contains("\n"), !plain.contains("=") { return plain }
        }
        return nil
    }

    static func tomlValue(_ key: String, in text: String) -> String? {
        for line in text.split(separator: "\n") {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard trimmed.hasPrefix(key) else { continue }
            let parts = trimmed.split(separator: "=", maxSplits: 1)
            guard parts.count == 2, parts[0].trimmingCharacters(in: .whitespaces) == key else { continue }
            var value = parts[1].trimmingCharacters(in: .whitespaces)
            if let hash = value.firstIndex(of: "#") { value = String(value[..<hash]).trimmingCharacters(in: .whitespaces) }
            return value.trimmingCharacters(in: CharacterSet(charactersIn: "\"'"))
        }
        return nil
    }
}
