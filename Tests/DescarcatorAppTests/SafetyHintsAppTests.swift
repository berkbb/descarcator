// SPDX-License-Identifier: GPL-3.0-only
import DescarcatorCore
import Foundation
import Testing
@testable import Descarcator

/// Madde 132 ve 129: seçilen bir motor dosyası yanıt vermeyince macOS'un onu engelliyor olabileceği, seçilen bir klasöre
/// neden yazılamayacağı. Motor, sınamanın geçici klasöründe hemen çıkan küçük bir betiktir; gerçek motor başlatılmaz.
@MainActor @Suite struct SafetyHintsAppTests {
    private func makeModel() throws -> (model: AppModel, settings: AppSettings, root: URL, cleanUp: () -> Void) {
        let store = try TestDefaults("DescarcatorHints")
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(store.name, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let settings = AppSettings(defaults: store.defaults, bundle: Bundle(url: packageRoot.appendingPathComponent("Resources")) ?? .main)
        settings.language = .en
        let model = AppModel(settings: settings, supportDirectory: root.appendingPathComponent("support", isDirectory: true),
                             keychain: RcloneKeychain(keychain: root.appendingPathComponent("unused.keychain")), appLog: AppLog(directory: nil))
        return (model, settings, root, {
            store.remove()
            try? FileManager.default.removeItem(at: root)
        })
    }

    @Test func aChosenEngineThatDoesNotAnswerPointsToPrivacyAndSecurity() async throws {
        let setup = try makeModel()
        defer { setup.cleanUp() }
        let hint = setup.settings.t(.errorEngineMayBeBlocked)
        #expect(hint.contains("Privacy & Security") && hint.contains("Open Anyway"))
        // Sürümünü söylemeden çıkan seçilmiş "motor" (Gatekeeper'ın öldürdüğü bir dosya da böyle görünür).
        let engine = setup.root.appendingPathComponent("aria2c")
        try Data("#!/bin/sh\nexit 0\n".utf8).write(to: engine)
        #expect(chmod(engine.path, 0o755) == 0)
        setup.settings.setCustomEnginePath(engine.path, for: .aria2)
        await setup.model.startEngine(.aria2)
        guard case .failed(let message) = setup.model.engineStates[.aria2] else {
            Issue.record("betik motor olarak başlamamalıydı")
            return
        }
        #expect(message.hasSuffix("\n" + hint), "\(message)")
        #expect(setup.model.engineStartFailure(.aria2, EngineError.notResponding("")).hasSuffix(hint))
        // Kum havuzu sorunu (kullanıcıya ayrıca sorulur) ve bulunamayan dosya ipucu almaz.
        #expect(!setup.model.engineStartFailure(.aria2, EngineError.launchFailed("Operation not permitted")).contains(hint))
        #expect(!setup.model.engineStartFailure(.aria2, EngineError.notFound(.aria2)).contains(hint))
        // Paketteki motor: macOS'un engellediği bir dosya değildir.
        setup.settings.setCustomEnginePath(nil, for: .aria2)
        #expect(!setup.model.engineStartFailure(.aria2, EngineError.notResponding("")).contains(hint))
    }

    @Test func aChosenFolderThatCannotBeWrittenSaysWhy() throws {
        let setup = try makeModel()
        defer { setup.cleanUp() }
        let settings = setup.settings
        #expect(settings.chosenFolderProblem(.readOnlyVolume).contains("read-only"))
        #expect(settings.chosenFolderProblem(.locked).contains("locked"))
        #expect(settings.chosenFolderProblem(.noPermission).contains("permission"))
        let texts = Set(FolderPrivacy.WriteProblem.allCases.map(settings.chosenFolderProblem))
        #expect(texts.count == FolderPrivacy.WriteProblem.allCases.count)
    }
}
