import SwiftUI
import RespiteCore
import DesignKit

/// "Umur SSD": sisa umur rancangan, total data ditulis, dan tanda kerusakan
/// dari log SMART. 100% baca-saja, tanpa password.
struct SSDHealthView: View {
    /// `nil` = belum selesai dibaca.
    @State private var drives: [SSDHealth]?
    @State private var setupDate: Date?

    var body: some View {
        VStack(alignment: .leading, spacing: DKSpacing.lg) {
            if let drives {
                if drives.isEmpty {
                    ToolEmptyResult(
                        title: NSLocalizedString("Kondisi SSD tidak bisa dibaca", comment: ""),
                        message: NSLocalizedString("Penyimpanan Mac ini tidak membagikan data umurnya. Ini biasa untuk hard disk, SSD model lama, dan mesin virtual.", comment: ""),
                        onRescan: { Task { await load() } }
                    )
                } else {
                    ForEach(drives) { drive in
                        statusCard(drive)
                        checksSection(drive)
                        technicalDetails(drive)
                    }
                }
            } else {
                ToolProgressCard(title: NSLocalizedString("Membaca kondisi SSD…", comment: ""), detail: " ")
            }
        }
        .task { await load() }
    }

    private func load() async {
        let result = await Task.detached(priority: .userInitiated) {
            (SSDHealth.readAll(), SSDHealth.macSetupDate())
        }.value
        drives = result.0
        setupDate = result.1
    }

    // MARK: Status

    private func statusCard(_ drive: SSDHealth) -> some View {
        let status = status(drive.condition)
        return ToolCard {
            HStack(spacing: DKSpacing.md) {
                Image(systemName: status.symbol)
                    .font(.system(size: 30))
                    .foregroundStyle(status.color)
                VStack(alignment: .leading, spacing: 2) {
                    Text(status.headline)
                        .font(.title2.weight(.semibold))
                    Text(String(
                        format: NSLocalizedString("Sisa umur %d%%", comment: ""),
                        drive.lifeLeftPercent
                    ))
                    .font(.callout)
                    .foregroundColor(.secondary)
                    .monospacedDigit()
                }
                Spacer()
                if !drive.isInternal {
                    StatusPill(NSLocalizedString("SSD eksternal", comment: ""), color: .secondary)
                }
            }
            UsageBar(fraction: Double(drive.lifeLeftPercent) / 100, color: status.color)
            Text(status.advice)
                .font(.callout)
                .foregroundColor(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if let estimate = estimateText(drive) {
                Label(estimate, systemImage: "calendar")
                    .font(.callout)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .accessibilityElement(children: .combine)
    }

    private func status(_ condition: SSDHealth.Condition) -> (headline: String, advice: String, color: Color, symbol: String) {
        switch condition {
        case .healthy:
            return (
                NSLocalizedString("SSD sehat", comment: ""),
                NSLocalizedString("Tidak ada tanda kerusakan. Pakai seperti biasa.", comment: ""),
                Color.respite, "checkmark.seal.fill"
            )
        case .aging:
            return (
                NSLocalizedString("SSD mulai menua", comment: ""),
                NSLocalizedString("Masih bekerja normal, tapi umur rancangannya hampir habis. Pastikan kamu rutin mencadangkan data.", comment: ""),
                DKColor.attention, "exclamationmark.triangle.fill"
            )
        case .attention:
            return (
                NSLocalizedString("SSD perlu diperhatikan", comment: ""),
                NSLocalizedString("SSD masih bisa dipakai, tapi ada hal yang tidak biasa di daftar di bawah. Cadangkan data penting kamu.", comment: ""),
                DKColor.attention, "exclamationmark.triangle.fill"
            )
        case .failing:
            return (
                NSLocalizedString("SSD bermasalah — cadangkan data sekarang", comment: ""),
                NSLocalizedString("SSD melaporkan kerusakan dan bisa berhenti bekerja kapan saja. Salin data penting sekarang, lalu bawa ke servis.", comment: ""),
                DKColor.irreversible, "exclamationmark.octagon.fill"
            )
        }
    }

    /// Hanya untuk SSD bawaan yang sehat/menua — tanggal penyiapan Mac tidak
    /// berarti apa-apa untuk SSD eksternal, dan SSD bermasalah tidak bisa diprediksi.
    private func estimateText(_ drive: SSDHealth) -> String? {
        guard drive.isInternal, drive.condition == .healthy || drive.condition == .aging,
              let setupDate, let years = drive.minimumYearsLeft(usedSince: setupDate)
        else { return nil }
        if years >= Double(SSDHealth.maxEstimatedYears) {
            return String(
                format: NSLocalizedString("Dengan pola pakai kamu sejauh ini, perkiraannya cukup untuk lebih dari %d tahun lagi.", comment: ""),
                SSDHealth.maxEstimatedYears
            )
        }
        guard years >= 1 else {
            return NSLocalizedString("Dengan pola pakai kamu sejauh ini, umur rancangannya bisa habis dalam waktu sekitar setahun.", comment: "")
        }
        return String(
            format: NSLocalizedString("Dengan pola pakai kamu sejauh ini, perkiraannya cukup untuk sekitar %.0f tahun lagi.", comment: ""),
            years.rounded(.down)
        )
    }

    // MARK: Yang diperiksa

    private func checksSection(_ drive: SSDHealth) -> some View {
        VStack(alignment: .leading, spacing: DKSpacing.md) {
            Text(NSLocalizedString("Yang diperiksa", comment: ""))
                .font(.headline)
            checkRow(
                NSLocalizedString("Total data ditulis", comment: ""),
                value: writtenText(drive)
            )
            checkRow(
                NSLocalizedString("Kesalahan data", comment: ""),
                value: drive.mediaErrors == 0
                    ? NSLocalizedString("Tidak ada", comment: "")
                    : drive.mediaErrors.formatted(),
                isWarning: drive.mediaErrors > 0
            )
            checkRow(
                NSLocalizedString("Sel cadangan tersisa", comment: ""),
                value: "\(drive.availableSparePercent)%",
                isWarning: drive.warnings.contains(.lowSpare)
            )
            if let celsius = drive.temperatureCelsius {
                checkRow(
                    NSLocalizedString("Suhu SSD", comment: ""),
                    value: "\(celsius) °C",
                    isWarning: drive.warnings.contains(.temperature)
                )
            }
            if drive.warnings.contains(.readOnly) {
                checkRow(
                    NSLocalizedString("Mode baca-saja", comment: ""),
                    value: NSLocalizedString("Aktif — SSD menolak data baru", comment: ""),
                    isWarning: true
                )
            }
        }
    }

    private func writtenText(_ drive: SSDHealth) -> String {
        let total = ByteFormat.string(from: drive.bytesWritten)
        guard drive.isInternal, let setupDate,
              let daily = drive.averageBytesWrittenPerDay(since: setupDate)
        else { return total }
        return String(
            format: NSLocalizedString("%1$@ (±%2$@ per hari)", comment: ""),
            total, ByteFormat.string(from: daily)
        )
    }

    private func checkRow(_ label: String, value: String, isWarning: Bool = false) -> some View {
        HStack {
            Text(label).font(.callout)
            Spacer()
            if isWarning {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(DKColor.attention)
                    .accessibilityLabel(NSLocalizedString("Perlu perhatian", comment: ""))
            }
            Text(value)
                .font(.callout)
                .foregroundColor(isWarning ? DKColor.attention : .secondary)
                .monospacedDigit()
        }
        .accessibilityElement(children: .combine)
    }

    // MARK: Detail teknis

    private func technicalDetails(_ drive: SSDHealth) -> some View {
        ToolDetails {
            detailRow(NSLocalizedString("Model", comment: ""), drive.model)
            detailRow(NSLocalizedString("Umur terpakai (Percentage Used)", comment: ""), "\(drive.percentageUsed)%")
            detailRow(NSLocalizedString("Total data dibaca", comment: ""), ByteFormat.string(from: drive.bytesRead))
            detailRow(NSLocalizedString("Jam aktif", comment: ""), drive.powerOnHours.formatted())
            detailRow(NSLocalizedString("Berapa kali dinyalakan", comment: ""), drive.powerCycles.formatted())
            detailRow(NSLocalizedString("Mati mendadak", comment: ""), drive.unsafeShutdowns.formatted())
            Text(NSLocalizedString("Sisa umur dihitung dari angka pabrik, bukan batas pasti: banyak SSD tetap bekerja setelah 0%. Jam aktif hanya menghitung saat SSD bekerja, jadi lebih kecil dari umur Mac.", comment: ""))
                .fixedSize(horizontal: false, vertical: true)
            if drive.isInternal, let setupDate {
                Text(String(
                    format: NSLocalizedString("Perkiraan tahun dan rata-rata per hari dihitung sejak Mac disiapkan (%@). Kalau Mac pernah dihapus total atau dibeli bekas, pemakaian per hari terlihat lebih besar dari aslinya.", comment: ""),
                    setupDate.formatted(date: .abbreviated, time: .omitted)
                ))
                .fixedSize(horizontal: false, vertical: true)
            }
            Text(NSLocalizedString("Data diambil langsung dari log SMART NVMe milik SSD. Baca-saja, tidak perlu password.", comment: ""))
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func detailRow(_ label: String, _ value: String) -> some View {
        HStack {
            Text(label)
            Spacer()
            Text(value).monospacedDigit().textSelection(.enabled)
        }
    }
}
