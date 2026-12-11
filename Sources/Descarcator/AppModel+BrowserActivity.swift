// SPDX-License-Identifier: GPL-3.0-only
import DescarcatorCore
import Foundation

/// Tarayıcıda süren bir sunucu işi (madde 534): silme, taşıma, çoğaltma, ad değiştirme, oluşturma. İş sürerken tarayıcının
/// ilerleme kartında (`BrowserActivityCard`) görünür; pencere kilitlenmez, gezinme sürer.
@Observable
final class BrowserActivity: Identifiable {
    enum Kind: Equatable {
        case deleting, moving, duplicating, renaming, creating
    }

    let id = UUID()
    let kind: Kind
    /// İşin öğe sayısı ve bitenler (başarısız olanlar dahil).
    let total: Int
    var done = 0
    /// Şu an işlenen öğenin adı.
    var item: String?
    /// Klasör silinirken silinen dosyalar (rclone sayar; klasörü tek çağrıyla silen arka uçta 0 kalır).
    var files = 0

    init(kind: Kind, total: Int, item: String?) {
        self.kind = kind
        self.total = total
        self.item = item
    }

    /// 0…1; tek öğeli işte nil (ne kadar süreceği bilinmez, belirsiz gösterge döner).
    var fraction: Double? {
        total > 1 ? min(1, Double(done) / Double(total)) : nil
    }
}

extension AppModel {
    /// Sunucu işini tarayıcının ilerleme kartında göstererek yürütür (madde 534). Kart `browserActivityDelay` sonra görünür
    /// (kısa işlerde yanıp sönmez) ve iş bitince kalkar.
    /// - Returns: Gövdenin sonucu ve işin, bitişi macOS bildirimiyle de haber verilecek kadar uzun sürüp sürmediği
    ///   (`browserActivityNotifyAfter`).
    func withBrowserActivity<T>(_ kind: BrowserActivity.Kind, total: Int = 1, item: String? = nil, in session: BrowserSession,
                                _ body: (BrowserActivity) async -> T) async -> (result: T, long: Bool) {
        let activity = BrowserActivity(kind: kind, total: total, item: item)
        let started = ContinuousClock.now
        let delay = browserActivityDelay
        let show = Task { [weak session] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled, let session, !session.isClosed else { return }
            session.activities.append(activity)
        }
        let result = await body(activity)
        show.cancel()
        session.activities.removeAll { $0.id == activity.id }
        return (result, ContinuousClock.now - started >= browserActivityNotifyAfter)
    }

    /// Biten sunucu işini haber verir (madde 534): pencerede balon; iş uzun sürdüyse macOS bildirimi de (bitiş bildirimleri
    /// açıksa; kullanıcı o sırada başka bir yere bakıyor olabilir). Bildirimin başlığı bağlantının adıdır.
    /// - Parameter message: Ne yapıldığı ("Silinen öğe: 3"); nil: hiçbir öğe yapılamadı (ayrıntısı pencerenin uyarısındadır).
    /// - Parameter toast: Balon gösterilir (ad değiştirme ve oluşturmada liste zaten değişir, balon gösterilmez).
    func reportBrowserJob(_ message: String?, systemImage: String, toast: Bool = true, long: Bool, remote: String,
                          in session: BrowserSession) {
        if let message, toast { showToast(message, systemImage: systemImage, in: session) }
        if long { notifyWhenDone(title: OpenSafety.visibleName(remote), body: message ?? settings.t(.notifyRemoteJobFailed)) }
    }

    /// Bu bağlantıda süren ya da sırasını bekleyen aktarımlar (madde 534): sayıları ve toplam ilerlemeleri (0…1; boyutu
    /// bilinmeyen varsa nil). Tarayıcının ilerleme kartı gösterir: yükleme ve indirmeler aktarım listesine geçmeden de görünür.
    func browserTransferProgress(on remote: String) -> (count: Int, fraction: Double?)? {
        let active = transfers.filter { transfer in
            guard transfer.status.isActive, let spec = records[transfer.id]?.rclone else { return false }
            return spec.srcFs.hasPrefix(remote + ":") || spec.dstFs.hasPrefix(remote + ":")
        }
        guard !active.isEmpty else { return nil }
        var completed = 0.0
        var total = 0.0
        for transfer in active {
            guard let size = transfer.totalBytes, size > 0 else { return (active.count, nil) }
            completed += Double(transfer.completedBytes)
            total += Double(size)
        }
        return (active.count, min(1, completed / total))
    }
}
