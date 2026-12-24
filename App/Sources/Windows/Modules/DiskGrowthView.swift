import SwiftUI
import AppKit
import RespiteCore
import DesignKit

/// "Kenapa Disk Penuh?": apa yang bertambah sejak catatan sebelumnya, dan
/// folder terbesar saat ini. Baca-saja — pembersihan ada di alat masing-masing.
struct DiskGrowthView: View {
    @ObservedObject private var model = DiskGrowthModel.shared

    private static let visibleRows = 10

    var body: some View {
        VStack(alignment: .leading, spacing: DKSpacing.lg) {
            if model.isScanning {
                ToolProgressCard(
                    title: NSLocalizedString("Mengukur folder…", comment: ""),
                    detail: String(
                        format: NSLocalizedString("%@ folder dicek. Kamu boleh pindah ke alat lain.", comment: ""),
                        model.scannedFolders.formatted()
                    ),
                    onStop: model.cancelScan
                )
            }
            if let saveError = model.saveError {
                Label(saveError, systemImage: "exclamationmark.triangle")
                    .font(.callout)
                    .foregroundColor(DKColor.attention)
            }
            if let latest = model.latest {
                results(latest)
            } else if model.isLoaded, !model.isScanning {
                ToolStartCard(
                    headline: NSLocalizedString("Cari tahu apa yang memenuhi disk", comment: ""),
                    points: [
                        NSLocalizedString("Hasil pertama langsung menunjukkan folder terbesar.", comment: ""),
                        NSLocalizedString("Setelah itu ukurannya dicatat tiap hari, jadi kelihatan apa yang bertambah.", comment: ""),
                        NSLocalizedString("Hanya membaca ukuran. Tidak ada yang dihapus, dan catatannya tetap di Mac kamu.", comment: ""),
                    ],
                    buttonTitle: NSLocalizedString("Ukur sekarang", comment: ""),
                    action: model.startScan
                )
            }
        }
        .task { await model.loadIfNeeded() }
    }

    @ViewBuilder
    private func results(_ latest: DiskSnapshot) -> some View {
        if let comparison = model.comparison {
            comparisonCard(comparison, latest: latest)
            if !comparison.grown.isEmpty {
                section(NSLocalizedString("Yang bertambah", comment: ""), rows: comparison.grown, showsDelta: true)
            }
            if !comparison.shrunk.isEmpty {
                section(NSLocalizedString("Yang berkurang", comment: ""), rows: comparison.shrunk, showsDelta: true)
            }
        } else {
            firstMeasurementCard(latest)
        }
        if !model.largest.isEmpty {
            section(NSLocalizedString("Folder terbesar saat ini", comment: ""), rows: model.largest, showsDelta: false)
            let unmeasured = DiskGrowth.unmeasuredBytes(in: latest)
            if unmeasured >= 1_000_000_000 {
                Text(String(
                    format: NSLocalizedString("%@ lagi terpakai di luar folder yang diukur: sistem macOS, snapshot Time Machine, dan folder yang tidak bisa dibaca.", comment: ""),
                    ByteFormat.string(from: unmeasured)
                ))
                .font(.callout)
                .foregroundColor(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                if FullDiskAccess.likelyGranted() != true {
                    Label(NSLocalizedString("Izinkan File Access supaya folder seperti Foto, Pesan, dan data aplikasi ikut diukur.", comment: ""), systemImage: "lock")
                        .font(.callout)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        automaticCard
        details(latest)
    }

    // MARK: Ringkasan

    private func comparisonCard(_ comparison: DiskGrowthModel.Comparison, latest: DiskSnapshot) -> some View {
        let isSmall = abs(comparison.usedDelta) < DiskGrowth.minimumChangeBytes
        let grew = comparison.usedDelta > 0
        let amount = ByteFormat.string(from: abs(comparison.usedDelta))
        let headline = isSmall
            ? NSLocalizedString("Pemakaian disk hampir tidak berubah", comment: "")
            : String(
                format: grew
                    ? NSLocalizedString("Pemakaian disk bertambah %@", comment: "")
                    : NSLocalizedString("Pemakaian disk berkurang %@", comment: ""),
                amount
            )
        return ToolCard {
            HStack(alignment: .top, spacing: DKSpacing.md) {
                Image(systemName: isSmall ? "equal.circle.fill" : grew ? "arrow.up.circle.fill" : "arrow.down.circle.fill")
                    .font(.system(size: 30))
                    .foregroundStyle(grew && !isSmall ? DKColor.attention : Color.respite)
                VStack(alignment: .leading, spacing: 2) {
                    Text(headline)
                        .font(.title2.weight(.semibold))
                        .monospacedDigit()
                        .fixedSize(horizontal: false, vertical: true)
                    Text(measuredText(latest))
                        .font(.callout)
                        .foregroundColor(.secondary)
                }
                Spacer()
                measureButton
            }
            if model.baselines.count > 1 {
                Picker(NSLocalizedString("Bandingkan dengan", comment: ""), selection: Binding(
                    get: { comparison.baselineDate },
                    set: { date in Task { await model.compare(with: date) } }
                )) {
                    ForEach(model.baselines, id: \.self) { Text(baselineText($0)).tag($0) }
                }
                .pickerStyle(.menu)
                .fixedSize()
            } else {
                Text(String(
                    format: NSLocalizedString("Dibandingkan dengan catatan %@.", comment: ""),
                    baselineText(comparison.baselineDate)
                ))
                .font(.callout)
                .foregroundColor(.secondary)
            }
            if abs(comparison.unexplained) >= 1_000_000_000 {
                Text(String(
                    format: comparison.unexplained > 0
                        ? NSLocalizedString("%@ lainnya bertambah di luar folder yang diukur, misalnya file sistem atau snapshot Time Machine.", comment: "")
                        : NSLocalizedString("%@ lainnya berkurang di luar folder yang diukur, misalnya file sistem atau snapshot Time Machine.", comment: ""),
                    ByteFormat.string(from: abs(comparison.unexplained))
                ))
                .font(.callout)
                .foregroundColor(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func firstMeasurementCard(_ latest: DiskSnapshot) -> some View {
        ToolCard {
            HStack(alignment: .top, spacing: DKSpacing.md) {
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 26))
                    .foregroundStyle(Color.respite)
                VStack(alignment: .leading, spacing: DKSpacing.xs) {
                    Text(NSLocalizedString("Catatan pertama tersimpan", comment: ""))
                        .font(.title3.weight(.semibold))
                    Text(NSLocalizedString("Ukur lagi besok atau minggu depan untuk melihat apa yang bertambah. Sementara itu, ini folder terbesarnya.", comment: ""))
                        .font(.callout)
                        .foregroundColor(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Text(measuredText(latest))
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
                Spacer()
                measureButton
            }
        }
    }

    private var measureButton: some View {
        Button(action: model.startScan) {
            Label(NSLocalizedString("Ukur lagi", comment: ""), systemImage: "arrow.clockwise")
        }
        .controlSize(.small)
        .disabled(model.isScanning)
    }

    private func measuredText(_ snapshot: DiskSnapshot) -> String {
        String(format: NSLocalizedString("Terakhir diukur %@", comment: ""), FriendlyDate.string(snapshot.date))
    }

    private func baselineText(_ date: Date) -> String {
        "\(FriendlyDate.string(date)) (\(date.formatted(date: .abbreviated, time: .shortened)))"
    }

    // MARK: Daftar

    private func section(_ title: String, rows: [FolderChange], showsDelta: Bool) -> some View {
        VStack(alignment: .leading, spacing: DKSpacing.sm) {
            Text(title).font(.headline)
            ForEach(rows.prefix(Self.visibleRows)) { row($0, showsDelta: showsDelta) }
        }
    }

    private func row(_ change: FolderChange, showsDelta: Bool) -> some View {
        HStack(spacing: DKSpacing.md) {
            VStack(alignment: .leading, spacing: 2) {
                Text(FolderName.title(change.path))
                    .font(.callout.weight(.medium))
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text(FolderName.display(change.path))
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Spacer(minLength: DKSpacing.sm)
            VStack(alignment: .trailing, spacing: 2) {
                if showsDelta {
                    Text((change.deltaBytes > 0 ? "+" : "−") + ByteFormat.string(from: abs(change.deltaBytes)))
                        .font(.dkData(13))
                        .foregroundColor(change.deltaBytes > 0 ? DKColor.attention : Color.respite)
                    Text(String(
                        format: NSLocalizedString("sekarang %@", comment: ""),
                        ByteFormat.string(from: change.currentBytes)
                    ))
                    .font(.caption)
                    .foregroundColor(.secondary)
                } else {
                    Text(ByteFormat.string(from: change.currentBytes)).font(.dkData(13))
                }
            }
            if change.deltaBytes > 0, let module = FolderName.cleaner(for: change.path) {
                Button(module.title) { RespiteApp.openMainWindow(to: module) }
                    .controlSize(.small)
                    .help(NSLocalizedString("Buka alat yang bisa membersihkan ini", comment: ""))
            }
            Button {
                NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: change.path)])
            } label: {
                Image(systemName: "folder")
            }
            .buttonStyle(.plain)
            .foregroundColor(.secondary)
            .help(NSLocalizedString("Tampilkan di Finder", comment: ""))
            .accessibilityLabel(NSLocalizedString("Tampilkan di Finder", comment: ""))
            .disabled(change.currentBytes == 0)
        }
        .padding(DKSpacing.md)
        .background(DKColor.surfaceSecondary)
        .clipShape(RoundedRectangle(cornerRadius: DKRadius.card))
    }

    // MARK: Otomatis & detail

    private var automaticCard: some View {
        ToolCard {
            Toggle(NSLocalizedString("Ukur otomatis sekali sehari", comment: ""), isOn: $model.measuresDaily)
            Text(NSLocalizedString("Berjalan pelan di belakang selama Respite terbuka. Butuh izin File Access, dan berhenti sementara saat Mode Daya Rendah.", comment: ""))
                .font(.caption)
                .foregroundColor(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Toggle(NSLocalizedString("Ingatkan saya kalau disk hampir penuh", comment: ""), isOn: $model.warnsWhenLow)
            Text(NSLocalizedString("Maksimal satu notifikasi sehari. Tidak ada yang dihapus otomatis.", comment: ""))
                .font(.caption)
                .foregroundColor(.secondary)
        }
    }

    private func details(_ latest: DiskSnapshot) -> some View {
        ToolDetails {
            Text(NSLocalizedString("Perubahan di bawah 200 MB tidak ditampilkan. Ukuran yang dipakai adalah ruang disk sebenarnya, jadi file iCloud yang belum diunduh tidak dihitung.", comment: ""))
                .fixedSize(horizontal: false, vertical: true)
            Text(NSLocalizedString("Catatan harian disimpan 14 hari, lalu satu per minggu sampai 90 hari. Semuanya hanya di Mac ini.", comment: ""))
                .fixedSize(horizontal: false, vertical: true)
            if !latest.skipped.isEmpty {
                Text(String(
                    format: NSLocalizedString("%d folder tidak bisa dibaca dan dilewati. Sebagian memang dikunci macOS; sisanya terbuka kalau File Access diizinkan.", comment: ""),
                    latest.skipped.count
                ))
                .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}
