// SPDX-License-Identifier: GPL-3.0-or-later
import AppKit
import DescarcatorCore

/// Onaylanmış bir çıkışın adımları (`applicationShouldTerminate` → `.terminateLater`). Çıkış anında gibi görünür: önce
/// Finder birimlerinde bekleyen yüklemeler varsa çıkış penceresi (`QuitUploadsPanel`) gösterilir; çıkış kesinleşince
/// pencereler, menü çubuğu simgesi ve Dock simgesi hemen kaldırılır; motorlar arka planda düzgünce durdurulur (aria2
/// oturumu, Transmission'ın .resume dosyaları, rclone işleri; her motorun kendi süre sınırı vardır, en kötü durumda SIGKILL),
/// sonra AppKit'e "çık" denir. Çıkış penceresinde Vazgeç denirse hiçbir şey gizlenmez.
struct QuitSteps {
    /// Bekleyen yükleme var mı (birim bağlıysa önce yükleme kuyruğu boşaltılmaya çalışılır).
    var hasPendingUploads: () async -> Bool
    /// Çıkış penceresi. - Returns: true çıkılır, false vazgeçildi.
    var runUploadsPanel: () async -> Bool
    var hideInterface: () -> Void
    var prepare: () async -> Void
    var reply: (Bool) -> Void
}

enum QuitFlow {
    /// - Returns: Çıkıldı mı (false: kullanıcı çıkış penceresinde vazgeçti).
    @discardableResult
    static func finish(_ steps: QuitSteps) async -> Bool {
        if await steps.hasPendingUploads(), !(await steps.runUploadsPanel()) {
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
