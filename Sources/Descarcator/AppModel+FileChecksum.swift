// SPDX-License-Identifier: GPL-3.0-only
import DescarcatorCore
import Foundation

/// Bitmiş indirmenin özet penceresi (madde 124).
struct FileChecksumRequest: Identifiable, Equatable {
    let id = UUID()
    let transfer: TransferID
    let url: URL
}

/// Pencerenin özetleri: tür → hesaplanan, hesaplanıyor ya da hata.
enum FileChecksumState: Equatable {
    case computing
    case done(String)
    case failed(FileChecksum.Failure)
}

/// "Özet…" satır eylemi (madde 124; Arhivar'ın Özetler…'i, madde 69'u tamamlar): bitmiş tek dosyalık bir indirmenin
/// SHA-256'sı hesaplanır, kopyalanır ve yapıştırılan değerle karşılaştırılır. Menü yalnızca durumdan karar verir (satır
/// gövdesi diske dokunmaz); dosya tıklanınca denetlenir. Okuma ana aktörün dışındadır, pencere kapanınca durur.
extension AppModel {
    /// Menünün etkinliği: bitmiş ya da gönderilen bir indirme (diske bakmadan).
    func canComputeChecksum(_ transfer: Transfer) -> Bool {
        TransferItems.isFinishedDownload(transfer)
    }

    /// Pencereyi açar: dosya yerinde ve normal bir dosya değilse bir bildirim gösterir.
    func requestFileChecksum(_ id: TransferID) {
        guard let transfer = transfers.first(where: { $0.id == id }), let current = onCurrentDisk(transfer) else { return }
        guard case .available(let url) = TransferItems.state(of: current) else {
            showToast(settings.t(.checksumFileMissing), systemImage: "exclamationmark.triangle")
            return
        }
        var info = stat()
        guard lstat(url.path, &info) == 0, info.st_mode & S_IFMT == S_IFREG else {
            showToast(settings.t(.checksumNotAFile), systemImage: "exclamationmark.triangle")
            return
        }
        fileChecksumRequest = FileChecksumRequest(transfer: id, url: url)
    }

    /// Dosyanın özeti ana aktörün dışında (görev iptal edilince okuma durur).
    nonisolated static func computeChecksum(_ url: URL, algorithm: ExpectedChecksum.Algorithm) async -> FileChecksumState {
        let work = Task.detached(priority: .userInitiated) { () -> FileChecksumState in
            do {
                return .done(try FileChecksum.digest(of: url, algorithm: algorithm))
            } catch let failure as FileChecksum.Failure {
                return .failed(failure)
            } catch {
                return .failed(.unreadable)
            }
        }
        return await withTaskCancellationHandler { await work.value } onCancel: { work.cancel() }
    }

    /// Özeti panoya yazar (testler `copyText`'i değiştirir) ve söyler.
    func copyChecksum(_ digest: String) {
        copyText(digest)
        showToast(settings.t(.checksumCopied), systemImage: "doc.on.doc")
    }
}
