import Foundation

/// Sisa data Odoo di Mac developer.
///
/// Odoo menyimpan `filestore/<database>/` (lampiran) dan `sessions/` di
/// data_dir (default macOS: ~/Library/Application Support/Odoo; Linux-style:
/// ~/.local/share/Odoo; bisa diatur `data_dir` di ~/.odoorc). Saat database
/// di-drop, filestore-nya TIDAK ikut dihapus — di mesin dev yang sering
/// bikin/hapus database, ini menumpuk jadi puluhan GB.
///
/// Aturan keamanan: filestore hanya ditawarkan kalau databasenya PASTI sudah
/// tidak ada (dicek ke PostgreSQL). Kalau pengecekan gagal (psql tidak ada,
/// server mati, password salah) → filestore tidak ditawarkan sama sekali,
/// karena filestore database yang masih hidup = data sungguhan.
public enum OdooData {
    public struct Connection: Sendable, Equatable {
        public var host: String?
        public var port: String?
        public var user: String?
        public var password: String?

        public init(host: String? = nil, port: String? = nil, user: String? = nil, password: String? = nil) {
            self.host = host
            self.port = port
            self.user = user
            self.password = password
        }
    }

    /// File konfigurasi Odoo yang umum di home.
    public static func configFiles(home: URL) -> [URL] {
        [".odoorc", ".openerp_serverrc"].map { home.appendingPathComponent($0) }
    }

    /// Nilai `[options]` dari odoorc. "False"/kosong = tidak diatur.
    static func configValues(_ text: String) -> [String: String] {
        var values: [String: String] = [:]
        for line in text.split(separator: "\n") {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard !trimmed.hasPrefix("#"), !trimmed.hasPrefix(";"), !trimmed.hasPrefix("[") else { continue }
            let parts = trimmed.split(separator: "=", maxSplits: 1)
            guard parts.count == 2 else { continue }
            let key = parts[0].trimmingCharacters(in: .whitespaces)
            let value = parts[1].trimmingCharacters(in: .whitespaces)
            guard !value.isEmpty, value.lowercased() != "false", value.lowercased() != "none" else { continue }
            values[key] = value
        }
        return values
    }

    static func config(home: URL) -> [String: String] {
        for file in configFiles(home: home) {
            if let text = try? String(contentsOf: file, encoding: .utf8) {
                return configValues(text)
            }
        }
        return [:]
    }

    /// Semua data_dir Odoo yang ada (dari config + lokasi default).
    public static func dataDirs(home: URL = FileManager.default.homeDirectoryForCurrentUser) -> [URL] {
        var candidates: [URL] = []
        if let configured = config(home: home)["data_dir"] {
            let expanded = (configured as NSString).expandingTildeInPath
            candidates.append(URL(fileURLWithPath: expanded))
        }
        candidates.append(home.appendingPathComponent("Library/Application Support/Odoo"))
        candidates.append(home.appendingPathComponent(".local/share/Odoo"))
        var seen = Set<String>()
        return candidates.filter { url in
            var isDir: ObjCBool = false
            let path = url.standardizedFileURL.path
            guard FileManager.default.fileExists(atPath: path, isDirectory: &isDir), isDir.boolValue else { return false }
            return seen.insert(path).inserted
        }
    }

    public static func connection(home: URL = FileManager.default.homeDirectoryForCurrentUser) -> Connection {
        let values = config(home: home)
        return Connection(
            host: values["db_host"],
            port: values["db_port"],
            user: values["db_user"],
            password: values["db_password"]
        )
    }

    /// Folder filestore per database.
    public static func filestores(in dataDir: URL) -> [URL] {
        let root = dataDir.appendingPathComponent("filestore")
        return ((try? FileManager.default.contentsOfDirectory(
            at: root, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles]
        )) ?? []).filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true }
    }

    /// Filestore yang databasenya sudah tidak ada. `databases == nil`
    /// (tidak bisa dicek) → kosong: lebih baik tidak menawarkan apa pun.
    public static func orphanedFilestores(in dataDir: URL, databases: Set<String>?) -> [URL] {
        guard let databases, !databases.isEmpty else { return [] }
        return filestores(in: dataDir).filter { !databases.contains($0.lastPathComponent) }
    }

    // MARK: PostgreSQL

    public static let psqlCandidates = [
        "/opt/homebrew/bin/psql",
        "/usr/local/bin/psql",
        "/Applications/Postgres.app/Contents/Versions/latest/bin/psql",
    ]

    /// Daftar database lewat `psql -lqtA`. nil kalau gagal (psql tidak ada,
    /// server mati, auth gagal, timeout).
    public static func existingDatabases(
        connection: Connection,
        psqlPath: String? = psqlCandidates.first(where: { FileManager.default.isExecutableFile(atPath: $0) }),
        timeout: TimeInterval = 5
    ) -> Set<String>? {
        guard let psqlPath else { return nil }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: psqlPath)
        var args = ["-lqtA", "-w", "-d", "postgres"]
        if let host = connection.host { args += ["-h", host] }
        if let port = connection.port { args += ["-p", port] }
        if let user = connection.user { args += ["-U", user] }
        process.arguments = args
        var env = ProcessInfo.processInfo.environment
        env["PGCONNECT_TIMEOUT"] = "3"
        if let password = connection.password { env["PGPASSWORD"] = password }
        process.environment = env
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch { return nil }

        // Baca + tunggu di background; psql yang menggantung dihentikan
        // setelah `timeout` (baca stdout di thread ini bakal ikut menggantung).
        final class Box: @unchecked Sendable { var data = Data() }
        let box = Box()
        let finished = DispatchSemaphore(value: 0)
        DispatchQueue.global().async {
            box.data = pipe.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            finished.signal()
        }
        if finished.wait(timeout: .now() + timeout) == .timedOut {
            process.terminate()
            return nil
        }
        guard process.terminationStatus == 0, let output = String(data: box.data, encoding: .utf8) else { return nil }
        let names = parseDatabaseList(output)
        return names.isEmpty ? nil : names
    }

    /// Output `psql -lqtA`: "nama|owner|encoding|…" per baris.
    static func parseDatabaseList(_ output: String) -> Set<String> {
        Set(output.split(separator: "\n").compactMap { line -> String? in
            let name = line.split(separator: "|", maxSplits: 1, omittingEmptySubsequences: false).first
                .map { $0.trimmingCharacters(in: .whitespaces) } ?? ""
            // Baris lanjutan hak akses ("=c/postgres") bukan nama database.
            guard !name.isEmpty, !name.contains("=") else { return nil }
            return name
        })
    }
}
