import SwiftUI
import RespiteCore
import DesignKit

/// Konfirmasi berlapis buat SEMUA aksi irreversible (guardrails poin 5):
/// peringatan merah + Touch ID / password Mac (atau, kalau tidak tersedia,
/// mengetik "hapus") sebelum benar-benar dihapus.
/// Dipakai Trash Manager & Shredder.
struct PermanentDeleteConfirmSheet: View {
    let itemCount: Int
    let totalBytes: Int64
    let onConfirm: () -> Void
    let onCancel: () -> Void

    @State private var confirmText = ""
    @State private var isAuthenticating = false
    @State private var authError: String?
    /// Ditentukan sekali saat sheet muncul.
    private let usesOwnerAuth = OwnerAuth.isAvailable

    private func confirmTapped() {
        guard usesOwnerAuth else {
            onConfirm()
            return
        }
        isAuthenticating = true
        authError = nil
        Task {
            let outcome = await OwnerAuth.confirm(reason: String(
                format: NSLocalizedString("menghapus %d item selamanya", comment: "Alasan di dialog Touch ID: \"Respite ingin …\""),
                itemCount
            ))
            isAuthenticating = false
            switch outcome {
            case .approved: onConfirm()
            case .cancelled: break
            case .failed(let message): authError = message
            }
        }
    }

    var body: some View {
        VStack(spacing: DKSpacing.lg) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 30, weight: .medium))
                .foregroundStyle(DKColor.irreversible)
            Text(NSLocalizedString("Hapus selamanya?", comment: ""))
                .font(.title3.weight(.semibold))
            Text(String(
                format: NSLocalizedString("%d item (%@) akan dihapus selamanya. File ini tidak masuk Trash dan tidak bisa dikembalikan. Kalau masih ragu, pilih Batal.", comment: ""),
                itemCount,
                ByteFormat.string(from: totalBytes)
            ))
                .font(.callout)
                .foregroundColor(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 380)

            if usesOwnerAuth {
                // Touch ID / password Mac menggantikan mengetik "hapus":
                // sama-sama butuh tindakan sadar, tapi lebih cepat & aman.
                Text(OwnerAuth.hasBiometrics
                     ? NSLocalizedString("Konfirmasi dengan Touch ID atau password Mac kamu.", comment: "")
                     : NSLocalizedString("Konfirmasi dengan password Mac kamu.", comment: ""))
                    .font(.caption)
                    .foregroundColor(.secondary)
                if let authError {
                    Text(authError)
                        .font(.caption)
                        .foregroundColor(DKColor.attention)
                        .multilineTextAlignment(.center)
                }
            } else {
                TextField(
                    NSLocalizedString("Ketik \"hapus\" untuk mengonfirmasi", comment: ""),
                    text: $confirmText
                )
                .textFieldStyle(.roundedBorder)
                .frame(maxWidth: 260)

                Text(NSLocalizedString("Ketik kata hapus di kotak di atas supaya tombolnya aktif.", comment: ""))
                    .font(.caption)
                    .foregroundColor(.secondary)
            }

            HStack(spacing: DKSpacing.md) {
                Button(NSLocalizedString("Batal", comment: ""), action: onCancel)
                    .keyboardShortcut(.cancelAction)
                Button(role: .destructive) {
                    confirmTapped()
                } label: {
                    if usesOwnerAuth {
                        Label(NSLocalizedString("Hapus Permanen", comment: ""),
                              systemImage: OwnerAuth.hasBiometrics ? "touchid" : "lock")
                    } else {
                        Text(NSLocalizedString("Hapus Permanen", comment: ""))
                    }
                }
                .buttonStyle(.borderedProminent)
                .tint(DKColor.irreversible)
                // Kata konfirmasi ikut bahasa UI ("delete" / "hapus"); "hapus"
                // tetap diterima di bahasa mana pun.
                .disabled(isAuthenticating || (!usesOwnerAuth && !Self.confirmWords.contains(confirmText.trimmedLower)))
            }
        }
        .padding(DKSpacing.xl)
        .frame(width: 440)
    }
}

extension PermanentDeleteConfirmSheet {
    static var confirmWords: Set<String> {
        [NSLocalizedString("hapus", comment: "Kata yang harus diketik untuk konfirmasi hapus permanen").lowercased(), "hapus"]
    }
}

extension String {
    var trimmedLower: String {
        trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }
}
