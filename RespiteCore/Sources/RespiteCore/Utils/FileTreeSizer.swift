import Foundation

/// Ukuran total satu path (file = ukurannya, folder = jumlah seluruh isi).
/// Dipakai AppCatalog & LeftoverScanner; SmartScanner punya versi streaming
/// sendiri (nggak nyimpen tree, beda kebutuhan).
public enum FileTreeSizer {
    public static func size(of url: URL) -> Int64 {
        sizeAndLatestModified(of: url).sizeBytes
    }

    /// Ukuran total + tanggal modifikasi TERBARU dari isi (bukan mtime folder
    /// sendiri — folder baru dibikin bisa "keliatan baru" padahal isinya lama).
    static func sizeAndLatestModified(of url: URL) -> (sizeBytes: Int64, lastModified: Date) {
        let fm = FileManager.default
        var isDirectory: ObjCBool = false
        guard fm.fileExists(atPath: url.path, isDirectory: &isDirectory) else {
            return (0, .distantPast)
        }
        guard isDirectory.boolValue else {
            let values = try? url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
            return (
                Int64(values?.fileSize ?? 0),
                values?.contentModificationDate ?? .distantPast
            )
        }
        guard let enumerator = fm.enumerator(
            at: url,
            includingPropertiesForKeys: [.fileSizeKey, .contentModificationDateKey, .isRegularFileKey],
            options: []
        ) else { return (0, .distantPast) }

        var total: Int64 = 0
        var latest = Date.distantPast
        while let item = enumerator.nextObject() {
            guard
                let fileURL = item as? URL,
                let values = try? fileURL.resourceValues(
                    forKeys: [.fileSizeKey, .contentModificationDateKey, .isRegularFileKey]
                ),
                values.isRegularFile == true
            else { continue }
            total += Int64(values.fileSize ?? 0)
            if let date = values.contentModificationDate, date > latest {
                latest = date
            }
        }
        return (total, latest)
    }

    /// Ruang disk yang BENAR-BENAR terpakai: ukuran teralokasi, dan file
    /// hard-link (beberapa path → data sama, umum di `target/` Cargo) hanya
    /// dihitung sekali. Lebih jujur untuk angka "ruang yang dibebaskan".
    public static func allocatedSize(of url: URL) -> Int64 {
        var seen = Set<Data>()
        return allocatedSize(of: url, seen: &seen)
    }

    static func allocatedSize(of url: URL, seen: inout Set<Data>) -> Int64 {
        let keys: Set<URLResourceKey> = [
            .totalFileAllocatedSizeKey, .fileAllocatedSizeKey, .isRegularFileKey,
            .isDirectoryKey, .linkCountKey, .fileResourceIdentifierKey,
        ]
        func size(_ item: URL) -> Int64 {
            guard let values = try? item.resourceValues(forKeys: keys), values.isRegularFile == true else { return 0 }
            if (values.linkCount ?? 1) > 1, let id = values.fileResourceIdentifier as? Data {
                guard seen.insert(id).inserted else { return 0 }
            }
            return Int64(values.totalFileAllocatedSize ?? values.fileAllocatedSize ?? 0)
        }
        guard (try? url.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true else {
            return size(url)
        }
        guard let enumerator = FileManager.default.enumerator(
            at: url, includingPropertiesForKeys: Array(keys), options: []
        ) else { return 0 }
        var total: Int64 = 0
        while let item = enumerator.nextObject() as? URL {
            total += autoreleasepool { size(item) }
        }
        return total
    }
}
