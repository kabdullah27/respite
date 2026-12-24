import Foundation
import LocalAuthentication

/// Konfirmasi "ini benar pemilik Mac" lewat Touch ID (atau password login
/// kalau Touch ID tidak ada/gagal) — sama seperti Chrome saat membuka
/// password tersimpan. Hanya MEMASTIKAN identitas, tidak memberi hak root.
enum OwnerAuth {
    enum Outcome: Equatable {
        case approved
        /// Dibatalkan pengguna/sistem — diam saja, jangan tampilkan error.
        case cancelled
        case failed(String)
    }

    /// Touch ID terpasang & ada sidik jari terdaftar.
    static var hasBiometrics: Bool {
        LAContext().canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: nil)
    }

    /// Bisa konfirmasi pemilik sama sekali (Touch ID atau password login).
    static var isAvailable: Bool {
        LAContext().canEvaluatePolicy(.deviceOwnerAuthentication, error: nil)
    }

    /// `reason` tampil di dialog sistem ("Respite ingin …").
    @MainActor
    static func confirm(reason: String) async -> Outcome {
        let context = LAContext()
        context.localizedCancelTitle = NSLocalizedString("Batal", comment: "")
        do {
            let ok = try await context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason)
            return ok ? .approved : .cancelled
        } catch let error as LAError {
            switch error.code {
            case .userCancel, .appCancel, .systemCancel, .userFallback:
                return .cancelled
            default:
                return .failed(error.localizedDescription)
            }
        } catch {
            return .failed(error.localizedDescription)
        }
    }
}
