// SPDX-License-Identifier: GPL-3.0-only
import Foundation
import Testing
import UniformTypeIdentifiers
@testable import DescarcatorCore

/// Launch Services'in sahtesi (madde 70): kurulu uygulamalar, türlerin işleyicileri ve varsayılanları. Gerçek arama yapılmaz.
final class FakeArchiveLookup: ArchiveAppLookup {
    static let arhivar = URL(fileURLWithPath: "/Applications/Arhivar.app")
    static let archiveUtility = URL(fileURLWithPath: "/System/Library/CoreServices/Applications/Archive Utility.app")
    static let vlc = URL(fileURLWithPath: "/Applications/VLC.app")
    static let descarcator = URL(fileURLWithPath: "/Applications/Descarcator.app")

    var installed: [String: URL]
    /// Uzantı → türü açabilen uygulamalar (tür, kurulu uygulamalardan bağımsız olsun diye uzantısıyla tanınır: Arhivar'ın
    /// bildirdiği türler onsuz bir Mac'te dinamik türlere çözülür).
    var handlers: [String: [URL]]
    /// Uzantı → varsayılan uygulama.
    var defaults: [String: URL]
    var names: [URL: String] = [arhivar: "Arhivar", archiveUtility: "Archive Utility", vlc: "VLC", descarcator: "Descarcator"]
    var identifiers: [URL: String]
    private(set) var lookups = 0

    /// - Parameter arhivarIdentifier: Kurulu Arhivar'ın kimliği (1.5.2'den beri `com.babadogantech.arhivar`, ≤ 1.5.1
    ///   `net.babadogan.arhivar`).
    init(arhivar: Bool = true, arhivarIdentifier: String = "com.babadogantech.arhivar", arhivarHandles: Set<String>? = nil,
         defaults: [String: URL]? = nil) {
        installed = arhivar ? [arhivarIdentifier: Self.arhivar] : [:]
        identifiers = [Self.arhivar: arhivarIdentifier, Self.archiveUtility: "com.apple.archiveutility", Self.vlc: "org.videolan.vlc",
                       Self.descarcator: "com.babadogantech.descarcator"]
        let types = ["zip", "7z", "rar", "tar", "gz", "tgz", "001"]
        var handlers: [String: [URL]] = [:]
        for type in types {
            var apps = [Self.archiveUtility]
            if arhivar, arhivarHandles?.contains(type) ?? true { apps.append(Self.arhivar) }
            handlers[type] = apps
        }
        self.handlers = handlers
        self.defaults = defaults ?? Dictionary(uniqueKeysWithValues: types.map { ($0, Self.archiveUtility) })
    }

    func application(bundleIdentifier: String) -> URL? {
        lookups += 1
        return installed[bundleIdentifier]
    }

    func applications(toOpen type: UTType) -> [URL] { handlers[type.preferredFilenameExtension ?? ""] ?? [] }
    func defaultApplication(toOpen type: UTType) -> URL? { defaults[type.preferredFilenameExtension ?? ""] }
    func displayName(ofApplication url: URL) -> String { names[url] ?? url.deletingPathExtension().lastPathComponent }
    func bundleIdentifier(ofApplication url: URL) -> String? { identifiers[url] }
}

@Suite struct ArchiveKindTests {
    private func url(_ name: String) -> URL { URL(fileURLWithPath: "/Users/test/Downloads/" + name) }

    @Test func archivesAreKnownByTheirRealExtension() {
        for name in ["a.zip", "b.7z", "c.rar", "d.tar", "e.tar.gz", "f.tgz", "g.tar.bz2", "h.tbz2", "i.tar.xz", "j.txz", "k.tar.zst",
                     "l.lz4", "m.lzma", "n.Z", "o.cab", "p.cpio", "q.arj", "r.lzh", "s.lha", "T.ZIP", "film.part1.rar",
                     "film.part01.rar", "yedek.7z.001"] {
            #expect(ArchiveKinds.isArchive(url(name)), "\(name)")
        }
        // Disk görüntüleri, paketler, zip tabanlı belgeler, sonraki parçalar ve sıradan dosyalar arşiv değildir.
        for name in ["a.dmg", "b.iso", "c.img", "d.pkg", "e.deb", "f.rpm", "g.xip", "h.jar", "i.apk", "j.ipa", "k.docx", "l.epub",
                     "m.vhdx", "n.wim", "film.part2.rar", "film.part02.rar", "yedek.7z.002", "film.r00", "yedek.z01", "notes.txt",
                     "zip", "archive.zip.aria2", "archive.zip.part", "x.xar"] {
            #expect(!ArchiveKinds.isArchive(url(name)), "\(name)")
        }
    }

    @Test func splitArchivesAreOfferedButNotExtractedAutomatically() {
        #expect(ArchiveKinds.isSplitFirstVolume(url("film.part1.rar")) && ArchiveKinds.isSplitFirstVolume(url("yedek.7z.001")))
        #expect(!ArchiveKinds.isAutoExtractable(url("film.part1.rar")) && !ArchiveKinds.isAutoExtractable(url("yedek.7z.001")))
        #expect(ArchiveKinds.isAutoExtractable(url("a.zip")) && ArchiveKinds.isAutoExtractable(url("e.tar.gz")))
        #expect(ArchiveKinds.isAutoExtractable(url("plain.rar")) && !ArchiveKinds.isSplitFirstVolume(url("plain.rar")))
        #expect(!ArchiveKinds.isAutoExtractable(url("a.dmg")))
    }

    @Test func diskImagesConformToPublicArchiveSoTheTypeAloneIsNotEnough() throws {
        // macOS 26: dmg ve iso public.archive'a uyar (ve jar da); bu yüzden açık bir uzantı listesi kullanılır.
        #expect(try #require(UTType(filenameExtension: "dmg")).conforms(to: .archive))
        #expect(!ArchiveKinds.isArchive(url("a.dmg")))
    }
}

@Suite struct ArchiveAppResolutionTests {
    private let zip = URL(fileURLWithPath: "/Users/test/Downloads/a.zip")
    private let rar = URL(fileURLWithPath: "/Users/test/Downloads/c.rar")

    /// Madde 440: Arhivar 1.5.2 kimliğini değiştirdi; ikisi de Arhivar sayılır, bulunan kimlik saklanır, yenisi önce aranır.
    @Test(arguments: ["com.babadogantech.arhivar", "net.babadogan.arhivar"])
    func arhivarIsUsedWhenInstalledAndHandlingTheType(identifier: String) throws {
        let lookup = FakeArchiveLookup(arhivarIdentifier: identifier)
        let app = try #require(ArchiveApps.resolve(for: zip, lookup: lookup, excluding: "com.babadogantech.descarcator"))
        #expect(app == ArchiveApp(url: FakeArchiveLookup.arhivar, name: "Arhivar", bundleIdentifier: identifier))
        #expect(app.isArhivar && app.canExtractHere && app.opensOneArchiveAtATime && app.extractsWhenDone)
        #expect(lookup.lookups == (identifier == ArchiveApps.arhivarBundleIdentifier ? 1 : 2))
    }

    @Test func bothArhivarIdentifiersAreKnownAndTheNewOneWins() throws {
        #expect(ArchiveApps.arhivarBundleIdentifiers == ["com.babadogantech.arhivar", "net.babadogan.arhivar"])
        #expect(ArchiveApps.isArhivar("com.babadogantech.arhivar") && ArchiveApps.isArhivar("net.babadogan.arhivar"))
        #expect(!ArchiveApps.isArhivar("com.babadogantech.descarcator") && !ArchiveApps.isArhivar(nil)
                && !ArchiveApps.isArhivar("com.babadogantech.arhivar.quicklook"))
        // İki sürüm birden kuruluysa yeni kimlikli olan.
        let both = FakeArchiveLookup()
        let old = URL(fileURLWithPath: "/Applications/Arhivar 1.5.1.app")
        both.installed["net.babadogan.arhivar"] = old
        both.handlers["zip", default: []].append(old)
        #expect(try #require(ArchiveApps.resolve(for: zip, lookup: both)).bundleIdentifier == "com.babadogantech.arhivar")
        // Yeni kimlikli sürüm türü açmıyor, eskisi açıyor: eskisi.
        let oldOnly = FakeArchiveLookup(arhivarHandles: [])
        oldOnly.installed["net.babadogan.arhivar"] = old
        oldOnly.handlers["zip", default: []].append(old)
        let app = try #require(ArchiveApps.resolve(for: zip, lookup: oldOnly))
        #expect(app.url == old && app.bundleIdentifier == "net.babadogan.arhivar" && app.isArhivar)
    }

    @Test func theDefaultAppIsUsedWithoutArhivar() throws {
        let app = try #require(ArchiveApps.resolve(for: zip, lookup: FakeArchiveLookup(arhivar: false)))
        #expect(app.name == "Archive Utility" && app.bundleIdentifier == "com.apple.archiveutility")
        #expect(!app.isArhivar && !app.canExtractHere && !app.opensOneArchiveAtATime && app.extractsWhenDone)
    }

    @Test func theDefaultAppIsUsedWhenArhivarDoesNotHandleTheType() throws {
        let lookup = FakeArchiveLookup(arhivarHandles: ["zip"], defaults: ["rar": FakeArchiveLookup.vlc])
        #expect(try #require(ArchiveApps.resolve(for: zip, lookup: lookup)).isArhivar)
        let other = try #require(ArchiveApps.resolve(for: rar, lookup: lookup))
        #expect(other.name == "VLC" && !other.canExtractHere && !other.extractsWhenDone)
    }

    @Test func noAppMeansNoMenuItem() {
        let lookup = FakeArchiveLookup(arhivar: false, defaults: [:])
        #expect(ArchiveApps.resolve(for: zip, lookup: lookup) == nil)
        // Arhivar kurulu ama türü açmıyor ve varsayılan yok.
        #expect(ArchiveApps.resolve(for: rar, lookup: FakeArchiveLookup(arhivarHandles: [], defaults: [:])) == nil)
        // Descarcator kendisi varsayılan olsa da sayılmaz; arşiv olmayan dosyaya hiç bakılmaz.
        let own = FakeArchiveLookup(arhivar: false, defaults: ["zip": FakeArchiveLookup.descarcator])
        #expect(ArchiveApps.resolve(for: zip, lookup: own, excluding: "com.babadogantech.descarcator") == nil)
        let counting = FakeArchiveLookup()
        #expect(ArchiveApps.resolve(for: URL(fileURLWithPath: "/tmp/a.dmg"), lookup: counting) == nil && counting.lookups == 0)
    }

    @Test func appNamesDropTheBundleExtension() {
        #expect(ArchiveApps.appName(fromDisplayName: "Archive Utility.app") == "Archive Utility")
        #expect(ArchiveApps.appName(fromDisplayName: "Arşiv İzlencesi") == "Arşiv İzlencesi")
    }

    @Test func actionsGroupByAppInListOrder() {
        let arhivar = ArchiveApp(url: FakeArchiveLookup.arhivar, name: "Arhivar", bundleIdentifier: ArchiveApps.arhivarBundleIdentifier)
        let utility = ArchiveApp(url: FakeArchiveLookup.archiveUtility, name: "Archive Utility", bundleIdentifier: "com.apple.archiveutility")
        let ids = (1...4).map { TransferID(engine: .aria2, native: "000000000000000\($0)") }
        // Tek arşiv Arhivar'da: Aç ve Buraya Çıkar.
        #expect(ArchiveAction.actions(for: [(ids[0], arhivar)]).map(\.kind) == [.open, .extractHere])
        // Birden çok arşiv Arhivar'da: yalnızca Buraya Çıkar (Arhivar penceresi tek arşiv gösterir), sıra korunur.
        let several = ArchiveAction.actions(for: [(ids[2], arhivar), (ids[0], arhivar)])
        #expect(several == [ArchiveAction(kind: .extractHere, app: arhivar, transfers: [ids[2], ids[0]])])
        // Başka uygulama: yalnızca Aç, hepsiyle; uygulamalar ilk görüldükleri sırayla.
        let mixed = ArchiveAction.actions(for: [(ids[1], utility), (ids[0], arhivar), (ids[3], utility)])
        #expect(mixed == [ArchiveAction(kind: .open, app: utility, transfers: [ids[1], ids[3]]),
                          ArchiveAction(kind: .open, app: arhivar, transfers: [ids[0]]),
                          ArchiveAction(kind: .extractHere, app: arhivar, transfers: [ids[0]])])
        #expect(ArchiveAction.actions(for: []).isEmpty)
        #expect(Set(mixed.map(\.id)).count == mixed.count)
    }

    @Test func theAutomaticDecisionIsPersistedAndOldRecordsDecodeWithoutIt() throws {
        var record = TransferRecord(id: TransferID(engine: .aria2, native: "2089b05ecca3d829"), name: "a.zip", status: .completed)
        #expect(!record.archiveHandled)
        record.archiveHandled = true
        let decoded = try JSONDecoder().decode(TransferRecord.self, from: JSONEncoder().encode(record))
        #expect(decoded.archiveHandled)
        // Eski sürümün kaydı (alan yok) ve bozuk değer: çıkarılmamış sayılır.
        var object = try #require(try JSONSerialization.jsonObject(with: JSONEncoder().encode(record)) as? [String: Any])
        #expect(object["archiveHandled"] as? Bool == true)
        object["archiveHandled"] = nil
        let old = try JSONSerialization.data(withJSONObject: object)
        #expect(try !JSONDecoder().decode(TransferRecord.self, from: old).archiveHandled)
        object["archiveHandled"] = "yes"
        let odd = try JSONSerialization.data(withJSONObject: object)
        #expect(try !JSONDecoder().decode(TransferRecord.self, from: odd).archiveHandled)
    }
}

/// Madde 77: çok parçalı arşivin takımı ve klasör indirmesinin arşiv eylemleri.
@Suite struct SplitArchiveSetTests {
    @Test func aSetIsCompleteOnlyWhenEveryNumberedPartIsAFinishedDownload() throws {
        let rar = try #require(SplitArchiveSet(name: "Film.part1.rar"))
        #expect(rar.partNumber(of: "film.PART02.rar") == 2 && rar.partNumber(of: "dizi.part2.rar") == nil)
        #expect(rar.partNumber(of: "film.7z.002") == nil && rar.partNumber(of: "film.part2.rar.aria2") == nil)
        #expect(SplitArchiveSet(name: "film.rar") == nil && SplitArchiveSet(name: "film.zip") == nil && SplitArchiveSet(name: "film.r00") == nil)
        let seven = try #require(SplitArchiveSet(name: "yedek.7z.001"))
        #expect(seven.partNumber(of: "yedek.7z.003") == 3 && seven.partNumber(of: "yedek.001") == nil && seven.partNumber(of: "yedek.7z.0001") == nil)

        let parts = ["film.part1.rar", "film.part2.rar", "film.part3.rar"]
        let folder = parts + ["notlar.txt", "film.part3.rar.aria2"]
        func complete(_ first: String = "film.part1.rar", in names: [String] = folder, finished: [String] = parts,
                      pending: [String] = []) -> [String]? {
            SplitArchiveSet.completeParts(firstPart: first, folderNames: names, finished: Set(finished), pending: Set(pending))
        }
        #expect(complete() == parts)
        #expect(complete(finished: parts.map { $0.uppercased() }) == parts, "adlar büyük-küçük harf gözetmeden")
        #expect(complete(pending: ["film.part4.rar"]) == nil, "takımdan bir indirme sürüyor")
        #expect(complete(finished: Array(parts.prefix(2))) == nil, "bir parça bir indirmeye ait değil")
        #expect(complete(in: ["film.part1.rar", "film.part3.rar"]) == nil, "eksik numara")
        #expect(complete(in: ["film.part1.rar", "film.part01.rar", "film.part2.rar"]) == nil, "aynı numara iki kez")
        #expect(complete(in: ["film.part1.rar"]) == nil, "tek parça")
        #expect(complete("film.part2.rar") == nil, "birinci parça değil")
        #expect(complete("yedek.7z.001", in: ["yedek.7z.001", "yedek.7z.002"], finished: ["yedek.7z.001", "yedek.7z.002"])
            == ["yedek.7z.001", "yedek.7z.002"])
    }

    @Test func folderArchivesAreGroupedByAppLikeSelectedRows() {
        let arhivar = ArchiveApp(url: FakeArchiveLookup.arhivar, name: "Arhivar", bundleIdentifier: ArchiveApps.arhivarBundleIdentifier)
        let utility = ArchiveApp(url: FakeArchiveLookup.archiveUtility, name: "Archive Utility",
                                 bundleIdentifier: ArchiveApps.archiveUtilityBundleIdentifier)
        let id = TransferID(engine: .transmission, native: "7a1b8d2f3e4c6b7a8d9e0f1a2b3c4d5e6f7a8b77")
        let actions = ArchiveAction.folderActions(transfer: id, archives: [("a.zip", arhivar), ("b.cab", utility), ("c.rar", arhivar)])
        #expect(actions == [ArchiveAction(kind: .extractHere, app: arhivar, transfers: [id], folderItems: ["a.zip", "c.rar"]),
                            ArchiveAction(kind: .open, app: utility, transfers: [id], folderItems: ["b.cab"])])
        #expect(Set(actions.map(\.id)).count == actions.count)
        #expect(ArchiveAction.folderActions(transfer: id, archives: [("a.zip", arhivar)]).map(\.kind) == [.open, .extractHere])
        #expect(ArchiveAction.folderActions(transfer: id, archives: []).isEmpty)
    }
}
