// SPDX-License-Identifier: GPL-3.0-only
import AppKit
import DescarcatorCore
import Synchronization

/// Onaylanmış bir çıkışın adımları (`applicationShouldTerminate` → `.terminateLater`). Çıkış anında gibi görünür: önce
/// Finder birimlerinde bekleyen yüklemeler varsa çıkış penceresi (`QuitUploadsPanel`) gösterilir, sonra verisi taşınan
/// aktarımlar varsa onların penceresi (`QuitMovesPanel`, madde 523); çıkış kesinleşince
/// pencereler, menü çubuğu simgesi ve Dock simgesi hemen kaldırılır; motorlar arka planda düzgünce durdurulur (aria2
/// oturumu, Transmission'ın .resume dosyaları, rclone işleri; her motorun kendi süre sınırı vardır, en kötü durumda SIGKILL),
/// sonra AppKit'e "çık" denir. Çıkış penceresinde Vazgeç denirse hiçbir şey gizlenmez.
struct QuitSteps {
    /// Bekleyen yükleme var mı (birim bağlıysa önce yükleme kuyruğu boşaltılmaya çalışılır).
    var hasPendingUploads: () async -> Bool
    /// Çıkış penceresi. - Returns: true çıkılır, false vazgeçildi.
    var runUploadsPanel: () async -> Bool
    /// Madde 523: verisi taşınan aktarım var mı ("Verileri Taşı…" ve yarım klasörden hedefe taşıma). Motorlar durdurulursa
    /// başka diske kopyalama yarıda kalırdı.
    var hasMovesInFlight: () async -> Bool = { false }
    /// Taşımaların çıkış penceresi. - Returns: true çıkılır (taşımalar bitti ya da "Şimdi Çık"), false vazgeçildi.
    var runMovesPanel: () async -> Bool = { true }
    var hideInterface: () -> Void
    var prepare: () async -> Void
    var reply: (Bool) -> Void
}

/// Son pencere kapanınca (madde 88): menü çubuğu simgesi açıkken uygulama hep sürer (eskisi gibi); kapalıyken yalnızca hiçbir
/// şey sürmüyorsa kapanır. Sürenler: sıradaki, bilgisi alınan, denetlenen, indirilen ve yüklenen aktarımlar (eşitleme
/// çalışmaları ve indirme sonrası doğrulama da), diski bekleyen aktarımlar (disk gelince ya da yer açılınca kendiliğinden
/// sürer), gönderilen torrentler, Finder birimleri (bağlanan, bağlı, yüklemesini bekleyen, kaldırılan) ve düzenleme
/// oturumları (kaydedilen değişikliği uygulama yükler). Duraklatılan, biten, hata veren ve durdurulan aktarımlar ile
/// zamanı gelmemiş eşitlemeler sürmez sayılır (Copiator gibi: yalnızca şu an süren iş). Uygulama açık kalınca Dock simgesi
/// görünür; tıklanınca ana pencere açılır (`reopen`). Karar yalnızca pencere kapanırken verilir: iş sonra biterse uygulama
/// kendiliğinden kapanmaz (⌘Q ile çıkılır).
enum LastWindowRule {
    /// Uygulamayı açık tutan işlerin sayıları.
    struct Work: Equatable {
        var transfers = 0
        var waitingForDisk = 0
        var seeding = 0
        var volumes = 0
        var editingSessions = 0

        var isEmpty: Bool { transfers == 0 && waitingForDisk == 0 && seeding == 0 && volumes == 0 && editingSessions == 0 }
    }

    static func work(statuses: some Sequence<TransferStatus>, volumes: [FinderVolume], editingSessions: Int) -> Work {
        var work = Work(volumes: volumes.filter { !$0.isFailed }.count, editingSessions: editingSessions)
        for status in statuses {
            if status.isActive {
                work.transfers += 1
            } else if status == .waitingForDisk {
                work.waitingForDisk += 1
            } else if status == .seeding {
                work.seeding += 1
            }
        }
        return work
    }

    /// - Parameter isQuitting: Çıkış sürüyor (arayüz gizlendi): ikinci bir çıkış başlatılmaz.
    static func terminatesAfterLastWindowClosed(showsMenuBarIcon: Bool, isQuitting: Bool, work: Work) -> Bool {
        !showsMenuBarIcon && !isQuitting && work.isEmpty
    }

    /// Dock simgesine tıklanınca (ya da uygulama yeniden açılınca) ne yapılacağı.
    enum Reopen: Equatable {
        /// Görünen pencere yok: ana pencere açılır (kapatıldıysa yeniden kurulur, küçültüldüyse geri gelir).
        case presentMainWindow
        /// Görünen pencere var: AppKit'in olağan davranışı.
        case systemDefault
        /// Çıkış sürüyor: hiçbir pencere geri açılmaz.
        case ignore
    }

    static func reopen(hasVisibleWindows: Bool, isQuitting: Bool) -> Reopen {
        if isQuitting { return .ignore }
        return hasVisibleWindows ? .systemDefault : .presentMainWindow
    }
}

enum QuitFlow {
    /// - Returns: Çıkıldı mı (false: kullanıcı çıkış penceresinde vazgeçti).
    @discardableResult
    static func finish(_ steps: QuitSteps) async -> Bool {
        if await steps.hasPendingUploads(), !(await steps.runUploadsPanel()) {
            steps.reply(false)
            return false
        }
        if await steps.hasMovesInFlight(), !(await steps.runMovesPanel()) {
            steps.reply(false)
            return false
        }
        steps.hideInterface()
        await steps.prepare()
        steps.reply(true)
        return true
    }

    /// Bütün pencereler (ana pencere, Ayarlar, günlükler, menü çubuğu penceresi) kapatılır, menü çubuğu simgesi kaldırılır
    /// (`AppModel.hidesInterfaceForQuit`), Dock simgesi gider (`.accessory`) ve öndeki uygulama sıradakine bırakılır.
    /// Süreç motorlar durana kadar arka planda yaşar.
    static func hideInterface(model: AppModel) {
        model.hidesInterfaceForQuit = true
        for window in NSApp.windows where window.isVisible {
            window.orderOut(nil)
        }
        NSApp.setActivationPolicy(.accessory)
        NSApp.deactivate()
        model.appLog.info(.app, "Quit: windows, the menu bar icon and the Dock icon hidden; stopping the engines")
    }
}

/// Madde 61: çıkış sürerken (arayüz gizlendi, motorlar duruyor; yaklaşık 1 sn, en çok 8 sn) uygulama yeniden açılırsa
/// (Dock simgesi, `open -a`, başka bir uygulamanın açtırdığı adres ya da dosya) istek ve adresler burada bekler. Ölmekte olan
/// süreç hiçbirini işlemez; çıkışın sonunda paketin yeni bir örneği açılır ve adresler ona gönderilir.
struct ReopenWhileQuitting {
    private(set) var requested = false
    private(set) var urls: [URL] = []

    /// - Returns: İstek yeni mi (günlüğe bir kez yazılır).
    @discardableResult
    mutating func request() -> Bool {
        defer { requested = true }
        return !requested
    }

    mutating func keep(_ opened: [URL]) {
        requested = true
        urls += opened
    }

    /// Bekleyen istek alınır ve silinir. - Returns: nil: yeniden açma istenmedi.
    mutating func take() -> [URL]? {
        guard requested else { return nil }
        defer { self = ReopenWhileQuitting() }
        return urls
    }
}

/// Paketin yeni bir örneğini açar (`createsNewApplicationInstance`): çıkan süreç henüz yaşarken LaunchServices aynı paket
/// kimliğini ona yönlendirir ve hiçbir şey görünmez (madde 61). Adresler yeni örneğe gönderilir (`application(_:open:)`).
enum AppRelaunch {
    /// Açılışın yanıtı bundan uzun sürerse çıkış beklemez (istek LaunchServices'e gitmiştir).
    static let answerTimeout: Duration = .seconds(5)

    /// - Returns: nil: açıldı; değilse nedeni (günlük için).
    static func launchNewInstance(opening urls: [URL]) async -> String? {
        // Yalnızca gerçek pakette: test süreci ve kimliksiz süreçler hiçbir şey başlatmaz.
        guard Bundle.main.bundleIdentifier == AppInfo.bundleIdentifier else { return "not running from the app bundle" }
        let bundle = Bundle.main.bundleURL
        let answer = FirstAnswer()
        return await withCheckedContinuation { continuation in
            let finish: @Sendable (String?) -> Void = { result in
                if answer.claim() { continuation.resume(returning: result) }
            }
            Task { @MainActor in
                let configuration = NSWorkspace.OpenConfiguration()
                configuration.createsNewApplicationInstance = true
                do {
                    if urls.isEmpty {
                        _ = try await NSWorkspace.shared.openApplication(at: bundle, configuration: configuration)
                    } else {
                        _ = try await NSWorkspace.shared.open(urls, withApplicationAt: bundle, configuration: configuration)
                    }
                    finish(nil)
                } catch {
                    finish(error.localizedDescription)
                }
            }
            Task {
                try? await Task.sleep(for: answerTimeout)
                finish("no answer in \(answerTimeout)")
            }
        }
    }
}

/// Açılışın yanıtı ve süre sınırından yalnızca ilki sürdürür.
nonisolated private final class FirstAnswer: Sendable {
    private let answered = Mutex(false)

    func claim() -> Bool {
        answered.withLock { done in
            defer { done = true }
            return !done
        }
    }
}
