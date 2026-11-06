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

    /// Madde 473: Takvim ve Kişiler klasörleri (`Library/Calendars`, `Library/Application Support/AddressBook`) hiç
    /// listelenmez; macOS onları kendi izinleriyle korur. Klasörlerin kendisi motorun kurallarında kalır.
    @Test func identityWalkNeverListsCalendarsOrContacts() throws {
        let workspace = try Workspace("PersonalDataLinks")
        let home = try workspace.mkdir("home")
        let event = try workspace.write("home/Library/Calendars/takvim.ics", Data("etkinlik".utf8))
        let card = try workspace.write("home/Library/Application Support/AddressBook/kisi.vcf", Data("kişi".utf8))
        let key = try workspace.write("home/.ssh/id_test", Data("gizli anahtar".utf8))
        let elsewhere = try workspace.mkdir("baska")
        for (original, name) in [(event, "takvim"), (card, "kisi"), (key, "anahtar")] {
            try FileManager.default.linkItem(at: original, to: elsewhere.appendingPathComponent(name))
        }
        let listed = ListedFolders()
        let links = PersonalDataLinks(home: home) { path in
            listed.paths.withLock { $0.append(path) }
            return DirectoryEntries.names(atPath: path)
        }
        let real = EngineSandbox.resolved(home)
        let prompting = PersonalDataLinks.promptingFolders.map { real.appendingPathComponent($0).path }
        #expect(links.unlisted == Set(prompting))
        #expect(links.protectedOriginal(ofPath: elsewhere.appendingPathComponent("anahtar").path) == real.appendingPathComponent(".ssh").path)
        #expect(links.protectedOriginal(ofPath: elsewhere.appendingPathComponent("takvim").path) == nil)
        #expect(links.protectedOriginal(ofPath: elsewhere.appendingPathComponent("kisi").path) == nil)
        let paths = listed.paths.withLock { $0 }
        #expect(!paths.contains { path in prompting.contains { path == $0 || path.hasPrefix($0 + "/") } }, "\(paths)")
        for folder in PersonalDataLinks.promptingFolders {
            #expect(EngineSandbox.personalDataFolders(home: home).contains(home.appendingPathComponent(folder).path))
        }
    }

    /// Madde 361: büyük ve okunabilir bir `Library/Mail` kimlik taramasının sınırını tek başına tüketemez. Her korunan yer kalan
    /// sınırın eşit payını alır: küçük sınırla Mail'den sonra gelen Signal klasöründeki dosyanın ikinci adı yine tanınır; geniş
    /// sınırda küçük yerlerin artanı Mail'e kalır ve Mail'in derindeki dosyası da tanınır.
    @Test func aLargeMailFolderCannotUseUpTheIdentityLimit() throws {
        let workspace = try Workspace("PersonalDataLinks")
        let home = try workspace.mkdir("home")
        for index in 0..<150 { try workspace.write("home/Library/Mail/V10/posta-\(index).emlx", Data("ileti".utf8)) }
        let mail = try workspace.write("home/Library/Mail/V10/zz/derin.emlx", Data("derin".utf8))
        let signal = try workspace.write("home/Library/Application Support/Signal/db.sqlite", Data("sohbet".utf8))
        let key = try workspace.write("home/.ssh/id_test", Data("gizli anahtar".utf8))
        let elsewhere = try workspace.mkdir("baska")
        for (original, name) in [(mail, "posta"), (signal, "sohbet"), (key, "anahtar")] {
            try FileManager.default.linkItem(at: original, to: elsewhere.appendingPathComponent(name))
        }
        let real = EngineSandbox.resolved(home)
        let small = PersonalDataLinks(home: home, limit: 120)
        #expect(small.protectedOriginal(ofPath: elsewhere.appendingPathComponent("anahtar").path) == real.appendingPathComponent(".ssh").path)
        #expect(small.protectedOriginal(ofPath: elsewhere.appendingPathComponent("sohbet").path)
            == real.appendingPathComponent("Library/Application Support/Signal").path, "Mail sınırı tüketmedi")
        let wide = PersonalDataLinks(home: home, limit: 1_000)
        #expect(wide.protectedOriginal(ofPath: elsewhere.appendingPathComponent("posta").path) == real.appendingPathComponent("Library/Mail").path)
        #expect(wide.protectedOriginal(ofPath: elsewhere.appendingPathComponent("sohbet").path) != nil)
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
