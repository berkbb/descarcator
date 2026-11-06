// SPDX-License-Identifier: GPL-3.0-only
import Foundation

/// Arhivar'ın penceresiz "Buraya Çıkar" isteği (madde 76; Arhivar `ExtractHandoff`, sözleşme sürümü 1).
///
/// - İstek: standart "belgeleri aç" Apple olayı (`aevt`/`odoc`, doğrudan nesne dosya bağlantılarının listesi) ve ek olarak
///   `'ArXh'` parametresinde opak istek kimliği. Olay `NSWorkspace.OpenConfiguration.appleEvent` ile
///   `openApplication(at:configuration:)`'a verilir; dosyalar ayrıca verilmez (Launch Services ikinci, işaretsiz bir açma
///   göndermesin). Tarayıcı ve Finder bu parametreyi ekleyemez; Arhivar'da URL şeması yoktur.
/// - Sonuç: `finishedNotification` dağıtık bildirimi; nesnesi istek kimliği, `userInfo`'su `version` ve `results`
///   (istekteki her dosya için aynı sırayla bir `Status` kodu). Yol ya da ad taşımaz.
/// - Destek: Arhivar'ın Info.plist'indeki `infoKey` (tamsayı, sürüm); uygulama açılmadan okunur.
public enum ArhivarExtractHandoff {
    public static let infoKey = "ArhivarExtractHandoff"
    public static let version = 1
    /// İstek kimliğini taşıyan `odoc` parametresi: 'ArXh'.
    public static let requestKeyword = fourCharCode("ArXh")
    public static let finishedNotification = Notification.Name("com.babadogantech.arhivar.extractHandoffFinished")
    static let resultsKey = "results"

    /// Bir arşivin Arhivar'daki sonucu (değerler sözleşmenin parçasıdır).
    public enum Status: String, Sendable, Equatable, CaseIterable {
        /// Çıkarıldı.
        case extracted
        /// Çıkarıldı, Arhivar uyarı kaydetti (ayrıntı Arhivar'ın günlüğünde).
        case warnings
        /// Çıkarılamadı (ayrıntı Arhivar'ın günlüğünde).
        case failed
        /// Kullanıcı Arhivar'da durdurdu ya da parola sorusunu kapattı.
        case cancelled
        /// Arhivar'ın çıkarabildiği bir arşiv değil.
        case skipped

        /// Kısa bildirimde "çıkarılamadı" sayılır mı (durdurmayı kullanıcı kendisi yaptı).
        public var isFailure: Bool { self == .failed || self == .skipped }
    }

    /// Info.plist bu sürümü (ya da yenisini) duyuruyor mu.
    public static func supports(infoDictionary: [String: Any]?) -> Bool {
        (infoDictionary?[infoKey] as? Int ?? 0) >= version
    }

    /// Arhivar'a gönderilecek olay. Hedef boştur: Launch Services olayı açtığı uygulamaya yöneltir.
    public static func openEvent(for urls: [URL], requestID: String) -> NSAppleEventDescriptor {
        let event = NSAppleEventDescriptor(eventClass: fourCharCode("aevt"), eventID: fourCharCode("odoc"), targetDescriptor: .null(),
                                           returnID: AEReturnID(kAutoGenerateReturnID), transactionID: AETransactionID(kAnyTransactionID))
        let list = NSAppleEventDescriptor.list()
        for (index, url) in urls.enumerated() {
            list.insert(NSAppleEventDescriptor(fileURL: url), at: index + 1)
        }
        event.setParam(list, forKeyword: fourCharCode("----"))
        event.setParam(NSAppleEventDescriptor(string: requestID), forKeyword: requestKeyword)
        return event
    }

    /// Bildirimin durum kodları (henüz denetlenmemiş).
    public static func codes(in userInfo: [AnyHashable: Any]?) -> [String]? {
        userInfo?[resultsKey] as? [String]
    }

    /// Kodlardan durumlar, istekteki sırayla; bilinmeyen kod, eksik alan ya da sayısı istekle tutmayan sonuç nil.
    public static func statuses(codes: [String]?, count: Int) -> [Status]? {
        guard let codes, codes.count == count else { return nil }
        let statuses = codes.compactMap(Status.init(rawValue:))
        return statuses.count == codes.count ? statuses : nil
    }

    static func fourCharCode(_ text: String) -> UInt32 {
        text.utf8.reduce(0) { $0 << 8 | UInt32($1) }
    }
}
