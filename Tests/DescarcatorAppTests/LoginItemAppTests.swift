// SPDX-License-Identifier: GPL-3.0-only
import AppKit
import Foundation
import ServiceManagement
import Testing
@testable import Descarcator
@testable import DescarcatorCore

/// Oturum açınca başlatma (madde 45), sahte `SMAppService` ile.
extension AppModelTests {
    /// Oturum açınca başlatma: gerçek durum gösterilir; onay gerekirse Giriş Öğeleri ayarı önerilir; hata söylenir.
    @Test func startAtLoginReportsTheRealStatus() async throws {
        let fixture = try await Fixture()
        defer { await fixture.cleanUp() }
        let model = fixture.model
        let item = FakeLoginItem()
        model.loginItem = item
        model.refreshLoginItemStatus()
        #expect(model.loginItemStatus == .notFound && !model.startsAtLogin)

        model.setStartAtLogin(true)
        #expect(item.registered == 1 && model.loginItemStatus == .enabled && model.startsAtLogin && model.alert == nil)
        model.setStartAtLogin(false)
        #expect(item.unregistered == 1 && model.loginItemStatus == .notRegistered && !model.startsAtLogin)

        item.next = .requiresApproval
        model.setStartAtLogin(true)
        #expect(model.loginItemStatus == .requiresApproval && model.startsAtLogin)
        #expect(model.alert?.title == model.settings.t(.loginItemApprovalTitle))
        let open = try #require(model.alert?.action)
        open()
        #expect(item.opened == 1)
        model.alert = nil

        model.setStartAtLogin(false)
        item.failure = CocoaError(.fileWriteNoPermission)
        model.setStartAtLogin(true)
        #expect(model.alert?.message.hasPrefix(model.settings.t(.loginItemFailed)) == true)
        #expect(!model.startsAtLogin)
        // Hiç kaydedilmemişken kapatmak bir şey silmeye çalışmaz.
        let before = item.unregistered
        model.setStartAtLogin(false)
        #expect(item.unregistered == before)
    }
}

@MainActor
final class FakeLoginItem: LoginItemControl {
    var status: SMAppService.Status = .notFound
    var next: SMAppService.Status = .enabled
    var failure: (any Error)?
    var registered = 0
    var unregistered = 0
    var opened = 0

    func register() throws {
        if let failure { throw failure }
        registered += 1
        status = next
    }

    func unregister() throws {
        unregistered += 1
        status = .notRegistered
    }

    func openSystemSettings() { opened += 1 }
}
