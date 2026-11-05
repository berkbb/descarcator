// SPDX-License-Identifier: GPL-3.0-only
import Foundation
import Testing
@testable import Descarcator
@testable import DescarcatorCore

/// Açılış gerçek motorlarla: Finder'dan bir .torrent ile açılan uygulamada ana pencerenin `.task`'ı (açılışı başlatan
/// görev) pencere yeniden kurulunca iptal edilir; açılış bundan etkilenmez ve dosya motorlar hazır olunca açılır
/// (2026-10-27 elle denemesi: üç motor boş bir hatayla "çalışmıyor" kaldı, ekleme penceresi motorsuz açıldı).
/// `AppModelTests` ile aynı sırada çalışır.
extension AppModelTests {
    @Test func cancellingTheTaskThatStartedTheLaunchStillStartsEveryEngine() async throws {
        let fixture = try await Fixture()
        defer { await fixture.cleanUp() }
        let model = fixture.model
        fixture.settings.showAddTorrentWindow = true
        let torrent = fixture.root.appendingPathComponent("acilis.torrent")
        try makeTorrent(name: "acilis.bin", data: Data(repeating: 7, count: 40_000)).write(to: torrent)

        let starter = Task { await model.launch() }
        // Finder'ın açtığı dosya motorlar başlarken gelir; açılışı başlatan görev hemen iptal edilir.
        await Task.yield()
        model.open([torrent])
        starter.cancel()
        #expect(model.addTorrentRequest == nil, "ekleme penceresi motorlar hazır olmadan açılmaz")
        await model.launch()

        #expect(EngineKind.allCases.allSatisfy { model.engineStates[$0]?.isRunning == true }, "\(model.engineStates)")
        #expect(!model.isStartingEngines)
        #expect(model.launchFinished)
        #expect(await waitUntil(model, timeout: 10) { model.addTorrentRequest?.items.count == 1 })
    }
}
