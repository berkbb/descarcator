// SPDX-License-Identifier: GPL-3.0-only
import Foundation
import Testing
@testable import DescarcatorCore

/// Aktarım süzgeci (madde 40).
@Suite struct TransferExclusionTests {
    /// Varsayılanlar `.DS_Store`, `._*` ve `.git`'i içerir ve Finder birimlerinin süzgecindeki bütün macOS üst veri adlarını
    /// (`VolumeUploadFilter`) kullanır: iki liste ayrışmaz.
    @Test func defaultsReuseTheVolumeMetadataNames() {
        let defaults = TransferExclusions.defaultPatterns
        #expect(defaults.contains(".DS_Store") && defaults.contains("._*") && defaults.contains(".git"))
        #expect(Set(defaults).isSuperset(of: VolumeUploadFilter.macOSMetadataNames))
        #expect(defaults.allSatisfy(TransferExclusions.isValid))
        #expect(VolumeUploadFilter.blocksName(VolumeUploadFilter.appleDoublePrefix + "x", allDotNames: false))
        // Web barındırmada gereken adlar varsayılan olarak atlanmaz.
        #expect(!defaults.contains(".htaccess") && !defaults.contains(".well-known"))
    }

    /// Madde 81: hazır listeler geçerli desenlerdir; eklenince yalnızca eksikleri listenin sonuna gelir.
    @Test func presetsMergeIntoTheEditableList() {
        for preset in ExclusionPreset.allCases { #expect(preset.patterns.allSatisfy(TransferExclusions.isValid), "\(preset)") }
        let merged = TransferExclusions.adding(.versionControl, to: TransferExclusions.defaultPatterns)
        #expect(merged == TransferExclusions.defaultPatterns + [".svn", ".hg"] && ExclusionPreset.versionControl.isIncluded(in: merged))
        #expect(TransferExclusions.adding(.versionControl, to: merged) == merged)
        #expect(TransferExclusions.rules(ExclusionPreset.developer.patterns).starts(with: ["node_modules/", "node_modules/**"]))
        let full = (0..<TransferExclusions.maxPatterns).map { "f\($0)" }
        #expect(TransferExclusions.adding(.developer, to: full) == full)
    }

    @Test func patternsAreParsedAndValidated() {
        let parsed = TransferExclusions.parse("""
          .DS_Store
        # açıklama satırı
        *.tmp

        {a,b
        [abc
        node_modules/
        .DS_Store
        """)
        #expect(parsed.patterns == [".DS_Store", "*.tmp", "node_modules/"])
        #expect(parsed.invalid == ["{a,b", "[abc"])
        #expect(TransferExclusions.isValid("{a,b}.log") && TransferExclusions.isValid("\\{literal"))
        #expect(!TransferExclusions.isValid("a}") && !TransferExclusions.isValid("") && !TransferExclusions.isValid("tail\\"))
        #expect(TransferExclusions.parse((0..<500).map { "p\($0)" }.joined(separator: "\n")).patterns.count == TransferExclusions.maxPatterns)
    }

    /// Her desen bir adı ve o adlı klasörün içini dışlar; `_filter` yalnızca klasör aktarımlarına gönderilir.
    @Test func folderJobsCarryTheFilter() async throws {
        #expect(TransferExclusions.rules([".git", "cache/", "build/**"]) == [".git", ".git/**", "cache/", "cache/**", "build/**"])
        #expect(TransferExclusions.filter([]) == nil)
        #expect(TransferExclusions.filter([".git"], extraRules: ["/.descarcator-sync-backups/**"])
            == ["ExcludeRule": ["/.descarcator-sync-backups/**", ".git", ".git/**"]])
        let transport = FakeTransport([FakeTransport.json(["jobid": 1]), FakeTransport.json(["jobid": 2])])
        let client = RcloneClient(port: 1, user: "u", password: "p", transport: transport)
        let folder = RcloneSpec(srcFs: "/Users/x/site", srcRemote: nil, dstFs: "srv:site", dstRemote: nil, isDirectory: true)
        _ = try await folder.start(with: client, exclusions: [".DS_Store", "._*"])
        let file = RcloneSpec(srcFs: "/Users/x", srcRemote: ".DS_Store", dstFs: "srv:", dstRemote: ".DS_Store", isDirectory: false)
        _ = try await file.start(with: client, exclusions: [".DS_Store"])
        #expect(transport.recorded[0].url.path == "/sync/copy")
        #expect(transport.recorded[0].body["_filter"] == ["ExcludeRule": [".DS_Store", ".DS_Store/**", "._*", "._*/**"]])
        #expect(transport.recorded[1].url.path == "/operations/copyfile" && transport.recorded[1].body["_filter"] == nil,
                "tek tek seçilen dosya süzülmez")
    }
}
