import SwiftUI
import AppKit
import RespiteCore
import DesignKit

/// DNS: server DNS yang dipakai Mac (per jaringan + khusus domain/VPN) dan
/// tombol flush cache DNS (butuh password admin).
struct DNSView: View {
    private enum FlushState: Equatable {
        case idle
        case running
        case done(Date)
        case failed(String)
    }

    @State private var resolvers: [DNSInfo.Resolver]?
    @State private var interfaceNames: [String: String] = [:]
    @State private var isLoading = true
    @State private var flushState: FlushState = .idle

    /// Satu domain yang dicek: hasil terbaru + hasil sebelum flush terakhir.
    private struct Check: Identifiable, Equatable {
        let host: String
        var result: DNSInfo.Lookup?
        var beforeFlush: [String]?
        var isRunning = false
        var id: String { host }
    }

    @State private var domainInput = ""
    @State private var checks: [Check] = []
    @State private var inputError: String?

    private static let networkSettingsURL = URL(string: "x-apple.systempreferences:com.apple.Network-Settings.extension")!

    private var mainResolvers: [DNSInfo.Resolver] { (resolvers ?? []).filter { $0.domain == nil } }
    private var domainResolvers: [DNSInfo.Resolver] { (resolvers ?? []).filter { $0.domain != nil } }

    var body: some View {
        VStack(alignment: .leading, spacing: DKSpacing.lg) {
            if isLoading {
                ToolProgressCard(title: NSLocalizedString("Membaca pengaturan DNS…", comment: ""), detail: " ")
            } else if resolvers == nil {
                ToolEmptyResult(
                    title: NSLocalizedString("Pengaturan DNS tidak bisa dibaca", comment: ""),
                    message: NSLocalizedString("Coba lagi sebentar lagi.", comment: ""),
                    onRescan: { Task { await load() } }
                )
            } else {
                summaryCard
                if !mainResolvers.isEmpty { mainSection }
                if !domainResolvers.isEmpty { domainSection }
            }
            checkCard
            flushCard
            details
        }
        .task { await load() }
    }

    // MARK: Ringkasan

    private var summaryCard: some View {
        ToolCard {
            HStack(spacing: DKSpacing.md) {
                Image(systemName: mainResolvers.isEmpty ? "wifi.exclamationmark" : "network")
                    .font(.system(size: 26))
                    .foregroundStyle(mainResolvers.isEmpty ? DKColor.attention : Color.respite)
                VStack(alignment: .leading, spacing: 2) {
                    Text(headline)
                        .font(.title3.weight(.semibold))
                        .fixedSize(horizontal: false, vertical: true)
                    Text(NSLocalizedString("DNS mengubah nama situs (mis. apple.com) menjadi alamat yang bisa dihubungi Mac.", comment: ""))
                        .font(.callout)
                        .foregroundColor(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer()
                Button {
                    Task { await load() }
                } label: {
                    Label(NSLocalizedString("Segarkan", comment: ""), systemImage: "arrow.clockwise")
                }
                .controlSize(.small)
            }
        }
    }

    private var headline: String {
        guard let first = mainResolvers.first?.nameservers.first else {
            return NSLocalizedString("Tidak ada server DNS — Mac sepertinya tidak terhubung ke jaringan.", comment: "")
        }
        return String(
            format: NSLocalizedString("Mac kamu memakai DNS dari %@", comment: ""),
            providerName(first)
        )
    }

    // MARK: Daftar server

    private var mainSection: some View {
        VStack(alignment: .leading, spacing: DKSpacing.sm) {
            Text(NSLocalizedString("Server DNS yang dipakai", comment: ""))
                .font(.headline)
            ForEach(mainResolvers) { resolver in
                resolverCard(resolver, title: interfaceTitle(resolver))
            }
        }
    }

    private var domainSection: some View {
        VStack(alignment: .leading, spacing: DKSpacing.sm) {
            Text(NSLocalizedString("DNS khusus domain", comment: ""))
                .font(.headline)
            Text(NSLocalizedString("Biasanya dari VPN atau jaringan kantor: alamat di domain ini ditanyakan ke server khusus.", comment: ""))
                .font(.callout)
                .foregroundColor(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            ForEach(domainResolvers) { resolver in
                resolverCard(resolver, title: resolver.domain ?? "")
            }
        }
    }

    private func resolverCard(_ resolver: DNSInfo.Resolver, title: String) -> some View {
        VStack(alignment: .leading, spacing: DKSpacing.sm) {
            Text(title).font(.callout.weight(.semibold))
            ForEach(resolver.nameservers, id: \.self) { address in
                HStack(spacing: DKSpacing.md) {
                    Text(address)
                        .font(.dkData(13))
                        .textSelection(.enabled)
                    Spacer()
                    StatusPill(providerName(address), color: providerColor(address))
                }
                .contextMenu {
                    Button(NSLocalizedString("Salin alamat", comment: "")) {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(address, forType: .string)
                    }
                }
            }
            if !resolver.searchDomains.isEmpty {
                Text(String(
                    format: NSLocalizedString("Domain pencarian: %@", comment: ""),
                    resolver.searchDomains.joined(separator: ", ")
                ))
                .font(.caption)
                .foregroundColor(.secondary)
            }
        }
        .padding(DKSpacing.md)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(DKColor.surfaceSecondary)
        .clipShape(RoundedRectangle(cornerRadius: DKRadius.card))
    }

    private func interfaceTitle(_ resolver: DNSInfo.Resolver) -> String {
        guard let bsd = resolver.interface else { return NSLocalizedString("Semua jaringan", comment: "") }
        if let name = interfaceNames[bsd] { return "\(name) (\(bsd))" }
        return bsd
    }

    private func providerName(_ address: String) -> String {
        switch DNSInfo.provider(for: address) {
        case .localNetwork: return NSLocalizedString("Router / jaringan lokal", comment: "")
        case .unknown: return NSLocalizedString("Penyedia lain", comment: "")
        case let known: return known.rawValue
        }
    }

    private func providerColor(_ address: String) -> Color {
        switch DNSInfo.provider(for: address) {
        case .localNetwork: return .secondary
        case .unknown: return DKColor.attention
        default: return Color.respite
        }
    }

    // MARK: Cek domain

    private var checkCard: some View {
        ToolCard {
            Text(NSLocalizedString("Cek domain", comment: ""))
                .font(.title3.weight(.semibold))
            Text(NSLocalizedString("Lihat alamat IP yang dipakai Mac untuk sebuah situs saat ini. Setelah cache DNS dibersihkan, domain di daftar ini dicek ulang otomatis supaya kelihatan apakah alamatnya berubah.", comment: ""))
                .font(.callout)
                .foregroundColor(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: DKSpacing.sm) {
                TextField(NSLocalizedString("mis. example.com", comment: ""), text: $domainInput)
                    .textFieldStyle(.roundedBorder)
                    .frame(maxWidth: 320)
                    .onSubmit(addCheck)
                Button(NSLocalizedString("Cek", comment: ""), action: addCheck)
                    .disabled(domainInput.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            if let inputError {
                Text(inputError)
                    .font(.caption)
                    .foregroundColor(DKColor.attention)
            }
            ForEach(checks) { check in
                checkRow(check)
            }
        }
    }

    private func checkRow(_ check: Check) -> some View {
        HStack(alignment: .top, spacing: DKSpacing.md) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: DKSpacing.sm) {
                    Text(check.host).font(.callout.weight(.semibold))
                    if let badge = changeBadge(check) {
                        StatusPill(badge.text, color: badge.color)
                    }
                }
                if check.isRunning {
                    Text(NSLocalizedString("Mengecek…", comment: ""))
                        .font(.caption)
                        .foregroundColor(.secondary)
                } else if let result = check.result {
                    if let failure = result.failure {
                        Text(failure)
                            .font(.caption)
                            .foregroundColor(DKColor.attention)
                    } else {
                        Text(result.addresses.joined(separator: "\n"))
                            .font(.dkData(12))
                            .textSelection(.enabled)
                    }
                    if let before = check.beforeFlush, before != result.addresses {
                        Text(String(
                            format: NSLocalizedString("Sebelum dibersihkan: %@", comment: ""),
                            before.isEmpty ? "—" : before.joined(separator: ", ")
                        ))
                        .font(.caption)
                        .foregroundColor(.secondary)
                    }
                }
            }
            Spacer()
            if let result = check.result, !check.isRunning {
                Text(String(format: NSLocalizedString("%d ms", comment: ""), Int(result.duration * 1000)))
                    .font(.dkData(11))
                    .foregroundColor(.secondary)
            }
            Button {
                runCheck(check.host)
            } label: {
                Image(systemName: "arrow.clockwise")
            }
            .buttonStyle(.plain)
            .foregroundColor(.secondary)
            .help(NSLocalizedString("Cek lagi", comment: ""))
            Button {
                checks.removeAll { $0.host == check.host }
            } label: {
                Image(systemName: "xmark")
            }
            .buttonStyle(.plain)
            .foregroundColor(.secondary)
            .help(NSLocalizedString("Hapus dari daftar", comment: ""))
        }
        .padding(DKSpacing.sm)
        .background(Color.primary.opacity(0.04))
        .clipShape(RoundedRectangle(cornerRadius: DKRadius.control))
    }

    /// Setelah flush: alamatnya berubah atau tetap?
    private func changeBadge(_ check: Check) -> (text: String, color: Color)? {
        guard let before = check.beforeFlush, let after = check.result?.addresses, !check.isRunning else { return nil }
        return Set(before) == Set(after)
            ? (NSLocalizedString("Sama", comment: ""), .secondary)
            : (NSLocalizedString("Alamat berubah", comment: ""), Color.respite)
    }

    private func addCheck() {
        guard let host = DNSInfo.normalizedHost(domainInput) else {
            inputError = NSLocalizedString("Itu bukan nama domain yang valid.", comment: "")
            return
        }
        inputError = nil
        domainInput = ""
        if !checks.contains(where: { $0.host == host }) {
            checks.insert(Check(host: host), at: 0)
        }
        runCheck(host)
    }

    private func runCheck(_ host: String, rememberPrevious: Bool = false) {
        guard let index = checks.firstIndex(where: { $0.host == host }) else { return }
        if rememberPrevious {
            checks[index].beforeFlush = checks[index].result?.addresses ?? []
        } else {
            checks[index].beforeFlush = nil
        }
        checks[index].isRunning = true
        Task {
            let result = await Task.detached(priority: .userInitiated) { DNSInfo.lookup(host) }.value
            guard let i = checks.firstIndex(where: { $0.host == host }) else { return }
            checks[i].result = result
            checks[i].isRunning = false
        }
    }

    // MARK: Flush

    private var flushCard: some View {
        ToolCard {
            Text(NSLocalizedString("Bersihkan cache DNS", comment: ""))
                .font(.title3.weight(.semibold))
            Text(NSLocalizedString("Pakai ini kalau situs tidak bisa dibuka atau masih mengarah ke alamat lama — misalnya setelah ganti DNS, VPN, atau mengubah domain. Aman: Mac langsung mengambil alamat terbaru.", comment: ""))
                .font(.callout)
                .foregroundColor(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: DKSpacing.md) {
                Button {
                    flush()
                } label: {
                    Label(NSLocalizedString("Bersihkan cache DNS", comment: ""), systemImage: "arrow.triangle.2.circlepath")
                        .frame(minWidth: 180)
                }
                .controlSize(.large)
                .buttonStyle(.borderedProminent)
                .tint(Color.respite)
                .disabled(flushState == .running)
                flushStatus
            }
            Text(NSLocalizedString("macOS akan meminta password kamu — hanya admin yang boleh mengosongkan cache DNS.", comment: ""))
                .font(.caption)
                .foregroundColor(.secondary)
        }
    }

    @ViewBuilder
    private var flushStatus: some View {
        switch flushState {
        case .idle:
            EmptyView()
        case .running:
            HStack(spacing: DKSpacing.sm) {
                ProgressView().controlSize(.small)
                Text(NSLocalizedString("Menunggu password…", comment: ""))
                    .font(.callout)
                    .foregroundColor(.secondary)
            }
        case .done(let date):
            Label(
                String(
                    format: NSLocalizedString("Cache DNS dibersihkan %@", comment: ""),
                    FriendlyDate.string(date)
                ),
                systemImage: "checkmark.circle.fill"
            )
            .font(.callout)
            .foregroundStyle(Color.respite)
        case .failed(let message):
            Label(message, systemImage: "exclamationmark.triangle")
                .font(.callout)
                .foregroundColor(DKColor.attention)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var details: some View {
        ToolDetails {
            Text(NSLocalizedString("Untuk mengganti server DNS: Pengaturan Sistem → Jaringan → pilih jaringan → Detail → DNS.", comment: ""))
                .fixedSize(horizontal: false, vertical: true)
            Button(NSLocalizedString("Buka Pengaturan Jaringan", comment: "")) {
                NSWorkspace.shared.open(Self.networkSettingsURL)
            }
            .controlSize(.small)
            Text(NSLocalizedString("Perintah yang dijalankan: dscacheutil -flushcache dan killall -HUP mDNSResponder (cara resmi Apple). Data diambil dari scutil --dns. Isi cache DNS tidak ditampilkan karena macOS menyembunyikannya demi privasi.", comment: ""))
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    // MARK: Aksi

    private func load() async {
        isLoading = resolvers == nil
        let result = await Task.detached(priority: .userInitiated) {
            (DNSInfo.resolvers(), DNSInfo.interfaceNames())
        }.value
        resolvers = result.0
        interfaceNames = result.1
        isLoading = false
    }

    private func flush() {
        flushState = .running
        Task {
            let outcome: FlushState = await Task.detached(priority: .userInitiated) {
                do {
                    try DNSInfo.flushCache()
                    return .done(Date())
                } catch {
                    return .failed(error.localizedDescription)
                }
            }.value
            flushState = outcome
            if case .done = outcome {
                await load()
                // Cek ulang semua domain di daftar → kelihatan berubah/sama.
                for check in checks { runCheck(check.host, rememberPrevious: true) }
            }
        }
    }
}
