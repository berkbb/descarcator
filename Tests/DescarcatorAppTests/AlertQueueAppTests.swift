// SPDX-License-Identifier: GPL-3.0-only
import Foundation
import Testing
@testable import Descarcator
@testable import DescarcatorCore

/// Uyarı sırası (madde 479): bir uyarı gösterilirken verilen yenisi onun yerine geçmez, sıraya girer; kapanınca sıradaki
/// gösterilir. Testler SwiftUI'nin sırasını izler: önce düğmenin işi, sonra kapanış (`alert = nil`).
extension AppModelTests {
    /// Düğmesiz bir bildiri sorunun yerine geçmez, ondan sonra gösterilir; sıradakinin tam aynısı eklenmez; aynı metinli
    /// iki soru (iki ayrı aktarımın) ikisi de sorulur; her düğmenin işi bir kez çalışır.
    @Test func alertsWaitTheirTurnAndExactDuplicatesAreDropped() async throws {
        let fixture = try await Fixture()
        defer { await fixture.cleanUp() }
        let model = fixture.model
        let settings = fixture.settings
        var answers: [String] = []
        func question(_ answer: String) -> AlertItem {
            AlertItem(title: settings.t(.datalessTitle), message: "Belgeler", actionTitle: settings.t(.datalessLeaveOut),
                      action: { answers.append(answer) })
        }
        let first = question("birinci")
        let plain = AlertItem(title: settings.t(.errorTitle), message: "Bağlantı kesildi")

        model.alert = first
        model.alert = plain
        #expect(model.alert?.id == first.id, "bildiri sorunun yerine geçmez")
        model.alert = AlertItem(title: settings.t(.errorTitle), message: "Bağlantı kesildi")
        model.alert = first
        #expect(model.alertQueue.count == 2, "tam aynısı eklenmez")
        let second = question("ikinci")
        model.alert = second
        #expect(model.alertQueue.map(\.id) == [first.id, plain.id, second.id], "aynı metinli soru kendi aktarımınındır")

        model.alert?.action?()
        model.alert = nil
        #expect(answers == ["birinci"])
        #expect(model.alert?.id == plain.id, "bildiri sorudan sonra gösterilir")
        model.alert = nil
        #expect(model.alert?.id == second.id)
        model.alert?.action?()
        model.alert = nil
        model.alert = nil
        #expect(answers == ["birinci", "ikinci"] && model.alert == nil && model.alertQueue.isEmpty)

        // Kapanan bildiri sırada değildir: aynı metin yeniden gösterilebilir.
        model.alert = AlertItem(title: settings.t(.errorTitle), message: "Bağlantı kesildi")
        #expect(model.alert?.message == "Bağlantı kesildi")
    }

    /// Arka arkaya iki klasör yüklemesinin iCloud soruları (madde 449) sırayla sorulur; her yanıt yalnızca kendi aktarımına
    /// gider: ilk yanıttan sonra ikinci aktarım hâlâ duraklatılmış, kendi sorusunu bekler.
    @Test func twoICloudQuestionsAreAskedInTurnAndEachAnswerReachesItsTransfer() async throws {
        let fixture = try await Fixture()
        defer { await fixture.cleanUp() }
        let model = fixture.model
        let settings = fixture.settings
        await model.launch()
        let server = try await Self.localServer(fixture, name: "sunucu")
        model.sidebarSelection = .remote("sunucu")
        model.selectRemote("sunucu")
        #expect(await waitUntil(model, timeout: 15) { model.mainBrowser.browser?.entries != nil })

        var injected: Set<String> = []
        var folders: [URL] = []
        for (name, cloud) in [("Belgeler", "bulut.pdf"), ("Resimler", "foto.heic")] {
            let folder = fixture.root.appendingPathComponent(name, isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try Data("yerel".utf8).write(to: folder.appendingPathComponent("yerel.txt"))
            try Data(count: 1024).write(to: folder.appendingPathComponent(cloud))
            injected.insert(EngineSandbox.resolved(folder).path + "/" + cloud)
            folders.append(folder)
        }
        SourceCheck.injectedDataless.withLock { $0.formUnion(injected) }
        defer { SourceCheck.injectedDataless.withLock { $0.subtract(injected) } }

        _ = await model.requestUpload(folders)?.value
        let title = settings.t(.datalessTitle)
        #expect(await waitUntil(model, timeout: 30) { model.alertQueue.filter { $0.title == title }.count == 2 })
        func transfer(_ name: String) throws -> Transfer { try #require(model.transfers.first { $0.name.hasSuffix(name) }) }

        let first = try #require(model.alert)
        let (firstName, secondName) = first.message.contains("Belgeler") ? ("Belgeler", "Resimler") : ("Resimler", "Belgeler")
        first.action?()
        model.alert = nil
        let second = try #require(model.alert)
        #expect(second.id != first.id && second.title == title && second.message.contains(secondName), "\(second.message)")
        let waiting = try transfer(secondName)
        #expect(waiting.status == .paused && model.records[waiting.id]?.rclone?.datalessAnswered != true, "ilk yanıt ona gitmez")

        second.action?()
        model.alert = nil
        #expect(model.alert == nil)
        #expect(await waitUntil(model, timeout: 30) {
            [firstName, secondName].allSatisfy { name in model.transfers.first { $0.name.hasSuffix(name) }?.status.isDone == true }
        })
        let clouds = ["Belgeler": "bulut.pdf", "Resimler": "foto.heic"]
        for name in [firstName, secondName] {
            let done = try transfer(name)
            #expect(done.status == .completed, "\(name): \(done.errorMessage ?? "")")
            #expect(done.leftOutICloud == [clouds[name] ?? ""], "\(name): \(done.leftOutICloud)")
            #expect(FileManager.default.fileExists(atPath: server.appendingPathComponent("\(name)/yerel.txt").path))
        }
        #expect(model.alert == nil, "her aktarım bir kez sorulur")
    }
}
