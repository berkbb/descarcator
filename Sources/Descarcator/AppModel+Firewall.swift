// SPDX-License-Identifier: GPL-3.0-only
import DescarcatorCore
import Foundation

/// Kapalı eş kapısının nedeni (madde 452): kapı sınaması "kapalı" deyince macOS güvenlik duvarının durumu okunur ve
/// Ayarlar › Torrentler'de sonucun altında söylenir. Engeli kaldıran komut yalnızca panoya kopyalanır; uygulama yetki
/// istemez, hiçbir sistem ayarını değiştirmez.
extension AppModel {
    /// Güvenlik duvarının sorulduğu transmission-daemon: çalışan motorun yolu, yoksa paketteki.
    var firewallDaemonPath: String? {
        (engineInfos[.transmission]?.url ?? EngineLocator.bundledURL(for: .transmission))?.path
    }

    /// Ayarlar'da kopyalanan komut; yol yoksa ya da uygun değilse nil (Kopyala düğmesi görünmez).
    var firewallUnblockCommand: String? { firewallDaemonPath.flatMap(ApplicationFirewall.unblockCommand(for:)) }

    /// Kapı kapalı çıkınca çağrılır: durum ana aktörün dışında okunur, kapı sınaması bu arada yeniden başladıysa yazılmaz.
    /// Uygulama Günlüğü'ne bir bilgi satırı (yol yok).
    func readPortFirewallCause(port: Int) async {
        portFirewallCause = nil
        guard let path = firewallDaemonPath else {
            portFirewallCause = .unknown
            return
        }
        let reader = readFirewall
        let snapshot = await reader(URL(fileURLWithPath: path))
        guard portCheck == .closed(port) else { return }
        appLog.info(.engine, Self.firewallLogLine(snapshot))
        portFirewallCause = snapshot.cause
    }

    /// "Komutu Kopyala": komut panoya yazılır (testlerde `copyText` sahtedir) ve kısa bildirim gösterilir.
    func copyFirewallCommand() {
        guard let command = firewallUnblockCommand else { return }
        copyText(command)
        showToast(settings.t(.toastFirewallCommandCopied), systemImage: "doc.on.clipboard")
    }

    static func firewallLogLine(_ snapshot: ApplicationFirewall.Snapshot) -> String {
        "Firewall: \(snapshot.enabled.rawValue), block all \(snapshot.blockAll.rawValue), stealth \(snapshot.stealth.rawValue), "
            + "transmission-daemon \(snapshot.app.rawValue); closed peer port cause: \(snapshot.cause.rawValue)"
    }
}
