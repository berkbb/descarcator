// SPDX-License-Identifier: GPL-3.0-or-later
import DescarcatorCore
import Foundation
import ServiceManagement

/// Oturum açınca başlatma (madde 45). Testler sahtesini verir.
protocol LoginItemControl {
    var status: SMAppService.Status { get }
    func register() throws
    func unregister() throws
    func openSystemSettings()
}

/// Uygulamanın kendisi giriş öğesi olarak (`SMAppService.mainApp`). Ad-hoc imzalı bir uygulamada da çalışır
/// (2026-10-25'te bu Mac'te denendi: kayıttan önce `notFound`, sonra `enabled`, silince `notRegistered`).
struct MainAppLoginItem: LoginItemControl {
    var status: SMAppService.Status { SMAppService.mainApp.status }
    func register() throws { try SMAppService.mainApp.register() }
    func unregister() throws { try SMAppService.mainApp.unregister() }
    func openSystemSettings() { SMAppService.openSystemSettingsLoginItems() }
}

// MARK: - Oturum açınca başlatma (madde 45)

extension AppModel {
    var startsAtLogin: Bool { loginItemStatus == .enabled || loginItemStatus == .requiresApproval }

    func refreshLoginItemStatus() {
        let status = loginItem.status
        if status != loginItemStatus { loginItemStatus = status }
    }

    /// Giriş öğesini kaydeder ya da siler; macOS onay isterse Giriş Öğeleri ayarları önerilir.
    func setStartAtLogin(_ enabled: Bool) {
        do {
            if enabled {
                try loginItem.register()
            } else if startsAtLogin {
                try loginItem.unregister()
            }
        } catch {
            alert = AlertItem(title: settings.t(.errorTitle),
                              message: settings.t(.loginItemFailed) + "\n" + OpenSafety.visibleName(error.localizedDescription))
        }
        refreshLoginItemStatus()
        if enabled, loginItemStatus == .requiresApproval {
            alert = AlertItem(title: settings.t(.loginItemApprovalTitle), message: settings.t(.loginItemRequiresApproval),
                              actionTitle: settings.t(.loginItemOpenSettings), action: { [weak self] in self?.loginItem.openSystemSettings() })
        }
    }
}
