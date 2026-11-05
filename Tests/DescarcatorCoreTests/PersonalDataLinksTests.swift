// SPDX-License-Identifier: GPL-3.0-only
import Foundation
import Synchronization
import Testing
@testable import DescarcatorCore

/// Kişisel veri dosyalarının ikinci adları (madde 90) ve başka uygulamaların kapları (madde 442). Her şey sahte bir ev
/// klasöründedir; kullanıcının gerçek klasörleri hiç okunmaz.
@Suite struct PersonalDataLinksTests {
    /// Taramanın okuduğu klasörler (okuyucu başka bir iş parçacığında çağrılabilir).
    final class ListedFolders: Sendable {
        let paths = Mutex<[String]>([])
    }

    /// Madde 442: kimlik taraması `Library/Containers` ve `Library/Group Containers`'ın yalnızca en üst düzeyini okur
    /// (adlar ve `lstat`): bir kabın içine inmek macOS'un "başka uygulamaların verileri" sorusunu açardı. Öteki korunan
    /// yerler eskisi gibi taranır, en üst düzeyde duran çok adlı bir dosya yine bulunur.
    @Test func identityWalkStopsAtTheTopOfAppContainers() throws {
        let workspace = try Workspace("PersonalDataLinks")
        let home = try workspace.mkdir("home")
        let key = try workspace.write("home/.ssh/id_test", Data("gizli anahtar".utf8))
        let inContainer = try workspace.write("home/Library/Containers/com.example.app/Data/Library/notlar.db", Data("kap".utf8))
        let inGroup = try workspace.write("home/Library/Group Containers/group.example/veri.db", Data("grup".utf8))
        let onTop = try workspace.write("home/Library/Containers/ust-duzey.db", Data("üst".utf8))
        let elsewhere = try workspace.mkdir("baska")
        for (original, name) in [(key, "anahtar"), (inContainer, "kap"), (inGroup, "grup"), (onTop, "ust")] {
            try FileManager.default.linkItem(at: original, to: elsewhere.appendingPathComponent(name))
        }
        let listed = ListedFolders()
        let links = PersonalDataLinks(home: home) { path in
            listed.paths.withLock { $0.append(path) }
            return DirectoryEntries.names(atPath: path)
        }
        // Kurallar gerçek yollardır (`/var` → `/private/var`).
        let real = EngineSandbox.resolved(home)
        let containers = real.appendingPathComponent("Library/Containers").path
        let groups = real.appendingPathComponent("Library/Group Containers").path
        let ssh = real.appendingPathComponent(".ssh").path
        #expect(links.topLevelOnly == [containers, groups])

        #expect(links.protectedOriginal(ofPath: elsewhere.appendingPathComponent("anahtar").path) == ssh)
        #expect(links.protectedOriginal(ofPath: elsewhere.appendingPathComponent("ust").path) == containers)
        #expect(links.protectedOriginal(ofPath: elsewhere.appendingPathComponent("kap").path) == nil, "kabın içi taranmaz")
        #expect(links.protectedOriginal(ofPath: elsewhere.appendingPathComponent("grup").path) == nil, "grup kabının içi taranmaz")

        let paths = listed.paths.withLock { $0 }
        #expect(paths.contains(containers) && paths.contains(groups) && paths.contains(ssh))
        #expect(!paths.contains { $0.hasPrefix(containers + "/") || $0.hasPrefix(groups + "/") }, "\(paths)")
        // Liste bir kez okunur (işlem başına tek tarama).
        let count = paths.count
        _ = links.protectedOriginal(ofPath: elsewhere.appendingPathComponent("anahtar").path)
        #expect(listed.paths.withLock { $0.count } == count)
        // Kaplar motorun kişisel veri kurallarında kalır (yolla yasak).
        for folder in PersonalDataLinks.appContainerFolders {
            #expect(EngineSandbox.personalDataFolders(home: home).contains(home.appendingPathComponent(folder).path))
        }
    }

    /// Tek adlı dosyalar ve klasörler taramaya yol açmaz; çok adlı sıradan dosya açar (bağlantı izlenmez).
    @Test func onlyMultiLinkRegularFilesNeedTheWalk() throws {
        let workspace = try Workspace("PersonalDataLinks")
        let single = try workspace.write("tek.txt", Data("a".utf8))
        let folder = try workspace.mkdir("klasor")
        let linked = try workspace.write("cok.txt", Data("b".utf8))
        try FileManager.default.linkItem(at: linked, to: workspace.url("cok-2.txt"))
        try FileManager.default.createSymbolicLink(at: workspace.url("bag"), withDestinationURL: linked)
        #expect(!PersonalDataLinks.needsIdentityCheck(atPath: single.path))
        #expect(!PersonalDataLinks.needsIdentityCheck(atPath: folder.path))
        #expect(!PersonalDataLinks.needsIdentityCheck(atPath: workspace.url("bag").path))
        #expect(!PersonalDataLinks.needsIdentityCheck(atPath: workspace.url("yok").path))
        #expect(PersonalDataLinks.needsIdentityCheck(atPath: linked.path))
    }
}
