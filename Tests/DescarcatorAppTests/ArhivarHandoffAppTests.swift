// SPDX-License-Identifier: GPL-3.0-only
import Foundation
import Testing
@testable import Descarcator
@testable import DescarcatorCore

/// Madde 76: Arhivar'ın penceresiz "Buraya Çıkar" isteği. Kurulu Arhivar destekliyorsa istek gönderilir ve arşiv başına
/// sonuç Finder hizmetinin sonucu gibi kullanılır (kısa bildirim, yolsuz App Log satırı); desteklemiyorsa ya da isteği
/// almazsa Finder hizmeti. Hiçbir uygulama açılmaz, hiçbir Apple olayı gönderilmez, hiçbir bildirim dinlenmez
/// (`ArchiveHandoffRecorder`; sonuçlar `arhivarResultsArrived` ile doğrudan verilir).
@Suite @MainActor struct ArhivarHandoffAppTests {
    private static func extractAction(_ model: AppModel, _ ids: [TransferID]) throws -> ArchiveAction {
        try #require(model.archiveActions(for: Set(ids)).first { $0.kind == .extractHere })
    }

    private static func expectNoPaths(_ model: AppModel, _ fixture: ArchiveFixture) {
        for entry in model.appLog.entries where entry.message.hasPrefix("Arhivar") || entry.message.hasPrefix("Archives handed over") {
            let text = entry.message + (entry.detail ?? "")
            #expect(!text.contains(fixture.root.path) && !text.contains("paket") && !text.contains("yedek"))
        }
    }

    @Test func extractHereSendsABackgroundRequestWhenArhivarSupportsIt() async throws {
        let fixture = try ArchiveFixture()
        let (model, _, cleanUp) = try ArchiveFixture.makeModel()
        defer { cleanUp() }
        let recorder = ArchiveHandoffRecorder()
        recorder.install(on: model)
        recorder.backgroundSupported = true
        model.injectForPreview(fixture.transfers)
        let toasts = model.shownToasts.count
        await model.performArchiveAction(try Self.extractAction(model, [fixture.zip.id, fixture.tarball.id, fixture.sevenZip.id]))

        // Liste sırasıyla tek istek; Finder hizmeti çağrılmaz.
        let urls = [fixture.url(fixture.zip), fixture.url(fixture.tarball), fixture.url(fixture.sevenZip)]
        #expect(recorder.calls == [.init(kind: .extractHere, urls: urls, app: "Arhivar", activates: false,
                                         quarantined: [false, false, false], background: true)])
        let requestID = try #require(recorder.requestIDs.first)
        #expect(model.pendingArhivarRequests == [requestID: .init(count: 3, appName: "Arhivar", automatic: false)])
        // Madde 493: "bitince diski çıkar" çıkarma sürerken beklemesi hizmetteki gibi.
        #expect(model.arhivarExtractions.count == 1)
        #expect(!model.appLog.entries.contains { $0.message.hasPrefix("Archive service call took") })
        let handoff = try #require(model.appLog.entries.last { $0.message.hasPrefix("Archives handed over") })
        #expect(handoff.message == "Archives handed over: extract here with Arhivar in the background, 3" && handoff.level == .info)

        // Hepsi çıkarıldı (biri uyarıyla): kısa bildirim yok, App Log'da yalnızca sayılar.
        model.arhivarResultsArrived(requestID: requestID, codes: ["extracted", "warnings", "extracted"])
        #expect(model.shownToasts.count == toasts)
        #expect(model.pendingArhivarRequests.isEmpty)
        let result = try #require(model.appLog.entries.last { $0.message.hasPrefix("Arhivar finished") })
        #expect(result.message == "Arhivar finished a background extract of 3 archive(s): 2 extracted, 1 warnings, 0 failed, 0 cancelled, 0 skipped")
        #expect(result.level == .info && result.detail == nil)
        // Kimlik bir kez kullanılır: aynı kimlikle gelen ikinci sonuç yok sayılır.
        model.arhivarResultsArrived(requestID: requestID, codes: ["failed", "failed", "failed"])
        #expect(model.shownToasts.count == toasts)
        Self.expectNoPaths(model, fixture)
    }

    /// Çıkarılamayan (ya da Arhivar'ın arşiv saymadığı) arşivler uygulamanın dilinde kısa bildirimle söylenir; kullanıcının
    /// Arhivar'da durdurdukları söylenmez.
    @Test(arguments: ["tr", "en", "ro"])
    func failedArchivesAreToldInTheAppLanguage(language: String) async throws {
        let fixture = try ArchiveFixture()
        let (model, settings, cleanUp) = try ArchiveFixture.makeModel(language)
        defer { cleanUp() }
        let recorder = ArchiveHandoffRecorder()
        recorder.install(on: model)
        recorder.backgroundSupported = true
        model.injectForPreview(fixture.transfers)
        let action = try Self.extractAction(model, [fixture.zip.id, fixture.sevenZip.id])

        await model.performArchiveAction(action)
        model.arhivarResultsArrived(requestID: try #require(recorder.requestIDs.last), codes: ["failed", "skipped"])
        #expect(model.shownToasts.last == settings.t(.toastArhivarExtractFailed, "Arhivar", 2, 2))
        #expect(model.shownToasts.last?.components(separatedBy: "Arhivar").count == 3, "uygulama adı iki yerde")
        let failed = try #require(model.appLog.entries.last { $0.message.hasPrefix("Arhivar finished") })
        #expect(failed.level == .warning && failed.message.hasSuffix("0 extracted, 0 warnings, 1 failed, 0 cancelled, 1 skipped"))

        let toasts = model.shownToasts.count
        await model.performArchiveAction(action)
        model.arhivarResultsArrived(requestID: try #require(recorder.requestIDs.last), codes: ["cancelled", "extracted"])
        #expect(model.shownToasts.count == toasts)
        #expect(model.appLog.entries.last { $0.message.hasPrefix("Arhivar finished") }?.level == .info)
        Self.expectNoPaths(model, fixture)
    }

    /// Penceresiz isteği bilmeyen (eski) Arhivar'da ve isteği almayan Arhivar'da Finder hizmeti kullanılır.
    @Test func theFinderServiceIsTheFallback() async throws {
        let fixture = try ArchiveFixture()
        let (model, _, cleanUp) = try ArchiveFixture.makeModel()
        defer { cleanUp() }
        let recorder = ArchiveHandoffRecorder()
        recorder.install(on: model)
        model.injectForPreview(fixture.transfers)
        let action = try Self.extractAction(model, [fixture.zip.id])
        let zip = fixture.url(fixture.zip)

        // Info.plist'inde anahtar olmayan Arhivar: yalnızca hizmet.
        await model.performArchiveAction(action)
        #expect(recorder.calls == [.init(kind: .extractHere, urls: [zip], app: "Arhivar", activates: nil, quarantined: [false])])
        #expect(model.pendingArhivarRequests.isEmpty && recorder.requestIDs.isEmpty)
        #expect(model.appLog.entries.last { $0.message.hasPrefix("Archives handed over") }?.message
                == "Archives handed over: extract here with Arhivar, 1")
        #expect(model.appLog.entries.contains { $0.message.hasPrefix("Archive service call took") })

        // Destekliyor ama isteği almadı (ör. Otomasyon izni reddedildi): istek, sonra hizmet; bekleyen istek kalmaz.
        recorder.calls = []
        recorder.backgroundSupported = true
        recorder.backgroundTakes = false
        await model.performArchiveAction(action)
        #expect(recorder.calls.map(\.background) == [true, false])
        #expect(recorder.calls.allSatisfy { $0.urls == [zip] })
        #expect(model.pendingArhivarRequests.isEmpty)
        let refused = try #require(model.appLog.entries.last { $0.message.hasPrefix("Arhivar did not take") })
        #expect(refused.level == .warning && refused.message.contains("NSCocoaErrorDomain 3328"))
        #expect(model.appLog.entries.last { $0.message.hasPrefix("Archives handed over") }?.message
                == "Archives handed over: extract here with Arhivar, 1")

        // Hizmet de almadıysa hizmetin kısa bildirimi.
        recorder.serviceTakes = false
        await model.performArchiveAction(action)
        #expect(model.shownToasts.last == model.settings.t(.toastArchiveServiceFailed, "Arhivar"))
        Self.expectNoPaths(model, fixture)
    }

    /// Dağıtık bildirimi oturumdaki her süreç gönderebilir: bilinmeyen kimlik ya da okunamayan sonuç bir şey göstermez.
    @Test func resultsFromOtherSendersOrUnreadableResultsAreIgnored() async throws {
        let fixture = try ArchiveFixture()
        let (model, _, cleanUp) = try ArchiveFixture.makeModel()
        defer { cleanUp() }
        let recorder = ArchiveHandoffRecorder()
        recorder.install(on: model)
        recorder.backgroundSupported = true
        model.injectForPreview(fixture.transfers)
        await model.performArchiveAction(try Self.extractAction(model, [fixture.zip.id]))
        let requestID = try #require(recorder.requestIDs.first)
        let toasts = model.shownToasts.count

        model.arhivarResultsArrived(requestID: "baska-bir-istek", codes: ["failed"])
        #expect(model.pendingArhivarRequests.keys.contains(requestID) && model.shownToasts.count == toasts)
        // Sayısı tutmayan ya da bilinmeyen kodlu sonuç: istek düşer, uyarı satırı, kısa bildirim yok.
        model.arhivarResultsArrived(requestID: requestID, codes: ["extracted", "bilinmeyen"])
        #expect(model.pendingArhivarRequests.isEmpty && model.shownToasts.count == toasts)
        #expect(model.appLog.entries.last?.message == "Arhivar sent an unreadable result for 1 archive(s)")
        #expect(ArhivarExtractHandoff.statuses(codes: ["extracted", "bilinmeyen"], count: 2) == nil)
        #expect(ArhivarExtractHandoff.statuses(codes: nil, count: 0) == nil)
        #expect(ArhivarExtractHandoff.statuses(codes: ["skipped"], count: 1) == [.skipped])
    }
}
