import Foundation
import SystemConfiguration

/// Server DNS yang dipakai Mac + flush cache DNS.
///
/// Sumber: `scutil --dns` (alat bawaan, format stabil bertahun-tahun) —
/// satu-satunya cara publik yang ikut menampilkan DNS khusus-domain dari VPN.
/// Resolver mDNS (`.local`, reverse link-local) disembunyikan: itu jaringan
/// lokal Bonjour, bukan "server DNS" yang dimaksud pengguna.
///
/// Daftar isi cache DNS sengaja TIDAK disediakan: macOS modern menyembunyikan
/// isinya (dump mDNSResponder tercatat sebagai `<private>`).
public enum DNSInfo {
    public struct Resolver: Sendable, Equatable, Identifiable {
        /// nil = DNS utama (semua domain); terisi = khusus domain itu (mis. VPN).
        public let domain: String?
        public let nameservers: [String]
        public let searchDomains: [String]
        /// Nama BSD antarmuka ("en0", "utun3").
        public let interface: String?

        public var id: String { (domain ?? "*") + "|" + nameservers.joined(separator: ",") + "|" + (interface ?? "") }

        public init(domain: String?, nameservers: [String], searchDomains: [String], interface: String?) {
            self.domain = domain
            self.nameservers = nameservers
            self.searchDomains = searchDomains
            self.interface = interface
        }
    }

    // MARK: Membaca

    /// Resolver yang relevan untuk ditampilkan. nil = scutil gagal dijalankan.
    public static func resolvers() -> [Resolver]? {
        guard let output = run("/usr/sbin/scutil", ["--dns"]) else { return nil }
        return parse(output)
    }

    /// Pure — diuji unit test. Hanya bagian "DNS configuration" pertama
    /// (bagian "for scoped queries" adalah duplikat per-antarmuka).
    static func parse(_ output: String) -> [Resolver] {
        let main = output.components(separatedBy: "DNS configuration (for scoped queries)").first ?? output
        var results: [Resolver] = []
        var block: [String] = []

        func flush() {
            defer { block = [] }
            guard !block.isEmpty else { return }
            var domain: String?
            var servers: [String] = []
            var search: [String] = []
            var interface: String?
            var isMDNS = false
            for line in block {
                let parts = line.split(separator: ":", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
                guard parts.count == 2 else { continue }
                let key = parts[0], value = parts[1]
                if key == "domain" { domain = value }
                else if key.hasPrefix("nameserver[") { servers.append(value) }
                else if key.hasPrefix("search domain[") { search.append(value) }
                else if key == "options", value.contains("mdns") { isMDNS = true }
                else if key == "if_index" {
                    // "11 (en0)" → "en0"
                    if let open = value.firstIndex(of: "("), let close = value.firstIndex(of: ")"), open < close {
                        interface = String(value[value.index(after: open)..<close])
                    }
                }
            }
            guard !isMDNS, !servers.isEmpty else { return }
            let resolver = Resolver(domain: domain, nameservers: servers, searchDomains: search, interface: interface)
            if !results.contains(resolver) { results.append(resolver) }
        }

        for rawLine in main.split(separator: "\n", omittingEmptySubsequences: false) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("resolver #") {
                flush()
            } else if !line.isEmpty {
                block.append(line)
            }
        }
        flush()
        // DNS utama dulu, baru yang khusus domain.
        return results.filter { $0.domain == nil } + results.filter { $0.domain != nil }
    }

    /// Nama ramah antarmuka ("en0" → "Wi-Fi") dari SystemConfiguration.
    public static func interfaceNames() -> [String: String] {
        guard let all = SCNetworkInterfaceCopyAll() as? [SCNetworkInterface] else { return [:] }
        var names: [String: String] = [:]
        for interface in all {
            if let bsd = SCNetworkInterfaceGetBSDName(interface) as String?,
               let name = SCNetworkInterfaceGetLocalizedDisplayName(interface) as String? {
                names[bsd] = name
            }
        }
        return names
    }

    /// Penyedia DNS publik yang dikenal — supaya alamat IP punya arti.
    public enum Provider: String, Sendable, Equatable {
        case cloudflare = "Cloudflare"
        case google = "Google"
        case quad9 = "Quad9"
        case openDNS = "OpenDNS"
        case adGuard = "AdGuard"
        case nextDNS = "NextDNS"
        case localNetwork
        case unknown
    }

    public static func provider(for address: String) -> Provider {
        let known: [String: Provider] = [
            "1.1.1.1": .cloudflare, "1.0.0.1": .cloudflare,
            "2606:4700:4700::1111": .cloudflare, "2606:4700:4700::1001": .cloudflare,
            "8.8.8.8": .google, "8.8.4.4": .google,
            "2001:4860:4860::8888": .google, "2001:4860:4860::8844": .google,
            "9.9.9.9": .quad9, "149.112.112.112": .quad9, "2620:fe::fe": .quad9,
            "208.67.222.222": .openDNS, "208.67.220.220": .openDNS,
            "94.140.14.14": .adGuard, "94.140.15.15": .adGuard,
            "45.90.28.0": .nextDNS, "45.90.30.0": .nextDNS,
        ]
        if let provider = known[address.lowercased()] { return provider }
        return isPrivate(address) ? .localNetwork : .unknown
    }

    /// Alamat jaringan lokal (router, DNS kantor) — RFC 1918, link-local,
    /// unique-local IPv6, dan CGNAT 100.64/10 (umum di Tailscale).
    static func isPrivate(_ address: String) -> Bool {
        let lower = address.lowercased()
        if lower.hasPrefix("fe80:") || lower.hasPrefix("fc") || lower.hasPrefix("fd") { return lower.contains(":") }
        let octets = address.split(separator: ".").compactMap { Int($0) }
        guard octets.count == 4 else { return false }
        switch (octets[0], octets[1]) {
        case (10, _), (127, _), (192, 168), (169, 254): return true
        case (172, 16...31): return true
        case (100, 64...127): return true
        default: return false
        }
    }

    // MARK: Cek domain

    public struct Lookup: Sendable, Equatable {
        public let host: String
        /// Alamat IPv4 dulu, lalu IPv6; tanpa duplikat.
        public let addresses: [String]
        public let duration: TimeInterval
        /// Pesan gagal (domain tidak ditemukan, tidak ada jaringan).
        public let failure: String?
    }

    /// "https://Example.com:8080/path?q" → "example.com". nil kalau bukan
    /// nama host yang valid.
    public static func normalizedHost(_ input: String) -> String? {
        var text = input.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if let scheme = text.range(of: "://") { text = String(text[scheme.upperBound...]) }
        if let slash = text.firstIndex(where: { "/?#".contains($0) }) { text = String(text[..<slash]) }
        if let at = text.lastIndex(of: "@") { text = String(text[text.index(after: at)...]) }
        // Port (bukan IPv6 polos).
        if text.filter({ $0 == ":" }).count == 1, let colon = text.firstIndex(of: ":") {
            text = String(text[..<colon])
        }
        if text.hasSuffix(".") { text.removeLast() }
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyz0123456789.-:")
        guard !text.isEmpty, text.count <= 253,
              text.unicodeScalars.allSatisfy({ allowed.contains($0) }),
              !text.hasPrefix("."), !text.hasPrefix("-"), !text.contains("..")
        else { return nil }
        return text
    }

    /// Resolusi lewat resolver sistem (getaddrinfo) — hasilnya persis alamat
    /// yang dipakai Mac & browser, termasuk dari cache DNS macOS. Blocking:
    /// panggil dari background.
    public static func lookup(_ host: String) -> Lookup {
        let start = Date()
        var hints = addrinfo()
        hints.ai_family = AF_UNSPEC
        hints.ai_socktype = SOCK_STREAM
        var result: UnsafeMutablePointer<addrinfo>?
        let status = getaddrinfo(host, nil, &hints, &result)
        defer { if let result { freeaddrinfo(result) } }
        let duration = Date().timeIntervalSince(start)
        guard status == 0 else {
            let message = status == EAI_NONAME
                ? NSLocalizedString("Domain tidak ditemukan.", comment: "")
                : String(cString: gai_strerror(status))
            return Lookup(host: host, addresses: [], duration: duration, failure: message)
        }
        var v4: [String] = [], v6: [String] = []
        var pointer = result
        while let info = pointer?.pointee {
            if let address = info.ai_addr {
                var buffer = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                if getnameinfo(address, info.ai_addrlen, &buffer, socklen_t(buffer.count), nil, 0, NI_NUMERICHOST) == 0 {
                    let text = String(cString: buffer)
                    if info.ai_family == AF_INET6 {
                        if !v6.contains(text) { v6.append(text) }
                    } else if !v4.contains(text) {
                        v4.append(text)
                    }
                }
            }
            pointer = info.ai_next
        }
        return Lookup(host: host, addresses: v4 + v6, duration: duration, failure: nil)
    }

    // MARK: Flush

    public enum FlushError: LocalizedError {
        case cancelled
        case timedOut

        public var errorDescription: String? {
            switch self {
            case .cancelled:
                return NSLocalizedString("Dibatalkan — cache DNS tidak dibersihkan.", comment: "")
            case .timedOut:
                return NSLocalizedString("Dialog password tidak dijawab — cache DNS tidak dibersihkan.", comment: "")
            }
        }
    }

    /// Perintah resmi Apple untuk mengosongkan cache DNS. Butuh admin
    /// (mDNSResponder milik sistem) → macOS menampilkan dialog password.
    public static let flushCommand = "/usr/bin/dscacheutil -flushcache; /usr/bin/killall -HUP mDNSResponder"

    /// Runner injectable untuk unit test (jangan munculkan dialog admin di test).
    static var adminRunner: (_ shell: String, _ timeout: TimeInterval) -> Result<Void, FlushError> = runAsAdmin

    public static func flushCache(
        timeout: TimeInterval = 90,
        ledgerURL: URL = SafetyLedger.defaultURL
    ) throws {
        SafetyLedger.record(
            LedgerEntry(
                actionType: "dns-flush",
                target: "mDNSResponder",
                reversible: true,
                detail: "DNS: flush cache atas permintaan user"
            ),
            to: ledgerURL
        )
        try adminRunner(flushCommand, timeout).get()
    }

    static func runAsAdmin(_ shell: String, timeout: TimeInterval) -> Result<Void, FlushError> {
        let script = "do shell script \"\(shell)\" with administrator privileges"
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        process.arguments = ["-e", script]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch { return .failure(.cancelled) }
        let deadline = Date().addingTimeInterval(timeout)
        while process.isRunning && Date() < deadline {
            Thread.sleep(forTimeInterval: 0.1)
        }
        if process.isRunning {
            process.terminate()
            return .failure(.timedOut)
        }
        return process.terminationStatus == 0 ? .success(()) : .failure(.cancelled)
    }

    // MARK: Bantu

    /// Jalankan perintah singkat & ambil stdout (dibaca sebelum menunggu
    /// exit — pipe penuh tidak bikin macet).
    static func run(_ path: String, _ arguments: [String]) -> String? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = arguments
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch { return nil }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { return nil }
        return String(data: data, encoding: .utf8)
    }
}
