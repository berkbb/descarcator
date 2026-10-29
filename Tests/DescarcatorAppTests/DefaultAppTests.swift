// SPDX-License-Identifier: GPL-3.0-or-later
import AppKit
import Foundation
import SwiftUI
import Testing
import UniformTypeIdentifiers
@testable import Descarcator
@testable import DescarcatorCore

/// Ayarlar › Genel › Varsayılan Yap (madde 63): .torrent, .metalink, .meta4 ve magnet:. Launch Services yalnızca sahte
/// `DefaultAppControl` üzerinden çağrılır; gerçek `setDefaultApplication` bu testlerde asla çağrılmaz.
@MainActor @Suite struct DefaultAppTargetTests {
    /// Bildirilen iki tür önce gelir; uzantılardan çözülen türler kimliğe göre tekilleşir; başka bir uygulamanın `.meta4`
    /// türü eklenir; dinamik ve genel sistem türleri atlanır.
    @Test func typesAreDeclaredFirstDeduplicatedAndSkipDynamicAndSystemTypes() throws {
        let torrent = UTType(importedAs: "org.bittorrent.torrent")
        let metalink = UTType(importedAs: "org.metalinker.metalink")
        let otherMeta4 = UTType(importedAs: "com.example.other-app.meta4")
        let dynamic = try #require(UTType(filenameExtension: "descarcator-test-\(UUID().uuidString.prefix(8))"))
        #expect(dynamic.isDynamic)

        // Her uzantı bildirilen türe çözülür: yalnızca iki tür kalır.
        let same = DefaultAppTargets.types(identifier: { UTType(importedAs: $0) },
                                           fileExtension: { ["torrent": torrent, "metalink": metalink, "meta4": metalink][$0] })
        #expect(same.map(\.type.identifier) == ["org.bittorrent.torrent", "org.metalinker.metalink"])
        #expect(same.map(\.label) == [".torrent", ".metalink"])

        // Başka bir uygulama .meta4'ü kendi türüyle bildirmiş; .metalink hiçbir türe çözülmüyor (dinamik).
        let other = DefaultAppTargets.types(identifier: { UTType(importedAs: $0) },
                                            fileExtension: { ["torrent": torrent, "metalink": dynamic, "meta4": otherMeta4][$0] })
        #expect(other.map(\.type.identifier) == ["org.bittorrent.torrent", "org.metalinker.metalink", "com.example.other-app.meta4"])
        #expect(other.map(\.label) == [".torrent", ".metalink", ".meta4"])

        // Genel sistem türleri ve dinamik türler asla devralınmaz; kayıtlı olmayan bildirilen tür kimliğiyle denenir.
        let system = DefaultAppTargets.types(identifier: { _ in nil },
                                             fileExtension: { ["torrent": .xml, "metalink": .data, "meta4": dynamic][$0] })
        #expect(system.map(\.type.identifier) == ["org.bittorrent.torrent", "org.metalinker.metalink"])
        #expect(DefaultAppTargets.urlSchemes == ["magnet"])
    }

    /// Bu Mac'te gerçek çözümleme (Launch Services'e yalnızca soru sorulur): iki bildirilen tür vardır, tekrar ve dinamik
    /// tür yoktur.
    @Test func realResolutionHasTheDeclaredTypesOnce() {
        let identifiers = DefaultAppTargets.types().map(\.type.identifier)
        #expect(Array(identifiers.prefix(2)) == ["org.bittorrent.torrent", "org.metalinker.metalink"])
        #expect(Set(identifiers).count == identifiers.count)
        #expect(!identifiers.contains { $0.hasPrefix("dyn.") || $0.hasPrefix("public.") })
    }

    /// Kodun türleri ve şeması Info.plist'in içe aktardıklarıyla, uzantıları ve URL şemalarıyla aynıdır.
    @Test func targetsMatchInfoPlist() throws {
        let data = try Data(contentsOf: packageRoot.appendingPathComponent("Support/Info.plist"))
        let plist = try #require(try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any])
        let imported = try #require(plist["UTImportedTypeDeclarations"] as? [[String: Any]])
        var extensions: [String: [String]] = [:]
        for declaration in imported {
            let identifier = try #require(declaration["UTTypeIdentifier"] as? String)
            let tags = try #require(declaration["UTTypeTagSpecification"] as? [String: Any])
            extensions[identifier] = tags["public.filename-extension"] as? [String] ?? []
        }
        #expect(Set(DefaultAppTargets.declaredTypes.map(\.identifier)) == Set(extensions.keys))
        for declared in DefaultAppTargets.declaredTypes {
            #expect(extensions[declared.identifier]?.first == declared.fileExtension)
        }
        #expect(Set(DefaultAppTargets.fileExtensions) == Set(extensions.values.flatMap { $0 }))
        let urlTypes = try #require(plist["CFBundleURLTypes"] as? [[String: Any]])
        let schemes = urlTypes.flatMap { $0["CFBundleURLSchemes"] as? [String] ?? [] }
        // Tarayıcı eklentisinin şeması (madde 8) uygulamanın kendisinindir, başka bir uygulama onu üstlenmez: Varsayılan Yap
        // yalnızca torrentleri, Metalink dosyalarını ve magnet bağlantılarını değiştirir.
        #expect(Set(DefaultAppTargets.urlSchemes) == Set(schemes).subtracting([BrowserLinkRequest.scheme]))
        #expect(schemes.contains(BrowserLinkRequest.scheme) && !DefaultAppTargets.urlSchemes.contains(BrowserLinkRequest.scheme))
    }

    /// Gerçek uygulama dışında (test süreci) gerçek çağrılar hiçbir şeyi değiştirmeden reddedilir; burada yalnızca
    /// koşul denetlenir, çağrı yapılmaz.
    @Test func workspaceDefaultsChangeOnlyInTheRealBundle() {
        #expect(Bundle.main.bundleIdentifier != AppInfo.bundleIdentifier)
        #expect(!WorkspaceDefaultApp().canChangeDefaults)
        #expect(WorkspaceDefaultApp(bundleIdentifier: AppInfo.bundleIdentifier).canChangeDefaults)
        #expect(!WorkspaceDefaultApp(bundleIdentifier: nil).canChangeDefaults)
    }
}

extension AppModelTests {
    /// Varsayılan Yap: her tür ve magnet: sahteye gider; biri başarısız olunca ötekiler yine ayarlanır ve uyarı hangisinin
    /// ayarlanamadığını söyler; hepsi başarısızsa yalnızca hata gösterilir.
    @Test func makeDefaultSetsEveryTypeAndTheMagnetSchemeAndReportsPartialFailures() async throws {
        let fixture = try Fixture()
        defer { await fixture.cleanUp() }
        let model = fixture.model
        // Modelin kendi varsayılanı gerçek çağrıları test sürecinde reddeder; hemen sahteyle değiştirilir.
        #expect((model.defaultApp as? WorkspaceDefaultApp)?.canChangeDefaults == false)
        let fake = FakeDefaultApp()
        model.defaultApp = fake
        let expected = DefaultAppTargets.types().map(\.type.identifier)

        await model.applyDefaultApp()
        #expect(fake.types == expected)
        #expect(fake.types.contains("org.bittorrent.torrent") && fake.types.contains("org.metalinker.metalink"))
        #expect(fake.schemes == ["magnet"])
        #expect(fake.appURLs.allSatisfy { $0 == Bundle.main.bundleURL })
        #expect(model.alert == nil && model.toast?.message == model.settings.t(.toastDefaultApp))

        // Metalink başarısız: torrent ve magnet: yine ayarlanır, uyarı .metalink'i adlandırır.
        fake.reset()
        model.toast = nil
        fake.failing = ["org.metalinker.metalink"]
        await model.applyDefaultApp()
        #expect(fake.types == expected && fake.schemes == ["magnet"])
        #expect(fake.succeeded.contains("org.bittorrent.torrent") && fake.succeeded.contains("magnet"))
        let partial = try #require(model.alert)
        #expect(partial.title == model.settings.t(.errorTitle))
        #expect(partial.message.hasPrefix(model.settings.t(.defaultAppPartlyFailed, ".metalink")))
        #expect(partial.message.contains(FakeDefaultApp.failure.localizedDescription))
        #expect(model.toast == nil)
        model.alert = nil

        // magnet: başarısız: dosya türleri ayarlanır, uyarı magnet:'i adlandırır.
        fake.reset()
        fake.failing = ["magnet"]
        await model.applyDefaultApp()
        #expect(model.alert?.message.hasPrefix(model.settings.t(.defaultAppPartlyFailed, "magnet:")) == true)
        #expect(fake.succeeded == expected)
        model.alert = nil

        // Hepsi başarısız: "ötekiler ayarlandı" denmez, yalnızca hata (bir kez) gösterilir.
        fake.reset()
        fake.failing = Set(expected + ["magnet"])
        await model.applyDefaultApp()
        #expect(fake.succeeded.isEmpty && fake.types == expected && fake.schemes == ["magnet"])
        #expect(model.alert?.message == FakeDefaultApp.failure.localizedDescription)
        #expect(model.toast == nil)
    }
}

/// Launch Services'in sahtesi: istenen kimlikleri ve şemaları kaydeder, `failing` içindekileri reddeder.
@MainActor
final class FakeDefaultApp: DefaultAppControl {
    static let failure = CocoaError(.fileWriteNoPermission)
    var failing: Set<String> = []
    var types: [String] = []
    var schemes: [String] = []
    var succeeded: [String] = []
    var appURLs: [URL] = []

    func reset() {
        failing = []
        types = []
        schemes = []
        succeeded = []
        appURLs = []
    }

    func setDefaultApplication(at appURL: URL, toOpen type: UTType) async throws {
        appURLs.append(appURL)
        types.append(type.identifier)
        if failing.contains(type.identifier) { throw Self.failure }
        succeeded.append(type.identifier)
    }

    func setDefaultApplication(at appURL: URL, toOpenURLsWithScheme scheme: String) async throws {
        appURLs.append(appURL)
        schemes.append(scheme)
        if failing.contains(scheme) { throw Self.failure }
        succeeded.append(scheme)
    }
}

/// Ayarlar › Genel'in Varsayılan Yap satırı her dilde Ayarlar penceresinin genişliğinde (600) ve daha darda düzenlenir.
/// Gruplu Form'un kendi yüksekliği yoktur (yükseklik verilmezse pencere 0 pt yüksekliğinde kalır ve hiçbir şey çizilmez):
/// pencere Ayarlar penceresinden yüksek tutulur. Her dil tek alt süreçte (reflexion episode 45).
@Suite struct DefaultAppLayoutTests {
    @Test(arguments: ["tr", "en", "ro"])
    func defaultAppRowLaysOut(language: String) async {
        await LayoutProcessSlots.shared.acquire()
        defer { Task { await LayoutProcessSlots.shared.release() } }
        let result = await #expect(processExitsWith: .success, observing: [\.standardErrorContent]) { [language = language as String] in
            DispatchQueue.global().asyncAfter(deadline: .now() + 60) { _exit(97) }
            let code = await MainActor.run { WindowLayoutHarness.runDefaultAppRow(language: language, widths: [520, 600]) }
            exit(code)
        }
        NetworkLayoutTests.report(result)
    }
}

extension WindowLayoutHarness {
    /// Ayarlar › Genel'in bütün satırlarını alan yükseklik.
    static let generalSettingsHeight: CGFloat = 1_400

    static func runDefaultAppRow(language: String, widths: [Int]) -> Int32 {
        withLogModel(language: language) { model, settings in
            for width in widths {
                let view = AnyView(GeneralSettings().environment(model).environment(settings))
                let code = fitsWidth(view, width: width, height: Int(generalSettingsHeight),
                                     name: "\(language)-settings-general-defaultApp-\(width)")
                if code != 0 { return code }
            }
            return 0
        }
    }
}
