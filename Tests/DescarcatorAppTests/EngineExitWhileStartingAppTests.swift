// SPDX-License-Identifier: GPL-3.0-only
import Foundation
import Testing
@testable import Descarcator
@testable import DescarcatorCore

/// Motor, `startEngine` daha bitmeden (RPC yanıt verdikten sonra, durum hâlâ "başlatılıyor" iken) kapanırsa çıkış bildirimi
/// kaybolmaz: motor çalışıyor gösterilmez, "beklenmedik biçimde durdu" iletisi ve Yeniden Başlat sunulur. Önceden bildirim
/// yalnızca durum "çalışıyor" iken işleniyordu; başlatma sürerken gelen bildirim atılıyor ve motor sonsuza dek çalışıyor
/// görünüyordu.
extension AppModelTests {
    @Test func engineThatExitsWhileStartingIsNotShownAsRunning() async throws {
        let fixture = try await Fixture()
        defer { await fixture.cleanUp() }
        let model = fixture.model
        await model.launch()
        #expect(model.engineStates[.rclone]?.isRunning == true)
        await model.stopEngine(.rclone)

        // Çıkış bildirimi, servis başlatmayı bitirmeden gelir (süreç izleyicisinin ana aktöre atladığı an gibi).
        let start = Task { await model.startEngine(.rclone) }
        while model.engineStates[.rclone] != .starting { await Task.yield() }
        model.engineExited(.rclone, diagnostic: "son satır")
        await start.value
        let expected = fixture.settings.t(.engineStoppedUnexpectedly) + "\nson satır"
        #expect(model.engineStates[.rclone] == .failed(message: expected), "\(String(describing: model.engineStates[.rclone]))")

        // Saklanan çıkış yalnızca o başlatmaya aittir: sonraki başlatma olağan biçimde çalışır.
        await model.stopEngine(.rclone)
        await model.startEngine(.rclone)
        #expect(model.engineStates[.rclone]?.isRunning == true, "\(String(describing: model.engineStates[.rclone]))")
    }
}
