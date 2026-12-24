import XCTest
@testable import RespiteCore

final class DNSInfoTests: XCTestCase {
    override func tearDown() {
        DNSInfo.adminRunner = DNSInfo.runAsAdmin
        super.tearDown()
    }

    /// Output asli Mac ini + resolver VPN (split DNS) & search domain.
    private let sample = """
    DNS configuration

    resolver #1
      search domain[0] : kantor.local
      nameserver[0] : 192.168.1.254
      nameserver[1] : 1.1.1.1
      if_index : 11 (en0)
      flags    : Request A records
      reach    : 0x00020002 (Reachable,Directly Reachable Address)

    resolver #2
      domain   : local
      options  : mdns
      timeout  : 5
      flags    : Request A records
      reach    : 0x00000000 (Not Reachable)
      order    : 300000

    resolver #3
      domain   : corp.example.com
      nameserver[0] : 10.8.0.1
      if_index : 23 (utun3)
      flags    : Supplemental, Request A records
      reach    : 0x00000003 (Reachable,Transient Connection)
      order    : 102400

    DNS configuration (for scoped queries)

    resolver #1
      nameserver[0] : 192.168.1.254
      if_index : 11 (en0)
      flags    : Scoped, Request A records
    """

    func testParseResolver() {
        let resolvers = DNSInfo.parse(sample)
        XCTAssertEqual(resolvers.count, 2, "mDNS & duplikat scoped dibuang")

        let main = resolvers[0]
        XCTAssertNil(main.domain)
        XCTAssertEqual(main.nameservers, ["192.168.1.254", "1.1.1.1"])
        XCTAssertEqual(main.searchDomains, ["kantor.local"])
        XCTAssertEqual(main.interface, "en0")

        let vpn = resolvers[1]
        XCTAssertEqual(vpn.domain, "corp.example.com")
        XCTAssertEqual(vpn.nameservers, ["10.8.0.1"])
        XCTAssertEqual(vpn.interface, "utun3")
    }

    func testOutputKosong() {
        XCTAssertTrue(DNSInfo.parse("").isEmpty)
        XCTAssertTrue(DNSInfo.parse("DNS configuration\n\nNo DNS configuration available\n").isEmpty)
    }

    func testPenyedia() {
        XCTAssertEqual(DNSInfo.provider(for: "1.1.1.1"), .cloudflare)
        XCTAssertEqual(DNSInfo.provider(for: "8.8.4.4"), .google)
        XCTAssertEqual(DNSInfo.provider(for: "2620:fe::fe"), .quad9)
        XCTAssertEqual(DNSInfo.provider(for: "192.168.1.254"), .localNetwork)
        XCTAssertEqual(DNSInfo.provider(for: "172.20.0.1"), .localNetwork)
        XCTAssertEqual(DNSInfo.provider(for: "100.100.100.100"), .localNetwork, "Tailscale MagicDNS")
        XCTAssertEqual(DNSInfo.provider(for: "fd7a:115c:a1e0::53"), .localNetwork)
        XCTAssertEqual(DNSInfo.provider(for: "203.0.113.5"), .unknown)
        XCTAssertEqual(DNSInfo.provider(for: "172.32.0.1"), .unknown)
    }

    func testFlushTercatatDanMemakaiPerintahResmi() throws {
        var ranCommand: String?
        DNSInfo.adminRunner = { shell, _ in
            ranCommand = shell
            return .success(())
        }
        let ledger = FileManager.default.temporaryDirectory.appendingPathComponent("dns-ledger-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: ledger) }

        try DNSInfo.flushCache(ledgerURL: ledger)
        XCTAssertEqual(ranCommand, "/usr/bin/dscacheutil -flushcache; /usr/bin/killall -HUP mDNSResponder")
        XCTAssertEqual(SafetyLedger.load(from: ledger).map(\.actionType), ["dns-flush"])
    }

    func testFlushDibatalkanUser() {
        DNSInfo.adminRunner = { _, _ in .failure(.cancelled) }
        let ledger = FileManager.default.temporaryDirectory.appendingPathComponent("dns-ledger-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: ledger) }
        XCTAssertThrowsError(try DNSInfo.flushCache(ledgerURL: ledger)) { error in
            XCTAssertEqual(error as? DNSInfo.FlushError, .cancelled)
        }
    }

    /// Mac sungguhan: scutil harus bisa dibaca tanpa izin khusus.
    func testBacaKonfigurasiAsli() throws {
        guard let resolvers = DNSInfo.resolvers() else { throw XCTSkip("scutil tidak tersedia") }
        for resolver in resolvers {
            XCTAssertFalse(resolver.nameservers.isEmpty)
        }
    }

    func testNormalisasiDomain() {
        XCTAssertEqual(DNSInfo.normalizedHost("  https://Example.com:8080/path?q=1 "), "example.com")
        XCTAssertEqual(DNSInfo.normalizedHost("user@shop.example.co.id/"), "shop.example.co.id")
        XCTAssertEqual(DNSInfo.normalizedHost("example.com."), "example.com")
        XCTAssertEqual(DNSInfo.normalizedHost("2606:4700::1111"), "2606:4700::1111")
        XCTAssertNil(DNSInfo.normalizedHost(""))
        XCTAssertNil(DNSInfo.normalizedHost("bukan domain!"))
        XCTAssertNil(DNSInfo.normalizedHost("a..b"))
    }

    func testCekDomainLokal() {
        let result = DNSInfo.lookup("localhost")
        XCTAssertNil(result.failure)
        XCTAssertTrue(result.addresses.contains("127.0.0.1") || result.addresses.contains("::1"))
        XCTAssertEqual(result.addresses.first, result.addresses.first(where: { !$0.contains(":") }) ?? result.addresses.first,
                       "IPv4 ditampilkan dulu")
    }

    func testDomainTidakAda() {
        let result = DNSInfo.lookup("pasti-tidak-ada.invalid")
        XCTAssertTrue(result.addresses.isEmpty)
        XCTAssertNotNil(result.failure)
    }
}
