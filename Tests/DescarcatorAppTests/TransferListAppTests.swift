// SPDX-License-Identifier: GPL-3.0-or-later
import AppKit
import Foundation
import Testing
@testable import Descarcator
@testable import DescarcatorCore

/// Grup 11 modelle ve paketteki gerçek motorlarla (geçici klasörler, testlerin kendi sunucuları, ağa çıkılmaz):
/// etiketler ve gruplar (madde 21), sıralama (madde 26), izleme klasörü (madde 19), torrent dosyaları (madde 27), bitiş
/// işleri (madde 24).
@Suite(.serialized, .enabled(if: allEnginesAvailable))
@MainActor
struct TransferListAppTests {
    static let payload = Data((0..<300_000).map { UInt8(truncatingIfNeeded: $0 &* 13 &+ 5) })

    /// Etiketler: aria2 indirmesinin etiketi kayıtta, torrentinki Transmission'da durur; ikisi de yeniden açılışta kalır.
    /// Kenar çubuğundaki etiket listeyi süzer; grubun klasörü o etiketle eklenen aktarımlara verilir (klasör aria2'nin ve
    /// Transmission'ın kum havuzuna olağan izin akışıyla girer).
    @Test func labelsPersistAndGroupsChooseTheFolder() async throws {
        let fixture = try Fixture()
        defer { await fixture.cleanUp() }
        let model = fixture.model
        fixture.settings.showAddTorrentWindow = false
        try bindAppTransmissionToLoopback(fixture)
        await model.launch()
        let www = fixture.root.appendingPathComponent("www", isDirectory: true)
        try FileManager.default.createDirectory(at: www, withIntermediateDirectories: true)
        try Self.payload.write(to: www.appendingPathComponent("etiketli.bin"))
        let (server, port) = try await fixture.serve(www)

        // Grubun klasörü kum havuzunun henüz bilmediği bir klasör: motorlar boşken izinle yeniden başlar.
        let films = fixture.root.appendingPathComponent("Filmler klasörü", isDirectory: true)
        try FileManager.default.createDirectory(at: films, withIntermediateDirectories: true)
        model.setDownloadFolder(films, forLabel: " Filmler ")
        #expect(fixture.settings.labelGroups == [LabelGroup(name: "Filmler", downloadFolder: films.standardizedFileURL.path)])
        model.sidebarSelection = .label("Filmler")
        model.beginAddLinks("http://127.0.0.1:\(port)/etiketli.bin")
        let request = try #require(model.addLinksRequest)
        #expect(request.label == "Filmler" && request.directory == films.standardizedFileURL)
        let link = try #require(LinkClassifier.classify(request.text))
        #expect(await model.add([link], directory: request.directory, labels: [try #require(request.label)]).isEmpty)
        let aria2 = try #require(model.transfers.first { $0.engine == .aria2 })
        #expect(await waitUntil(model) { model.transfer(aria2.id)?.status == .completed })
        #expect(try Data(contentsOf: films.appendingPathComponent("etiketli.bin")) == Self.payload)
        #expect(model.transfer(aria2.id)?.labels == ["Filmler"] && model.records[aria2.id]?.labels == ["Filmler"])

        // Torrent (bu etiket seçiliyken açılan .torrent): grubun klasörüne, etiketiyle eklenir.
        let torrentFile = fixture.root.appendingPathComponent("dizi.torrent")
        try makeTorrent(name: "dizi.bin", data: Self.payload).write(to: torrentFile)
        model.open([torrentFile])
        #expect(await waitUntil(model) { model.transfers.contains { $0.engine == .transmission } })
        let torrent = try #require(model.transfers.first { $0.engine == .transmission })
        #expect(await waitUntil(model) { model.transfer(torrent.id)?.directory?.standardizedFileURL == films.standardizedFileURL })
        #expect(model.transfer(torrent.id)?.labels == ["Filmler"])
        let daemonLabels = { () async -> [String] in
            ((try? await model.transmission.client?.torrents(fields: ["hashString", "labels"], hashes: [torrent.id.native]))?.first?["labels"]?
                .array ?? []).compactMap(\.string)
        }
        #expect(await daemonLabels() == ["Filmler"])

        // Etiket eklemek ve kaldırmak: torrentte Transmission'a, aria2'de kayda yazılır; kenar çubuğu süzer.
        #expect(await model.applyLabels([(torrent.id, ["Filmler", "Seriale"]), (aria2.id, ["Muzică"])]))
        #expect(await daemonLabels() == ["Filmler", "Seriale"])
        await model.refresh()
        #expect(model.allLabels == ["Filmler", "Muzică", "Seriale"])
        #expect(model.count(forLabel: "Filmler") == 1 && model.count(forLabel: "Muzică") == 1)
        model.sidebarSelection = .label("Muzică")
        #expect(model.visibleTransfers.map(\.id) == [aria2.id])
        model.sidebarSelection = .label("Seriale")
        #expect(model.visibleTransfers.map(\.id) == [torrent.id])
        model.searchText = "yok"
        #expect(model.transferListEmptyState == .labelSearch(query: "yok", label: "Seriale"))
        model.searchText = ""
        model.setLabel("a,b", applied: true, on: [torrent.id])
        try await Task.sleep(for: .milliseconds(300))
        #expect(await daemonLabels() == ["Filmler", "Seriale"], "virgüllü etiket gönderilmez")

        // Yeniden açılış: aria2'nin etiketi transfers.json'dan, torrentinki Transmission'dan.
        await fixture.shutdown()
        await server.terminate(gracePeriod: 2)
        let reopened = try Fixture(root: fixture.root, suite: fixture.suite, keychain: fixture.keychain)
        defer { await reopened.cleanUp() }
        await reopened.model.launch()
        #expect(await waitUntil(reopened.model) {
            reopened.model.transfer(aria2.id)?.labels == ["Muzică"] && reopened.model.transfer(torrent.id)?.labels == ["Filmler", "Seriale"]
        })
        #expect(reopened.settings.labelGroups.map(\.name) == ["Filmler"])

        // Etiketi her yerden kaldırmak aktarımlara ve dosyalara dokunmaz.
        await reopened.model.removeLabelEverywhere("Filmler")
        #expect(reopened.model.transfer(torrent.id)?.labels == ["Seriale"])
        #expect(reopened.settings.labelGroups.isEmpty)
        #expect(FileManager.default.fileExists(atPath: films.appendingPathComponent("etiketli.bin").path))
        #expect(reopened.model.transfers.count == 2)
    }
}
