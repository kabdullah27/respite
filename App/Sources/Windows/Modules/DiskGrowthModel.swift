import AppKit
import Combine
import Foundation
import RespiteCore

/// "Kenapa Disk Penuh?" — mengukur folder (manual atau sekali sehari),
/// menyimpan catatannya, dan memperingatkan saat disk hampir penuh.
/// Hanya membaca ukuran; tidak pernah menghapus apa pun.
@MainActor
final class DiskGrowthModel: ObservableObject {
    static let shared = DiskGrowthModel()

    struct Comparison: Equatable {
        let baselineDate: Date
        let usedDelta: Int64
        let grown: [FolderChange]
        let shrunk: [FolderChange]
        let unexplained: Int64
    }

    @Published private(set) var isScanning = false
    @Published private(set) var scannedFolders = 0
    @Published private(set) var isLoaded = false
    @Published private(set) var latest: DiskSnapshot?
    @Published private(set) var largest: [FolderChange] = []
    @Published private(set) var comparison: Comparison?
    /// Catatan lama yang bisa dijadikan pembanding (±kemarin, seminggu, sebulan).
    @Published private(set) var baselines: [Date] = []
    @Published private(set) var saveError: String?

    @Published var measuresDaily: Bool {
        didSet { UserDefaults.standard.set(measuresDaily, forKey: Self.dailyKey) }
    }
    @Published var warnsWhenLow: Bool {
        didSet { UserDefaults.standard.set(warnsWhenLow, forKey: Self.warnKey) }
    }

    private static let dailyKey = "app.respite.diskGrowth.daily"
    private static let warnKey = "app.respite.diskGrowth.warnLow"
    private static let lastWarningKey = "app.respite.diskGrowth.lastWarning"

    /// Bisa dialihkan lewat argumen launch (`-app.respite.diskGrowth.directory /path`)
    /// supaya UI test tidak menyentuh catatan asli user.
    private let store = UserDefaults.standard.string(forKey: "app.respite.diskGrowth.directory")
        .map { DiskSnapshotStore(directory: URL(fileURLWithPath: $0)) } ?? DiskSnapshotStore()
    private var scanTask: Task<Void, Never>?
    private var monitor: AnyCancellable?

    private init() {
        let defaults = UserDefaults.standard
        measuresDaily = defaults.object(forKey: Self.dailyKey) as? Bool ?? true
        warnsWhenLow = defaults.object(forKey: Self.warnKey) as? Bool ?? true
    }

    // MARK: Halaman

    func loadIfNeeded() async {
        guard !isLoaded else { return }
        await reload()
    }

    func compare(with date: Date) async {
        guard let latest else { return }
        let store = store
        comparison = await Task.detached(priority: .userInitiated) {
            store.load(date).map { Self.makeComparison(from: $0, to: latest) }
        }.value
    }

    private func reload() async {
        let store = store
        let result = await Task.detached(priority: .userInitiated) {
            () -> (DiskSnapshot, [FolderChange], [Date], Comparison?)? in
            let dates = store.dates()
            guard let newest = dates.last, let latest = store.load(newest) else { return nil }
            var baselines: [Date] = []
            for days in [1.0, 7, 30] {
                if let date = DiskSnapshotStore.baseline(in: dates, before: newest, days: days),
                   !baselines.contains(date) {
                    baselines.append(date)
                }
            }
            let comparison = DiskSnapshotStore.baseline(in: dates, before: newest, days: 7)
                .flatMap(store.load)
                .map { Self.makeComparison(from: $0, to: latest) }
            return (latest, DiskGrowth.largest(in: latest), baselines, comparison)
        }.value
        latest = result?.0
        largest = result?.1 ?? []
        baselines = result?.2 ?? []
        comparison = result?.3
        isLoaded = true
    }

    private nonisolated static func makeComparison(from old: DiskSnapshot, to new: DiskSnapshot) -> Comparison {
        let changes = DiskGrowth.changes(from: old, to: new)
        return Comparison(
            baselineDate: old.date,
            usedDelta: new.usedBytes - old.usedBytes,
            grown: changes.grown,
            shrunk: changes.shrunk,
            unexplained: DiskGrowth.unexplainedBytes(from: old, to: new)
        )
    }

    // MARK: Ukur

    func startScan() { measure(priority: .userInitiated) }

    func cancelScan() { scanTask?.cancel() }

    private func measure(priority: TaskPriority) {
        guard !isScanning else { return }
        isScanning = true
        scannedFolders = 0
        saveError = nil
        let store = store
        scanTask = Task {
            let work = Task.detached(priority: priority) { () -> String? in
                // Tanpa izin penuh, folder terlindungi dilewati supaya macOS
                // tidak memunculkan dialog izin satu per satu.
                let excluded = FullDiskAccess.likelyGranted() == true ? [] : DiskGrowth.protectedFolders()
                let snapshot = DiskGrowth.measure(
                    excluding: excluded,
                    progress: { count in
                        Task { @MainActor in DiskGrowthModel.shared.scannedFolders = count }
                    },
                    isCancelled: { Task.isCancelled }
                )
                guard let snapshot else { return nil }
                do {
                    try store.save(snapshot)
                    return nil
                } catch {
                    return error.localizedDescription
                }
            }
            let failure = await withTaskCancellationHandler { await work.value } onCancel: { work.cancel() }
            saveError = failure
            await reload()
            isScanning = false
        }
    }

    // MARK: Pemantauan

    /// Dipanggil sekali saat launch: cek tiap jam selama Respite berjalan.
    func startMonitoring() {
        guard monitor == nil else { return }
        monitor = Timer.publish(every: 3_600, tolerance: 300, on: .main, in: .common)
            .autoconnect()
            .sink { [weak self] _ in self?.check() }
        // Jangan rebutan disk dengan proses startup.
        DispatchQueue.main.asyncAfter(deadline: .now() + 120) { [weak self] in self?.check() }
    }

    private func check() {
        warnIfLow()
        // Otomatis hanya setelah user pernah mengukur sendiri, dan hanya
        // dengan izin penuh (tanpa itu hasilnya tidak lengkap).
        guard measuresDaily, !isScanning, !ProcessInfo.processInfo.isLowPowerModeEnabled,
              let last = store.dates().last, Date().timeIntervalSince(last) >= 20 * 3_600,
              FullDiskAccess.likelyGranted() == true
        else { return }
        measure(priority: .background)
    }

    private func warnIfLow() {
        let disk = SystemStats.snapshot().disk
        let defaults = UserDefaults.standard
        guard warnsWhenLow, DiskGrowth.shouldWarn(
            availableBytes: disk.availableBytes,
            totalBytes: disk.totalBytes,
            lastWarning: defaults.object(forKey: Self.lastWarningKey) as? Date
        ) else { return }
        defaults.set(Date(), forKey: Self.lastWarningKey)
        Task {
            await loadIfNeeded()
            var body = String(
                format: NSLocalizedString("Sisa %@. Buka Respite → Kenapa Disk Penuh? untuk melihat penyebabnya.", comment: ""),
                ByteFormat.string(from: disk.availableBytes)
            )
            if let top = comparison?.grown.first {
                body = String(
                    format: NSLocalizedString("Sisa %1$@. Yang paling bertambah: %2$@ (+%3$@). Buka Respite → Kenapa Disk Penuh? untuk melihatnya.", comment: ""),
                    ByteFormat.string(from: disk.availableBytes),
                    FolderName.title(top.path),
                    ByteFormat.string(from: top.deltaBytes)
                )
            }
            Notifier.post(title: NSLocalizedString("Disk hampir penuh", comment: ""), body: body)
        }
    }
}

/// Nama folder yang enak dibaca: "respite/target", bukan cuma "target".
enum FolderName {
    private static let generic: Set<String> = [
        "target", "node_modules", ".git", ".build", ".venv", "venv", "Pods", "build", "dist",
        "Cache", "Caches", "Data", "cache", "tmp", "vms", "bin", "lib",
    ]

    static func title(_ path: String) -> String {
        let name = path as NSString
        if path == NSHomeDirectory() { return NSLocalizedString("Folder utama kamu", comment: "") }
        guard generic.contains(name.lastPathComponent) else { return name.lastPathComponent }
        let parent = (name.deletingLastPathComponent as NSString).lastPathComponent
        return parent.isEmpty || parent == "/" ? name.lastPathComponent : parent + "/" + name.lastPathComponent
    }

    static func display(_ path: String) -> String { (path as NSString).abbreviatingWithTildeInPath }

    /// Alat yang bisa membersihkan folder ini.
    static func cleaner(for path: String) -> Module? {
        let parts = Set(path.split(separator: "/").map(String.init))
        let developer: Set<String> = [
            "target", "node_modules", "DerivedData", "CoreSimulator", ".cargo", ".rustup", ".gradle", ".m2",
            ".npm", ".yarn", ".bun", ".pub-cache", ".venv", "venv", "Homebrew", "homebrew", "CocoaPods", "go-build",
        ]
        if !parts.isDisjoint(with: developer) { return .devCacheCleanup }
        let home = NSHomeDirectory()
        if path.hasPrefix(home + "/Library/Caches") || path.hasPrefix(home + "/Library/Logs") { return .smartScan }
        if path == "/Applications" || path.hasPrefix("/Applications/") { return .appUninstaller }
        for folder in ["Downloads", "Movies", "Pictures", "Documents", "Desktop"] where path.hasPrefix(home + "/" + folder) {
            return .largeOldFiles
        }
        return nil
    }
}
