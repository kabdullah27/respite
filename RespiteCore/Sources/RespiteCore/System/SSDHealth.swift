import CNVMeSMART
import Foundation
import IOKit

/// Kondisi satu SSD NVMe dari log SMART standar (NVMe log page 0x02).
/// Baca-saja, tanpa root.
public struct SSDHealth: Sendable, Equatable, Identifiable {
    public enum Condition: Sendable, Equatable {
        /// Tidak ada tanda masalah.
        case healthy
        /// Masih normal, tapi pemakaiannya mendekati umur rancangan (≥ 80%).
        case aging
        /// Ada kesalahan data, kepanasan, atau umur rancangan sudah terlewati.
        case attention
        /// SSD sendiri melaporkan kegagalan — cadangkan data sekarang.
        case failing
    }

    /// Bit "Critical Warning" NVMe.
    public struct Warnings: OptionSet, Sendable, Equatable {
        public let rawValue: UInt8
        public init(rawValue: UInt8) { self.rawValue = rawValue }
        public static let lowSpare = Warnings(rawValue: 1 << 0)
        public static let temperature = Warnings(rawValue: 1 << 1)
        public static let unreliable = Warnings(rawValue: 1 << 2)
        public static let readOnly = Warnings(rawValue: 1 << 3)
        public static let backupFailed = Warnings(rawValue: 1 << 4)
    }

    /// ID registry — unik per SSD selama Mac menyala.
    public let id: UInt64
    public let model: String
    public let isInternal: Bool
    public let warnings: Warnings
    /// `nil` kalau SSD tidak melaporkan suhu yang masuk akal.
    public let temperatureCelsius: Int?
    public let availableSparePercent: Int
    /// Perkiraan pabrik; boleh melewati 100 (SSD belum tentu rusak).
    public let percentageUsed: Int
    public let bytesRead: UInt64
    public let bytesWritten: UInt64
    public let powerCycles: UInt64
    public let powerOnHours: UInt64
    public let unsafeShutdowns: UInt64
    public let mediaErrors: UInt64

    /// Sisa umur rancangan, 0…100.
    public var lifeLeftPercent: Int { max(0, 100 - percentageUsed) }

    public var condition: Condition {
        // Ambang cadangan TIDAK dibandingkan sendiri: SSD Apple melaporkan
        // ambang 99%, jadi cukup percaya bit peringatan dari SSD-nya.
        if !warnings.isDisjoint(with: [.lowSpare, .unreliable, .readOnly, .backupFailed]) { return .failing }
        if warnings.contains(.temperature) || mediaErrors > 0 || percentageUsed >= 100 { return .attention }
        return percentageUsed >= 80 ? .aging : .healthy
    }

    /// Parse log 512 byte (little-endian). `nil` kalau datanya kependekan
    /// atau kosong semua (SSD tidak benar-benar menjawab).
    public init?(id: UInt64, model: String, isInternal: Bool, log: [UInt8]) {
        guard log.count >= 512, log.contains(where: { $0 != 0 }) else { return nil }

        // Counter NVMe 128-bit; jenuh di UInt64.max kalau separuh atas terisi.
        func counter(_ offset: Int) -> UInt64 {
            func word(_ start: Int) -> UInt64 {
                (0..<8).reduce(0) { $0 | UInt64(log[start + $1]) << UInt64($1 * 8) }
            }
            return word(offset + 8) == 0 ? word(offset) : .max
        }
        // Satu "data unit" = 1000 × 512 byte.
        func dataUnits(_ offset: Int) -> UInt64 {
            let (bytes, overflow) = counter(offset).multipliedReportingOverflow(by: 512_000)
            return overflow ? .max : bytes
        }

        self.id = id
        self.model = model
        self.isInternal = isInternal
        warnings = Warnings(rawValue: log[0])
        let celsius = Int(UInt16(log[1]) | UInt16(log[2]) << 8) - 273
        temperatureCelsius = (-40...150).contains(celsius) ? celsius : nil
        availableSparePercent = Int(log[3])
        percentageUsed = Int(log[5])
        bytesRead = dataUnits(32)
        bytesWritten = dataUnits(48)
        powerCycles = counter(112)
        powerOnHours = counter(128)
        unsafeShutdowns = counter(144)
        mediaErrors = counter(160)
    }

    // MARK: Perkiraan

    /// Di atas ini angkanya tidak bermakna — komponen lain lebih dulu menua.
    public static let maxEstimatedYears = 10

    /// Batas BAWAH sisa umur (tahun) dengan pola pakai sejauh ini, dibatasi
    /// `maxEstimatedYears`. SMART membulatkan ke persen utuh, jadi dihitung
    /// seolah pemakaian 1% lebih tinggi. `nil` kalau datanya belum cukup.
    public func minimumYearsLeft(usedSince start: Date, now: Date = Date()) -> Double? {
        let days = now.timeIntervalSince(start) / 86_400
        guard days >= 30, percentageUsed < 100 else { return nil }
        let used = Double(percentageUsed + 1)
        let years = (100 - used) / used * days / 365.25
        return min(max(years, 0), Double(Self.maxEstimatedYears))
    }

    /// Rata-rata byte ditulis per hari sejak `start`.
    public func averageBytesWrittenPerDay(since start: Date, now: Date = Date()) -> UInt64? {
        let days = now.timeIntervalSince(start) / 86_400
        guard days >= 30 else { return nil }
        return UInt64(Double(bytesWritten) / days)
    }

    // MARK: Baca dari sistem

    /// Semua SSD NVMe yang mendukung SMART; SSD bawaan lebih dulu.
    /// Kosong untuk hard disk, SSD SATA, dan kebanyakan SSD USB.
    public static func readAll() -> [SSDHealth] {
        let matching = ["IOPropertyMatch": ["NVMe SMART Capable": true]] as CFDictionary
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, matching, &iterator) == KERN_SUCCESS else { return [] }
        defer { IOObjectRelease(iterator) }

        var drives: [SSDHealth] = []
        while case let service = IOIteratorNext(iterator), service != 0 {
            defer { IOObjectRelease(service) }
            var log = [UInt8](repeating: 0, count: Int(RESPITE_NVME_SMART_LENGTH))
            guard respite_nvme_read_smart(service, &log) == kIOReturnSuccess else { continue }
            var id: UInt64 = 0
            IORegistryEntryGetRegistryEntryID(service, &id)
            let model = property("Model Number", of: service)?.trimmingCharacters(in: .whitespacesAndNewlines)
            if let drive = SSDHealth(
                id: id,
                model: model.flatMap { $0.isEmpty ? nil : $0 } ?? "SSD",
                isInternal: property("Physical Interconnect Location", of: service) == "Internal",
                log: log
            ) {
                drives.append(drive)
            }
        }
        return drives.sorted { ($0.isInternal ? 0 : 1, $0.model) < ($1.isInternal ? 0 : 1, $1.model) }
    }

    /// Kapan Mac ini disiapkan (Setup Assistant selesai). Kalau Mac pernah
    /// dihapus total, tanggalnya lebih baru dari umur asli SSD — perkiraan
    /// sisa umur jadi lebih rendah, bukan berlebihan.
    public static func macSetupDate() -> Date? {
        let attributes = try? FileManager.default.attributesOfItem(atPath: "/private/var/db/.AppleSetupDone")
        return attributes?[.creationDate] as? Date
    }

    /// Properti di node itu sendiri atau induknya (controller).
    private static func property(_ key: String, of service: io_service_t) -> String? {
        IORegistryEntrySearchCFProperty(
            service, kIOServicePlane, key as CFString, kCFAllocatorDefault,
            IOOptionBits(kIORegistryIterateRecursively | kIORegistryIterateParents)
        ) as? String
    }
}
