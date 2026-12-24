import Darwin
import Foundation

/// Catatan ukuran folder pada satu waktu — disimpan lokal, dibandingkan
/// dengan catatan lain untuk menjawab "apa yang bikin disk penuh?".
public struct DiskSnapshot: Codable, Sendable, Equatable {
    public let date: Date
    /// Ruang terpakai di seluruh disk (bukan cuma folder yang diukur).
    public let usedBytes: Int64
    public let roots: [String]
    /// Path absolut → ruang terpakai. Hanya folder ≥ `DiskGrowth.minimumRecordedBytes`.
    public let folders: [String: Int64]
    /// Folder yang tidak bisa dibaca / sengaja dilewati. Tidak boleh
    /// dibandingkan — "baru bisa dibaca" bukan berarti "baru bertambah".
    public let skipped: [String]

    public init(date: Date, usedBytes: Int64, roots: [String], folders: [String: Int64], skipped: [String]) {
        // Detik utuh = sama dengan nama file catatannya, jadi tanggal dari
        // isi dan dari `DiskSnapshotStore.dates()` selalu cocok.
        self.date = Date(timeIntervalSince1970: date.timeIntervalSince1970.rounded(.down))
        self.usedBytes = usedBytes
        self.roots = roots
        self.folders = folders
        self.skipped = skipped
    }
}

/// Satu folder yang ukurannya berubah (atau, tanpa pembanding, yang besar).
public struct FolderChange: Sendable, Equatable, Identifiable {
    public let path: String
    /// Positif = bertambah, negatif = berkurang.
    public let deltaBytes: Int64
    public let currentBytes: Int64
    public var id: String { path }

    public init(path: String, deltaBytes: Int64, currentBytes: Int64) {
        self.path = path
        self.deltaBytes = deltaBytes
        self.currentBytes = currentBytes
    }
}

public enum DiskGrowth {
    /// Folder di bawah ini tidak dicatat, supaya catatannya kecil.
    public static let minimumRecordedBytes: Int64 = 20_000_000
    /// Perubahan di bawah ini dianggap wajar, tidak ditampilkan.
    public static let minimumChangeBytes: Int64 = 200_000_000
    static let maximumDepth = 7
    /// Satu kesatuan bagi user — isinya tidak dirinci lagi.
    static let unitNames: Set<String> = [
        "target", "node_modules", "DerivedData", ".build", ".git", ".venv", "venv", "Pods", ".Trash",
    ]
    static let unitExtensions: Set<String> = [
        "app", "photoslibrary", "musiclibrary", "tvlibrary", "bundle", "framework", "xcarchive", "simruntime",
    ]

    // MARK: Ukur

    public static func standardRoots(
        home: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> [String] {
        [
            home.path, "/Users/Shared", "/Applications", "/Library", "/opt/homebrew", "/usr/local", "/private/var",
            // Aset unduhan macOS (suara, model bahasa, dsb).
            "/System/Volumes/Data/System",
        ]
            .filter { FileManager.default.fileExists(atPath: $0) }
    }

    /// Tanpa Full Disk Access, membuka folder ini memunculkan rentetan dialog
    /// izin macOS — jadi dilewati.
    public static func protectedFolders(
        home: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> Set<String> {
        Set([
            "Desktop", "Documents", "Downloads", "Pictures", "Movies", "Music", ".Trash",
            "Library/Containers", "Library/Group Containers", "Library/Mobile Documents",
            "Library/CloudStorage", "Library/Mail", "Library/Messages", "Library/Safari",
        ].map { home.appendingPathComponent($0).path })
    }

    /// Ukur semua folder. Blocking — jalankan di background. Hanya membaca
    /// metadata (tidak membuka isi file, tidak mengunduh file iCloud).
    /// Return `nil` kalau dihentikan.
    public static func measure(
        roots: [String] = standardRoots(),
        excluding: Set<String> = [],
        usedBytes: Int64? = nil,
        date: Date = Date(),
        progress: (Int) -> Void = { _ in },
        isCancelled: () -> Bool = { false }
    ) -> DiskSnapshot? {
        // Folder iCloud yang belum diunduh jangan sampai terunduh karena diukur.
        let previousPolicy = getiopolicy_np(IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES, IOPOL_SCOPE_THREAD)
        setiopolicy_np(IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES, IOPOL_SCOPE_THREAD, IOPOL_MATERIALIZE_DATALESS_FILES_OFF)
        defer {
            if previousPolicy >= 0 {
                setiopolicy_np(IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES, IOPOL_SCOPE_THREAD, previousPolicy)
            }
        }

        var folders: [String: Int64] = [:]
        var skipped: Set<String> = []
        var seenLinks: Set<FileID> = []
        var count = 0
        for root in roots {
            guard walk(
                root, excluding: excluding, folders: &folders, skipped: &skipped,
                seenLinks: &seenLinks, count: &count, progress: progress, isCancelled: isCancelled
            ) else { return nil }
        }
        return DiskSnapshot(
            date: date,
            usedBytes: usedBytes ?? currentUsedBytes(),
            roots: roots,
            folders: folders,
            skipped: skipped.sorted()
        )
    }

    private struct FileID: Hashable {
        let device: dev_t
        let inode: ino_t
    }

    private static func walk(
        _ root: String,
        excluding: Set<String>,
        folders: inout [String: Int64],
        skipped: inout Set<String>,
        seenLinks: inout Set<FileID>,
        count: inout Int,
        progress: (Int) -> Void,
        isCancelled: () -> Bool
    ) -> Bool {
        guard let rootPath = strdup(root) else { return true }
        defer { free(rootPath) }
        var arguments: [UnsafeMutablePointer<CChar>?] = [rootPath, nil]
        // XDEV: jangan menyeberang ke disk lain / image yang ter-mount.
        guard let stream = fts_open(&arguments, FTS_PHYSICAL | FTS_XDEV | FTS_NOCHDIR, nil) else {
            skipped.insert(root)
            return true
        }
        defer { fts_close(stream) }

        // Satu level = satu folder yang sedang dibuka.
        var open: [(bytes: Int64, isRecorded: Bool)] = []

        func close(_ path: String) {
            guard let folder = open.popLast() else { return }
            if !open.isEmpty { open[open.count - 1].bytes += folder.bytes }
            if folder.isRecorded, folder.bytes >= minimumRecordedBytes { folders[path] = folder.bytes }
        }

        while let entry = fts_read(stream) {
            switch Int32(entry.pointee.fts_info) {
            case FTS_D:
                count += 1
                if count % 500 == 0 {
                    if isCancelled() { return false }
                    progress(count)
                }
                let depth = open.count
                var isRecorded = false
                if depth <= maximumDepth, open.last?.isRecorded ?? true {
                    let path = String(cString: entry.pointee.fts_path)
                    if excluding.contains(path) {
                        skipped.insert(path)
                        fts_set(stream, entry, FTS_SKIP)
                    }
                    let parent = (path as NSString).deletingLastPathComponent
                    isRecorded = depth == 0 || !isUnit(parent)
                }
                open.append((0, isRecorded))
            case FTS_DP:
                close(String(cString: entry.pointee.fts_path))
            case FTS_DNR:
                let path = String(cString: entry.pointee.fts_path)
                skipped.insert(path)
                close(path)
            case FTS_F, FTS_DEFAULT:
                guard let info = entry.pointee.fts_statp, !open.isEmpty else { continue }
                // Hard link: data yang sama dihitung sekali.
                if info.pointee.st_nlink > 1,
                   !seenLinks.insert(FileID(device: info.pointee.st_dev, inode: info.pointee.st_ino)).inserted {
                    continue
                }
                open[open.count - 1].bytes += Int64(info.pointee.st_blocks) * 512
            default:
                continue
            }
        }
        return true
    }

    static func isUnit(_ path: String) -> Bool {
        let name = path as NSString
        return unitNames.contains(name.lastPathComponent) || unitExtensions.contains(name.pathExtension.lowercased())
    }

    /// Terpakai = total − benar-benar kosong (tanpa ruang "purgeable").
    public static func currentUsedBytes() -> Int64 {
        var stats = statfs()
        guard statfs("/System/Volumes/Data", &stats) == 0 || statfs("/", &stats) == 0 else { return 0 }
        return Int64(stats.f_blocks - stats.f_bfree) * Int64(stats.f_bsize)
    }

    // MARK: Bandingkan

    /// Folder paling spesifik yang menjelaskan perubahan, terbesar dulu.
    /// Tidak ada yang tumpang tindih (folder induk tidak ikut dihitung lagi).
    public static func changes(
        from old: DiskSnapshot,
        to new: DiskSnapshot,
        minimumBytes: Int64 = minimumChangeBytes
    ) -> (grown: [FolderChange], shrunk: [FolderChange]) {
        (
            explain(old: old, new: new, sign: 1, minimum: minimumBytes),
            explain(old: old, new: new, sign: -1, minimum: minimumBytes)
        )
    }

    /// Folder terbesar saat ini — berguna sejak catatan pertama.
    public static func largest(in snapshot: DiskSnapshot, minimumBytes: Int64 = 1_000_000_000) -> [FolderChange] {
        let empty = DiskSnapshot(date: .distantPast, usedBytes: 0, roots: snapshot.roots, folders: [:], skipped: [])
        return explain(old: empty, new: snapshot, sign: 1, minimum: minimumBytes, ignoresSkipped: true)
    }

    /// Perubahan ruang terpakai yang tidak berasal dari folder yang diukur
    /// (sistem, snapshot Time Machine, akun lain, folder yang dilewati).
    public static func unexplainedBytes(from old: DiskSnapshot, to new: DiskSnapshot) -> Int64 {
        let shared = Set(old.roots).intersection(new.roots)
        // Folder yang hanya terbaca di salah satu catatan tidak ikut dihitung.
        func total(_ snapshot: DiskSnapshot, without skipped: [String]) -> Int64 {
            shared.reduce(0) { $0 + (snapshot.folders[$1] ?? 0) }
                - skipped.reduce(0) { $0 + (snapshot.folders[$1] ?? 0) }
        }
        return (new.usedBytes - old.usedBytes) - (total(new, without: old.skipped) - total(old, without: new.skipped))
    }

    /// Ruang terpakai yang tidak ada di folder yang diukur.
    public static func unmeasuredBytes(in snapshot: DiskSnapshot) -> Int64 {
        max(0, snapshot.usedBytes - snapshot.roots.reduce(0) { $0 + (snapshot.folders[$1] ?? 0) })
    }

    private static func explain(
        old: DiskSnapshot, new: DiskSnapshot, sign: Int64, minimum: Int64, ignoresSkipped: Bool = false
    ) -> [FolderChange] {
        let skipped = ignoresSkipped ? [] : Set(old.skipped).union(new.skipped)
        // Induk dari folder yang dilewati: totalnya tidak sebanding.
        var tainted: Set<String> = []
        for path in skipped {
            var parent = (path as NSString).deletingLastPathComponent
            while parent.count > 1, tainted.insert(parent).inserted {
                parent = (parent as NSString).deletingLastPathComponent
            }
        }
        var children: [String: [String]] = [:]
        for path in Set(old.folders.keys).union(new.folders.keys) {
            children[(path as NSString).deletingLastPathComponent, default: []].append(path)
        }

        var result: [FolderChange] = []
        func visit(_ path: String) {
            guard !skipped.contains(path) else { return }
            let current = new.folders[path] ?? 0
            let delta = (current - (old.folders[path] ?? 0)) * sign
            let below = children[path] ?? []
            let explained = below.reduce(Int64(0)) { sum, child in
                guard !skipped.contains(child) else { return sum }
                let change = ((new.folders[child] ?? 0) - (old.folders[child] ?? 0)) * sign
                return change >= minimum ? sum + change : sum
            }
            // Folder ini sendiri yang berubah kalau isinya tidak menjelaskan
            // minimal 70% perubahannya (banyak perubahan kecil / file langsung).
            if delta >= minimum, !tainted.contains(path), Double(explained) < Double(delta) * 0.7 {
                result.append(FolderChange(path: path, deltaBytes: delta * sign, currentBytes: current))
            } else {
                below.forEach(visit)
            }
        }
        Set(old.roots).intersection(new.roots).forEach(visit)
        return result.sorted { (abs($0.deltaBytes), $1.path) > (abs($1.deltaBytes), $0.path) }
    }

    // MARK: Peringatan hampir penuh

    /// Sisa ruang di bawah ini = hampir penuh: 5% disk, minimal 15 GB.
    public static func lowSpaceThreshold(totalBytes: Int64) -> Int64 {
        max(15_000_000_000, totalBytes / 20)
    }

    /// Maksimal sekali sehari selama masih hampir penuh.
    public static func shouldWarn(
        availableBytes: Int64, totalBytes: Int64, lastWarning: Date?, now: Date = Date()
    ) -> Bool {
        guard totalBytes > 0, availableBytes < lowSpaceThreshold(totalBytes: totalBytes) else { return false }
        guard let lastWarning else { return true }
        return now.timeIntervalSince(lastWarning) >= 86_400
    }
}

/// Catatan disimpan satu file per waktu di Application Support/Respite/disk.
public struct DiskSnapshotStore: Sendable {
    public let directory: URL

    public init(directory: URL = SafetyLedger.defaultURL.deletingLastPathComponent().appendingPathComponent("disk")) {
        self.directory = directory
    }

    /// Tanggal catatan yang ada, terlama dulu (dari nama file — murah).
    public func dates() -> [Date] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        return names
            .filter { $0.hasSuffix(".json") }
            .compactMap { Int($0.dropLast(5)).map { Date(timeIntervalSince1970: TimeInterval($0)) } }
            .sorted()
    }

    public func load(_ date: Date) -> DiskSnapshot? {
        guard let data = try? Data(contentsOf: url(for: date)) else { return nil }
        return try? JSONDecoder().decode(DiskSnapshot.self, from: data)
    }

    public func save(_ snapshot: DiskSnapshot, now: Date = Date()) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try JSONEncoder().encode(snapshot).write(to: url(for: snapshot.date), options: .atomic)
        for date in Self.expired(dates(), now: now) {
            try? FileManager.default.removeItem(at: url(for: date))
        }
    }

    /// Simpan: catatan terakhir tiap hari selama 14 hari, lalu satu per
    /// minggu sampai 90 hari. Catatan terbaru tidak pernah dibuang.
    static func expired(_ dates: [Date], now: Date) -> [Date] {
        var keptSlots: Set<Int> = []
        var expired: [Date] = []
        let sorted = dates.sorted(by: >)
        for date in sorted {
            let day = Int((date.timeIntervalSince1970 / 86_400).rounded(.down))
            let age = now.timeIntervalSince(date) / 86_400
            // Slot mingguan negatif supaya tidak bentrok dengan slot harian.
            let isNewSlot = keptSlots.insert(age <= 14 ? day : -(day / 7)).inserted
            if date != sorted.first, age > 90 || !isNewSlot { expired.append(date) }
        }
        return expired
    }

    /// Pembanding yang paling dekat dengan `days` hari sebelum `latest`.
    public static func baseline(in dates: [Date], before latest: Date, days: Double) -> Date? {
        let wanted = latest.addingTimeInterval(-days * 86_400)
        return dates.filter { $0 < latest }
            .min { abs($0.timeIntervalSince(wanted)) < abs($1.timeIntervalSince(wanted)) }
    }

    private func url(for date: Date) -> URL {
        directory.appendingPathComponent("\(Int(date.timeIntervalSince1970)).json")
    }
}
