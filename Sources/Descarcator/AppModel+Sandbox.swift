// SPDX-License-Identifier: GPL-3.0-only
import AppKit
import DescarcatorCore
import Foundation

// MARK: - Motor kum havuzu (madde 1)

/// Her motor `sandbox-exec` altında, uygulamanın ona verdiği klasörlerle çalışır (`EngineSandbox`). Kum havuzu motor
/// çalışırken genişletilemez: yeni bir indirme klasörü (ya da rclone yapılandırmasında yeni bir anahtar dosyası) motorun
/// yeniden başlatılmasını gerektirir. Bu yalnızca motor boştayken yapılır, süren aktarımlar hiçbir zaman kesilmez:
/// - aria2: indiren yok (sıradakiler oturum dosyasıyla korunur);
/// - Transmission: indiren ya da doğrulanan torrent yok (gönderen torrentler yeniden bağlanır, veri kaybolmaz);
/// - rclone: yanıtı beklenen çağrı ve süren iş yok (`RcloneService.isIdle`).
/// O zamana kadar yeni klasöre giden aktarım bekler (aria2 ve Transmission'da duraklatılmış eklenir, rclone'da sırada
/// kalır) ve "klasör izni bekleniyor" notunu gösterir.
extension AppModel {
    /// Profillerin klasörü (0700; profiller 0600). Motorlar burayı okuyamaz ve yazamaz.
    var sandboxDirectory: URL { supportDirectory.appendingPathComponent("sandbox", isDirectory: true) }
    /// rclone yapılandırmasından çıkan yollar (bir sonraki açılışta rcd ilk başlatmada bunlarla başlasın diye saklanır).
    var rcloneConfigPathsFile: URL { sandboxDirectory.appendingPathComponent("rclone-config-paths.json") }

    func isSandboxed(_ kind: EngineKind) -> Bool { settings.isSandboxed(kind) }

    // MARK: Profil girdileri

    /// Durum klasörleri ve uygulamanın dosyaları; her motor yalnızca kendisininkilere dokunur.
    private var stateFolders: [EngineKind: URL] {
        [.aria2: aria2.stateDirectory, .transmission: transmission.configDirectory, .rclone: rclone.stateDirectory]
    }

    /// Bu motorun okuyamayacağı ve yazamayacağı uygulama klasörleri ve dosyaları. `nil`: Finder birimleri.
    func privateItems(for kind: EngineKind?) -> (folders: [URL], files: [URL]) {
        var folders = EngineKind.allCases.filter { $0 != kind }.compactMap { stateFolders[$0] }
        // Düz metin yapılandırma yedekleri rclone'un durum klasöründedir; rclone'un kendisi de okuyamaz.
        folders.append(rclone.stateDirectory.appendingPathComponent("config-backups", isDirectory: true))
        folders.append(sandboxDirectory)
        // Günlükler (madde 51) uygulamanındır: motorlar onları yazmaz (borularla verir) ve okuyamaz.
        folders.append(logDirectory)
        // Oluşturulan torrentlerin hazırlık klasörü yalnızca transmission-create'indir (madde 5).
        folders.append(torrentCreationDirectory)
        // Paylaşılan .torrent kopyaları (madde 27) yalnızca uygulamanındır.
        folders.append(torrentShareDirectory)
        // Birimlerin önbelleği (sunucudaki dosyaların kopyaları) yalnızca birimlerindir.
        if kind != nil { folders.append(mountCacheDirectory) }
        if kind != .rclone {
            folders += [editingDirectory, quickLookDirectory, dragOutDirectory, stagingDirectory, syncBackupsDirectory]
            // Kestirmelerin yalnızca içeriğiyle verdiği dosyalar (madde 490) yalnızca rclone'un yükleyeceği kopyalardır.
            folders.append(shortcutFilesDirectory)
        }
        // aria2 ve Transmission bağlı Finder birimlerinden (sunucudaki dosyalar) okuyamaz.
        if kind == .aria2 || kind == .transmission { folders.append(mountRoot) }
        // İzleme klasörünün işlenmiş dosyaları (madde 19) kullanıcının yollarını tutar: uygulamanındır.
        // Motoru beklerken kaldırılan aktarımların kimlikleri (madde 524; torrent özetleri) de.
        var files = ["transfers.json", "running-processes.json", "statistics.json", "watch-folder.json", Self.pendingEngineRemovalsFile]
            .map { supportDirectory.appendingPathComponent($0) }
        // rclone yapılandırması (şifresizse oturum belirteçleri ve gizlenmiş parolalar) yalnızca rclone'undur.
        if kind == .aria2 || kind == .transmission { files.append(settings.rcloneConfigURL) }
        return (folders, files)
    }

    var stagingDirectory: URL { supportDirectory.appendingPathComponent("staging", isDirectory: true) }

    /// Motorun şu an yazabilmesi gereken klasörler (`grantCandidates`). Madde 520: korunan bir yerdeki klasör
    /// (`EngineSandbox.isProtectedPlace`) yalnızca kullanıcı izin verdiyse verilir; vermediyse bir kez sorulur
    /// (`askToGrant`) ve o klasörü kullanan aktarım bekler.
    ///
    /// rclone yapılandırmasının yerel hedefleri (`reportedGrantCandidates`) motorun bildirdiği klasörlerdir: korunan bir yerde
    /// olsun olmasın her biri bir kez kullanıcıya sorulur (Finder birimleri de yalnızca izin verilen hedefi alır).
    func requiredWritableFolders(for kind: EngineKind) -> [URL] {
        var seen = Set<String>()
        var granted = grantCandidates(for: kind).filter { folder in
            guard seen.insert(folder.standardizedFileURL.path).inserted else { return false }
            if mayGrant(folder) { return true }
            askToGrant(folder)
            return false
        }
        for folder in reportedGrantCandidates(for: kind) {
            if mayGrant(folder, reported: true) {
                if seen.insert(folder.standardizedFileURL.path).inserted { granted.append(folder) }
            } else {
                askToGrant(folder, reported: true)
            }
        }
        return granted
    }

    /// Motorun bildirdiği, kullanıcı onaylamadan verilmeyen klasörler: rclone yapılandırmasının yerel klasörlere giden
    /// bağlantılarının hedefleri (`config/dump`; yapılandırma dosyasını rclone kendisi de yazabilir).
    func reportedGrantCandidates(for kind: EngineKind) -> [URL] {
        guard kind == .rclone else { return [] }
        return (rcloneConfigPaths?.writable ?? []).map { URL(fileURLWithPath: $0, isDirectory: true) }
    }

    /// Motora verilecek klasörler: varsayılan indirme klasörü, aktarımlarının klasörleri, bekleyen yeni klasörler; rclone'da
    /// ayrıca düzenleme, Hızlı Bakış ve sürükleme (madde 457) klasörleri. Yerel klasörlere giden bağlantıların hedefleri
    /// burada değildir (`reportedGrantCandidates`).
    /// Madde 520: aktarımların klasörleri kayıtlarındandır (uygulamanın ya da kullanıcının verdiği), motorun bildirdiğinden
    /// değil (`TransferRecord.update(from:)` kaydın klasörünü değiştirmez).
    func grantCandidates(for kind: EngineKind) -> [URL] {
        var folders = [settings.downloadDirectory]
        // İndirme klasörü kurallarının klasörleri (madde 71) varsayılan klasör gibi önceden verilir: kurala uyan bir indirme
        // motor meşgulken de klasör izni beklemesin. Diski takılı olmayanlar disk gelince istenir.
        folders += folderRuleFolders.filter { !isOnMissingDisk($0) }
        // Yarım indirme klasörü (madde 22) yalnızca Transmission'ındır.
        if kind == .transmission, let incomplete = settings.incompleteDirectory { folders.append(incomplete) }
        for record in records.values where record.id.engine == kind { folders += sandboxFolders(for: record, configTargets: false) }
        folders += (pendingFolderGrants[kind] ?? []).sorted().map { URL(fileURLWithPath: $0, isDirectory: true) }
        if kind == .rclone {
            folders += [editingDirectory, quickLookDirectory, dragOutDirectory]
            // Klasör eşitleme (madde 31): çiftlerin yerel klasörleri ve Mac'teki yedekler.
            folders.append(syncBackupsDirectory)
            folders += syncPairs.map(\.localURL)
        }
        return folders
    }

    /// Bu aktarımın motorunun yazması gereken klasörler (yok: bitmiş indirme ya da sunucuya yükleme).
    /// - Parameter configTargets: false: yerel bir klasöre giden bağlantının hedefleri sayılmaz (motorun bildirdiği
    ///   klasörlerdir; izinleri `reportedGrantCandidates` üzerinden, kullanıcıya sorularak verilir).
    func sandboxFolders(for record: TransferRecord, configTargets: Bool = true) -> [URL] {
        let directory = record.directory.map { URL(fileURLWithPath: $0, isDirectory: true) }
        switch record.id.engine {
        // Torrentler bittikten sonra da doğrulanabilir, eksik parçaları yeniden indirilebilir. Yarım indirme klasöründeki
        // torrent bitince hedefine taşınır (madde 22).
        case .transmission:
            return (directory.map { [$0] } ?? []) + (record.finalDirectory.map { [URL(fileURLWithPath: $0, isDirectory: true)] } ?? [])
        case .aria2: return record.status == .completed ? [] : directory.map { [$0] } ?? []
        case .rclone:
            guard record.status != .completed else { return [] }
            // Eşitleme her yönde yerel klasöre (iki yönlü, indirme) ya da yedeklere yazar.
            if let run = record.rclone?.sync {
                return [URL(fileURLWithPath: run.localPath, isDirectory: true), syncBackupsDirectory]
            }
            if record.direction == .download { return directory.map { [$0] } ?? [] }
            // Yerel bir klasöre giden bağlantıya (alias, crypt…) yükleme o klasöre yazar.
            guard configTargets, let fs = record.rclone?.dstFs, let colon = fs.firstIndex(of: ":") else { return [] }
            return (rcloneConfigPaths?.targets[String(fs[..<colon])] ?? []).map { URL(fileURLWithPath: $0, isDirectory: true) }
        }
    }

    /// rclone'un okuması gereken, kişisel veri klasörlerindeki öğeler: yapılandırmanın adını verdiği anahtar dosyaları ve
    /// kimlik bilgisi klasörleri, parola komutunun anahtar zinciri.
    /// Madde 520 (d): yapılandırmayı rclone kendisi de yazabilir; adını verdiği öğe yalnızca kullanıcı izin verdiyse okunur
    /// (`readGrant`), vermediyse bir kez sorulur (`askToRead`). Anahtar zinciri dosyalarını uygulama belirler: sorulmaz.
    var rcloneReadableItems: [URL] {
        var items: [URL] = []
        for item in (rcloneConfigPaths?.readable ?? []).map({ URL(fileURLWithPath: $0) }) {
            switch readGrant(item) {
            case .granted: items.append(item)
            case .needsAnswer: askToRead(item)
            case .never: break
            }
        }
        return items + (rclonePasswordCommand == nil ? [] : rcloneKeychainFiles)
    }

    /// Madde 520 (b): uygulamanın çalıştırdığı (ya da çalıştırabileceği) programlar: uygulama paketi, paketteki, Ayarlar'da
    /// seçilen ve bulunan her motor, transmission-create. Hiçbir motorun kum havuzu bunlara ya da bunlara giden klasörlere
    /// yazdırmaz: `EngineLocator.probe`, torrent oluşturma ve uygulamanın kendisi onları kum havuzu dışında çalıştırır.
    var sandboxPrograms: [URL] {
        var programs: [URL] = []
        // Paket olarak çalışmıyorsa (geliştirme) yalnızca çalışan dosya: klasörünün tamamı kilitlenmez.
        if Bundle.main.bundleURL.pathExtension == "app" { programs.append(Bundle.main.bundleURL) }
        if let executable = Bundle.main.executableURL { programs.append(executable) }
        for kind in EngineKind.allCases {
            if let custom = settings.customEnginePath(kind), !custom.isEmpty { programs.append(URL(fileURLWithPath: custom)) }
            if let info = engineInfos[kind] { programs.append(info.url) }
            if let located = EngineLocator.locate(kind, customPath: nil) { programs.append(located.url) }
        }
        if let creator = torrentCreatorTool { programs.append(creator) }
        return programs
    }

    /// Tek seferlik çalıştırmaların (sürüm okuma, yapılandırma şifreleme) kum havuzu bilgisi (madde 520 (b)); motorun kum
    /// havuzu kapalıysa nil.
    func oneShotSandbox(for kind: EngineKind) -> (home: URL, launcher: URL)? {
        isSandboxed(kind) ? (sandboxHome, sandboxLauncher) : nil
    }

    /// Motorun kum havuzu bilgileri; kum havuzu kapalıysa nil.
    func sandboxSetup(for kind: EngineKind) -> SandboxSetup? {
        guard isSandboxed(kind) else { return nil }
        let items = privateItems(for: kind)
        return SandboxSetup(profileDirectory: sandboxDirectory, home: sandboxHome, privateFolders: items.folders, privateFiles: items.files,
                            writableFolders: requiredWritableFolders(for: kind), readableItems: kind == .rclone ? rcloneReadableItems : [],
                            launcher: sandboxLauncher, programs: sandboxPrograms)
    }

    /// Finder birimlerinin kum havuzu (rclone'un ayarını izler): önbellek ve bağlama noktası `RcloneMount`'ta eklenir.
    func mountSandboxSetup() -> SandboxSetup? {
        guard isSandboxed(.rclone) else { return nil }
        let items = privateItems(for: nil)
        // Madde 520: yapılandırmanın yerel hedefi yalnızca kullanıcı izin verdiyse (rclone'unkiyle aynı soru).
        return SandboxSetup(profileDirectory: sandboxDirectory, home: sandboxHome, privateFolders: items.folders, privateFiles: items.files,
                            writableFolders: (rcloneConfigPaths?.writable ?? []).map { URL(fileURLWithPath: $0, isDirectory: true) }
                                .filter { mayGrant($0, reported: true) },
                            readableItems: rcloneReadableItems, launcher: sandboxLauncher, programs: sandboxPrograms)
    }

    /// rclone başlamadan: önceki açılıştan saklanan yollar (yoksa yeniden başlatma gerekebilir) ve anahtar zinciri.
    func prepareRcloneSandbox(passwordCommand: String?) async {
        guard isSandboxed(.rclone) else { return }
        if rcloneConfigPaths == nil, let data = try? Data(contentsOf: rcloneConfigPathsFile) {
            rcloneConfigPaths = try? JSONDecoder().decode(RcloneConfigPaths.self, from: data)
        }
        rcloneKeychainFiles = passwordCommand == nil ? [] : await keychain.keychainFiles()
    }

    /// `config/dump`'tan çıkan yollar saklanır (bir sonraki açılışta rcd onlarla başlar). - Returns: Değişti mi.
    @discardableResult
    func rcloneConfigPathsChanged(_ paths: RcloneConfigPaths) -> Bool {
        guard paths != rcloneConfigPaths else { return false }
        rcloneConfigPaths = paths
        if let data = try? JSONEncoder().encode(paths), (try? PrivateFiles.directory(sandboxDirectory)) != nil {
            try? PrivateFiles.write(data, to: rcloneConfigPathsFile)
        }
        return true
    }

    // MARK: Klasör izinleri

    /// Motor bu klasöre şimdi yazabilir mi; değilse ve motor boştaysa onu bu klasöre izinle hemen yeniden başlatır.
    /// - Returns: false: aktarım beklemeli (motor meşgul; boşalınca `reconcileSandboxGrants` yeniden başlatır).
    ///
    /// rclone uçuşta bir rc çağrısı varken boş sayılmaz; yenilemenin kendi kısa çağrıları da sayılır (aynı bekleyen klasörü
    /// gören `reconcileSandboxGrants`'in `job/list` yoklaması da: iki yoklama aynı anda birbirini "meşgul" görür). Veri
    /// taşıyan aktarım ya da bağlantı kurulumu yoksa böyle bir çağrı kısa sürer: motor `folderAccessIdleAttempts` kez (100 ms
    /// arayla) yeniden yoklanır, başkasının başlattığı yeniden başlatma beklenir. Önceden tek yoklama yanlış zamana denk
    /// gelince iki yönlü eşitlemenin Karşılaştır'ı "rclone şu anda aktarım yapıyor" diye başarısız oluyordu (tam test
    /// koşularında `twoWaySyncNeverDeletesOrOverwritesForGood`; `rcloneFolderAccessWaitsForAShortCallInsteadOfFailing`).
    func prepareFolderAccess(_ folder: URL, for kind: EngineKind) async -> Bool {
        // Kum havuzu için süren bir yeniden başlatma beklenir (motor birkaç saniyede yeniden açılır).
        for _ in 0..<300 where sandboxRestarts.contains(kind) { try? await Task.sleep(for: .milliseconds(100)) }
        guard engineStates[kind]?.isRunning == true, let active = activeSandboxes[kind] else { return true }
        // Diski takılı olmayan klasör hiç oluşturulmaz (madde 67): boş bağlama noktasında sahte bir klasör başlangıç diskini
        // doldururdu. Aktarım diski bekler; disk gelince izin yeniden istenir.
        if isOnMissingDisk(folder) { return true }
        // Madde 520: korunan bir yerdeki klasör yalnızca kullanıcı izin verirse verilir (orada hiçbir şey oluşturulmaz);
        // o zamana dek aktarım bekler, izin gelince `reconcileSandboxGrants` motoru yeniden başlatır.
        guard mayGrant(folder) else {
            askToGrant(folder)
            return false
        }
        // Seçilen klasör önce uygulama tarafından oluşturulur: kum havuzundaki motor üst klasörlerine yazamaz.
        if !FileManager.default.fileExists(atPath: folder.path) {
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        }
        if active.allowsWriting(into: folder) { return true }
        pendingFolderGrants[kind, default: []].insert(folder.standardizedFileURL.path)
        for attempt in 1...Self.folderAccessIdleAttempts {
            if sandboxRestarts.contains(kind) { break }
            if await engineIsIdle(kind) {
                await restartForSandbox(kind, reason: "a new folder needs sandbox access", detail: folder.path)
                break
            }
            // Veri taşıyan bir aktarım uzun sürer: yeniden yoklamak yalnızca bekletirdi (aria2 ve Transmission'da hep böyledir).
            guard attempt < Self.folderAccessIdleAttempts, !engineMovesData(kind) else { break }
            try? await Task.sleep(for: .milliseconds(100))
        }
        // Yenilemenin başlattığı yeniden başlatma bu klasörü de kapsar (bekleyen izinlerdedir).
        for _ in 0..<300 where sandboxRestarts.contains(kind) { try? await Task.sleep(for: .milliseconds(100)) }
        return activeSandboxes[kind]?.allowsWriting(into: folder) ?? engineStates[kind]?.isRunning == true
    }

    /// `prepareFolderAccess`'in motoru yoklama sayısı (100 ms arayla, en çok 5 sn): yalnızca veri taşıyan aktarım yokken.
    static let folderAccessIdleAttempts = 50

    // MARK: Korunan yerlerdeki klasörler (madde 520)

    /// Kullanıcının izin verdiği klasörler (gerçek yollar): korunan yerlerdekiler ve rclone yapılandırmasının yerel
    /// hedefleri. Kum havuzu klasöründedir: motorlar okuyamaz ve yazamaz.
    var approvedFoldersFile: URL { sandboxDirectory.appendingPathComponent("approved-folders.json") }

    /// Bir klasörün kum havuzuna verilmesi.
    enum FolderGrant: Equatable {
        case granted
        /// Kullanıcı izin verirse verilir (sorulur).
        case needsAnswer
        /// Hiç verilmez ve sorulmaz: uygulamanın destek klasöründeki, motorlara ait olmayan yerler (profiller, kayıtlar,
        /// öbür motorların durumu).
        case never
    }

    /// Bu klasör kum havuzuna verilebilir mi.
    /// - Uygulamanın motorlara kendi verdiği klasörler (düzenleme, Hızlı Bakış, sürükleme, eşitleme yedekleri; `~/Library`'dedir)
    ///   sorulmadan verilir; destek klasörünün geri kalanı hiç verilmez (izin dosyası ve profiller oradadır).
    /// - Kullanıcının izin verdiği klasör (ya da onun içindeki) verilir.
    /// - Korunan bir yerdeki klasör (`EngineSandbox.isProtectedPlace`) ve motorun bildirdiği klasör (`reported`: rclone
    ///   yapılandırmasının hedefi) kullanıcıya sorulur. Önceki sürümlerin kayıtları da buradan geçer: korunan yerde olmayan
    ///   klasörleri eskisi gibi verilir, korunan yerdekiler bir kez sorulur.
    func folderGrant(_ folder: URL, reported: Bool = false) -> FolderGrant {
        // Gerçek yol her çağrıda çözülür: sorulmadan verilmiş bir klasörün yerine sonradan konan, korunan bir yere giden
        // sembolik bağ (motor, yazabildiği üst klasörde bunu yapabilir) eski yanıtla geçmesin.
        let path = EngineSandbox.resolved(folder).path
        func inside(_ root: String) -> Bool { path == root || path.hasPrefix(root + "/") }
        let roots = ownGrantRoots()
        if roots.granted.contains(where: inside) { return .granted }
        if inside(roots.support) { return .never }
        if approvedProtectedFolders().contains(where: inside) { return .granted }
        if reported { return .needsAnswer }
        // Yerin korunup korunmadığı gerçek yol başına bir kez hesaplanır (kişisel veri listesi uzundur).
        let isProtected = protectedPlaces[path] ?? EngineSandbox.isProtectedPlace(folder, home: sandboxHome)
        protectedPlaces[path] = isProtected
        return isProtected ? .needsAnswer : .granted
    }

    func mayGrant(_ folder: URL, reported: Bool = false) -> Bool { folderGrant(folder, reported: reported) == .granted }

    /// Destek klasörünün ve uygulamanın motorlara kendi verdiği klasörlerin gerçek yolları (bir kez çözülür: motorlar bu
    /// klasörlerin üst klasörüne yazamaz, yerlerine bağ koyamaz).
    func ownGrantRoots() -> (granted: [String], support: String) {
        if let resolvedOwnGrantRoots { return resolvedOwnGrantRoots }
        let roots = (granted: [editingDirectory, quickLookDirectory, dragOutDirectory, syncBackupsDirectory].map { EngineSandbox.resolved($0).path },
                     support: EngineSandbox.resolved(supportDirectory).path)
        resolvedOwnGrantRoots = roots
        return roots
    }

    /// İzin verilen klasörler (ilk istekte dosyadan okunur).
    func approvedProtectedFolders() -> [String] {
        if let loadedApprovedFolders { return loadedApprovedFolders }
        let loaded = (try? Data(contentsOf: approvedFoldersFile)).flatMap { try? JSONDecoder().decode([String].self, from: $0) } ?? []
        loadedApprovedFolders = loaded
        return loaded
    }

    /// Klasör için kullanıcıya sorulur (varsayılan yanıt izin vermemektir): korunan bir yerdeki klasör ya da (`reported`)
    /// rclone yapılandırmasının yerel hedefi. Aynı klasör bu oturumda bir kez sorulur: yanıt beklenirken ya da reddedildiyse
    /// her yenilemede yeniden sorulmaz (kullanıcının kendi Sürdür'ü yeniden sordurur, `askAgainAboutFolders`). Hiç
    /// verilmeyecek klasör (`FolderGrant.never`) sorulmaz.
    func askToGrant(_ folder: URL, reported: Bool = false) {
        guard folderGrant(folder, reported: reported) == .needsAnswer else { return }
        let path = EngineSandbox.resolved(folder).path
        guard askedProtectedFolders.insert(path).inserted else { return }
        // Sorulan soru korunan yer sorusudur, klasör korunan bir yerdeyse (rclone hedefi de olsa).
        let isProtected = protectedPlaces[path] ?? EngineSandbox.isProtectedPlace(folder, home: sandboxHome)
        let title = settings.t(isProtected ? .sandboxProtectedFolderTitle : .sandboxReportedFolderTitle)
        let message = settings.t(isProtected ? .sandboxProtectedFolderMessage : .sandboxReportedFolderMessage, OpenSafety.visibleName(path))
        // Yanıtı beklenen aynı soru sırada duruyorsa ikincisi eklenmez (yeniden sorma).
        guard !alertQueue.contains(where: { $0.title == title && $0.message == message }) else { return }
        appLog.info(.engine, isProtected ? "A folder in a protected place needs sandbox access; the user is asked"
                    : "A local folder named by the rclone configuration needs sandbox access; the user is asked", detail: path)
        alert = AlertItem(title: title, message: message,
                          actionTitle: settings.t(.sandboxProtectedFolderAllow),
                          action: { [weak self] in self?.approveProtectedFolder(path) }, isDestructive: true,
                          cancelTitle: settings.t(.sandboxProtectedFolderDeny))
    }

    /// Kullanıcı bu aktarımı kendisi sürdürdü: klasörü için daha önce sorulup reddedilen (ya da kapatılan) soru yeniden
    /// sorulur. Arka plandaki geçişler oturumda bir kez sorar.
    func askAgainAboutFolders(of record: TransferRecord) {
        for folder in sandboxFolders(for: record) { askedProtectedFolders.remove(EngineSandbox.resolved(folder).path) }
        // Madde 520 (d): bağlantısının okunacak öğeleri de; saklanan İzin Verme unutulur ve yeniden sorulur.
        for item in readItems(for: record) where readGrant(item) == .needsAnswer {
            let path = EngineSandbox.resolved(item).path
            askedReadItems.remove(path)
            rememberReadAnswer(path, allowed: nil)
            askToRead(item)
        }
    }

    /// Kullanıcı izin verdi: klasör saklanır; boştaki motorlar onunla yeniden başlatılır, bekleyen aktarımlar sürer.
    func approveProtectedFolder(_ path: String) {
        var approved = approvedProtectedFolders()
        guard !approved.contains(path) else { return }
        approved.append(path)
        loadedApprovedFolders = approved
        if let data = try? JSONEncoder().encode(approved), (try? PrivateFiles.directory(sandboxDirectory)) != nil {
            try? PrivateFiles.write(data, to: approvedFoldersFile)
        }
        appLog.info(.engine, "The user allowed sandbox access to a folder", detail: path)
        Task { await reconcileSandboxGrants() }
    }

    // MARK: rclone'un okuma izinleri (madde 520 (d))

    /// Kullanıcının, rclone yapılandırmasının adını verdiği okunacak öğeler (anahtar dosyaları, kimlik bilgisi klasörleri) için
    /// yanıtları; gerçek yollar. Ayrı bir dosyadır (`approved-folders.json` bir dizidir, alan eklenemez): olmayan ya da eksik
    /// alanlı dosya boş okunur, yani her öğe bir kez sorulur (var olan kurulumlarda da: yapılandırmayı önceden bir saldırgan
    /// yazmış olabilir). Kum havuzu klasöründedir: motorlar okuyamaz ve yazamaz.
    struct ReadAnswers: Codable, Equatable {
        var allowed: [String] = []
        var declined: [String] = []

        init() {}

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            allowed = try container.decodeIfPresent([String].self, forKey: .allowed) ?? []
            declined = try container.decodeIfPresent([String].self, forKey: .declined) ?? []
        }
    }

    var readAnswersFile: URL { sandboxDirectory.appendingPathComponent("read-answers.json") }

    /// Yanıtlar (ilk istekte dosyadan okunur).
    func readAnswers() -> ReadAnswers {
        if let loadedReadAnswers { return loadedReadAnswers }
        let loaded = (try? Data(contentsOf: readAnswersFile)).flatMap { try? JSONDecoder().decode(ReadAnswers.self, from: $0) } ?? ReadAnswers()
        loadedReadAnswers = loaded
        return loaded
    }

    /// Yapılandırmanın adını verdiği bu öğe rclone'a okutulabilir mi.
    /// - Uygulamanın rclone'dan sakladığı yerler (destek klasörü: izin dosyaları, profiller, yapılandırma yedekleri, öbür
    ///   motorların durumu; birimlerin önbelleği) hiç verilmez ve sorulmaz.
    /// - Kişisel veri tutan bir yerde olmayan öğe için izin gerekmez (kum havuzu orayı zaten okutur; `EngineSandbox.make` de
    ///   yalnızca yasaklı yerlerdeki öğelere istisna yazar).
    /// - Kişisel veri tutan bir yerdeki öğe (`~/.ssh`, `~/.aws`…) yalnızca kullanıcı izin verdiyse verilir: Bağlantı
    ///   sayfasında kendisi seçtiyse (`approveReadItems(chosenIn:)`) ya da soruya İzin Ver dediyse.
    func readGrant(_ item: URL) -> FolderGrant {
        // Gerçek yol her çağrıda çözülür (izin verilen öğenin yerine sonradan konan bir bağ eski yanıtla geçmesin).
        let path = EngineSandbox.resolved(item).path
        func inside(_ root: String) -> Bool { path == root || path.hasPrefix(root + "/") }
        if inside(ownGrantRoots().support) { return .never }
        let isPersonal = personalDataPlaces[path] ?? (EngineSandbox.protectedItem(containing: item, home: sandboxHome) != nil)
        personalDataPlaces[path] = isPersonal
        guard isPersonal else {
            let hidden = privateItems(for: .rclone)
            let closed = hidden.folders.contains { inside(EngineSandbox.resolved($0).path) }
                || hidden.files.contains { path.hasPrefix(EngineSandbox.resolved($0).path) }
            return closed ? .never : .granted
        }
        return readAnswers().allowed.contains(path) ? .granted : .needsAnswer
    }

    /// Öğe için kullanıcıya sorulur (varsayılan yanıt izin vermemektir). İzin Verme saklanır ve arka planda yeniden sorulmaz;
    /// kapatılan (yanıtlanmayan) soru bu oturumda yeniden sorulmaz. Kullanıcının kendi Sürdür'ü yeniden sordurur
    /// (`askAgainAboutFolders`).
    func askToRead(_ item: URL) {
        guard readGrant(item) == .needsAnswer else { return }
        let path = EngineSandbox.resolved(item).path
        guard !readAnswers().declined.contains(path), askedReadItems.insert(path).inserted else { return }
        let title = settings.t(.sandboxReadItemTitle)
        let message = settings.t(.sandboxReadItemMessage, OpenSafety.visibleName(path))
        guard !alertQueue.contains(where: { $0.title == title && $0.message == message }) else { return }
        appLog.info(.engine, "An item named by the rclone configuration lies in a personal-data place; the user is asked", detail: path)
        alert = AlertItem(title: title, message: message,
                          actionTitle: settings.t(.sandboxProtectedFolderAllow),
                          action: { [weak self] in self?.answerReadItem(path, allowed: true) }, isDestructive: true,
                          cancelTitle: settings.t(.sandboxProtectedFolderDeny),
                          cancelAction: { [weak self] in self?.answerReadItem(path, allowed: false) })
    }

    /// Kullanıcının yanıtı saklanır; izin verdiyse boştaki rclone öğeyle yeniden başlatılır ve bekleyen aktarımlar sürer.
    func answerReadItem(_ path: String, allowed: Bool) {
        rememberReadAnswer(path, allowed: allowed)
        appLog.info(.engine, allowed ? "The user allowed rclone to read an item named by its configuration"
                    : "The user did not allow rclone to read an item named by its configuration", detail: path)
        if allowed { Task { await reconcileSandboxGrants() } }
    }

    /// - Parameter allowed: nil: yanıt unutulur (yeniden sorulabilir).
    func rememberReadAnswer(_ path: String, allowed: Bool?) {
        var answers = readAnswers()
        let before = answers
        answers.allowed.removeAll { $0 == path }
        answers.declined.removeAll { $0 == path }
        if allowed == true { answers.allowed.append(path) }
        if allowed == false { answers.declined.append(path) }
        guard answers != before else { return }
        loadedReadAnswers = answers
        if let data = try? JSONEncoder().encode(answers), (try? PrivateFiles.directory(sandboxDirectory)) != nil {
            try? PrivateFiles.write(data, to: readAnswersFile)
        }
    }

    /// Kullanıcı Bağlantı sayfasında bir dosya alanını (SFTP anahtarı, hizmet hesabı dosyası) kendisi doldurdu ya da seçti:
    /// soru sorulmadan izin sayılır. Düzenlemede yalnızca değiştirdiği değer sayılır: yapılandırmadan gelen, dokunulmamış
    /// değer kullanıcının seçimi değildir (yapılandırmayı rclone da yazabilir) ve bir kez sorulur.
    func approveReadItems(chosenIn draft: ConnectionDraft, original: [String: String]? = nil) {
        let parameters = draft.parameters
        for field in draft.profile.fields where field.isFile {
            let name = draft.profile.parameter(for: field)
            guard let value = parameters[name], value != original?[name],
                  let path = RcloneConfigPaths.localPath(value, home: sandboxHome) else { continue }
            let item = URL(fileURLWithPath: path)
            if readGrant(item) == .needsAnswer { rememberReadAnswer(EngineSandbox.resolved(item).path, allowed: true) }
        }
    }

    /// Bu rclone aktarımının bağlantılarının (kaynak ve hedef; üzerine kuruldukları bağlantılarla) okuması gereken öğeler.
    func readItems(for record: TransferRecord) -> [URL] {
        guard record.id.engine == .rclone, let spec = record.rclone, let paths = rcloneConfigPaths else { return [] }
        let names = [spec.srcFs, spec.dstFs].compactMap { RcloneConfigPaths.remoteName(fs: $0) }
        return names.flatMap { paths.readableBy[$0] ?? [] }.map { URL(fileURLWithPath: $0) }
    }

    /// Aktarımın bağlantısı, kullanıcının henüz izin vermediği (ya da izin verdiği ama çalışan kum havuzunun henüz
    /// kapsamadığı) bir öğeyi okumak zorunda mı: rclone onu okuyamaz, bağlantı açılamazdı. Aktarım bekler (not:
    /// `waitingForFileAccess`); izin gelince `reconcileSandboxGrants` boştaki rclone'u yeniden başlatır. Hiç verilmeyecek
    /// öğe bekletmez (rclone kendi hatasını verir).
    func waitsForReadAccess(_ record: TransferRecord, in active: EngineSandbox) -> Bool {
        readItems(for: record).contains { item in
            switch readGrant(item) {
            case .needsAnswer: true
            case .granted: !active.allowsReading(item)
            case .never: false
            }
        }
    }

    /// Klasör izni bekleyen aktarımın satırında gösterilen not: neden beklediğini söyler (madde 520 (d), (f)).
    /// - Klasörü uygulamanın destek klasöründeyse (`FolderGrant.never`) hiçbir zaman verilmeyecektir.
    /// - Klasörleri yazılabiliyor ama bağlantısının bir öğesi okunamıyorsa okuma izni beklenir.
    func accessNote(for record: TransferRecord) -> TransferNote {
        let folders = sandboxFolders(for: record)
        if folders.contains(where: { folderGrant($0) == .never }) { return .folderInAppData }
        if let active = activeSandboxes[record.id.engine], folders.allSatisfy({ active.allowsWriting(into: $0) }),
           waitsForReadAccess(record, in: active) {
            return .waitingForFileAccess
        }
        return .waitingForFolderAccess
    }

    /// Klasör izni bekleyen kayıtların gösterilen notları (`rebuildTransfers`'ın girdisi).
    func accessNotes() -> [TransferID: TransferNote] {
        // Madde 530: bekleyen kayıtlar yalnızca kayıtlar değişince aranır (her yenilemede bütün kayıtları gezmek 2.000
        // kayıtta boştaki yenilemeye 1 ms ekliyordu); notların kendisi her çağrıda hesaplanır (izinler değişmiş olabilir).
        let revision = recordsRevisionForMemos
        if waitingForAccessMemo?.revision != revision {
            waitingForAccessMemo = (revision, records.compactMap { $0.value.note == .waitingForFolderAccess ? $0.key : nil })
        }
        var notes: [TransferID: TransferNote] = [:]
        for id in waitingForAccessMemo?.ids ?? [] {
            if let record = records[id] { notes[id] = accessNote(for: record) }
        }
        return notes
    }

    /// Kum havuzu motorun şu an gereken klasörlerini kapsıyor mu; kapsamıyorsa ve motor boştaysa yeniden başlatır, sonra
    /// bekleyen aktarımları başlatır. Her yenilemede çağrılır.
    func reconcileSandboxGrants() async {
        guard !isTerminating else { return }
        for kind in EngineKind.allCases where engineStates[kind]?.isRunning == true && !sandboxRestarts.contains(kind) {
            // Pil beklemesi (madde 477): aria2 ve Transmission'da yeniden başlatma ve klasör izni bekleyenlerin başlatılması
            // bekleme bitince yapılır (bekleyenler notlarıyla bekler). rclone'unki sürer: sırası beklemede sıfır yerle durur,
            // yeniden başlatması hiçbir aktarımı başlatmaz (açılışta yapılandırmanın anahtar dosyaları için gerekir).
            if batteryHold, kind != .rclone { continue }
            guard let active = activeSandboxes[kind] else {
                await releaseWaitingTransfers(kind)
                continue
            }
            let missing = missingGrants(kind, in: active)
            guard !missing.isEmpty else {
                sandboxGrantAttempts[kind] = nil
                await releaseWaitingTransfers(kind)
                continue
            }
            // Aynı eksikler için bir kez denenir: kapsanamayan bir yol motoru durmadan yeniden başlatmasın.
            let key = missing.joined(separator: "\n")
            guard sandboxGrantAttempts[kind] != key, await engineIsIdle(kind) else { continue }
            sandboxGrantAttempts[kind] = key
            await restartForSandbox(kind, reason: "the sandbox lacks \(missing.count) required item(s)", detail: missing.joined(separator: "\n"))
            await releaseWaitingTransfers(kind)
        }
    }

    /// Kum havuzunun kapsamadığı gerekli yerler (karşılaştırma anahtarları).
    func missingGrants(_ kind: EngineKind, in sandbox: EngineSandbox) -> [String] {
        let folders = Set(requiredWritableFolders(for: kind).map { $0.standardizedFileURL.path })
        // Madde 530: klasör her çağrıda gerçek yoluna çözülür; kuralların o yola yanıtı bu kum havuzu için bir kez hesaplanır
        // (her yanıt bütün kuralları gezer ve kurallar klasörlerle çoğalır: yenileme klasör sayısının karesiyle büyüyordu).
        var allowed = sandboxWriteVerdicts[kind].flatMap { $0.sandbox == sandbox ? $0.allowed : nil } ?? [:]
        let unwritable = folders.filter { path in
            let real = EngineSandbox.resolved(URL(fileURLWithPath: path, isDirectory: true)).path
            if let known = allowed[real] { return !known }
            let verdict = sandbox.allowsWriting(into: URL(fileURLWithPath: real, isDirectory: true))
            allowed[real] = verdict
            return !verdict
        }
        var missing = unwritable.map { "w:" + $0 }
        sandboxWriteVerdicts[kind] = (sandbox, allowed)
        // Madde 520 (e): yazılabilen klasörlerin uygulamadaki yazımı (motor yolu kendisine verilen yazımla bildirir; gerçek yol
        // `/private/var/…` iken verilen `/var/…` olabilir).
        sandboxWritableSpellings[kind] = (sandbox, folders.subtracting(unwritable))
        if kind == .rclone { missing += rcloneReadableItems.filter { !sandbox.allowsReading($0) }.map { "r:" + $0.path } }
        return Array(Set(missing)).sorted()
    }

    /// Motor boşta mı: yeniden başlatma hiçbir aktarımı kesmez.
    func engineIsIdle(_ kind: EngineKind) async -> Bool {
        guard !engineMovesData(kind) else { return false }
        return kind == .rclone ? await rclone.isIdle() : true
    }

    /// Motorun veri taşıyan bir aktarımı (rclone'da bağlantı kurulumu da) var mı; rclone'un rc çağrıları ve işleri sayılmaz.
    func engineMovesData(_ kind: EngineKind) -> Bool {
        let moving: Set<TransferStatus> = [.downloading, .uploading, .checking, .fetchingMetadata]
        switch kind {
        case .aria2:
            // Madde 503: sırada bekleyen ya da hiçbir yenilemenin henüz görmediği (eklemenin yenilemesi sürmekte olan bir
            // yenilemeye denk gelip atlanır) aria2 indirmesi birazdan veri taşır. aria2 bitmiş indirmeyi oturumuna yazmaz:
            // yeniden başlatma sırasında biten indirmenin boyutu ve yolu bilinmediğinden "motorda yok" kalıyordu (ölçüldü:
            // `failed 0/-1`, aria2 hata vermeden). Klasör izni ya da diski bekleyenler aria2'de duraklatılmıştır, sayılmaz.
            return transfers.contains { $0.engine == kind && moving.contains($0.status) }
                || records.values.contains { $0.id.engine == .aria2 && $0.status == .queued && $0.note != .waitingForFolderAccess
                    && $0.diskWait == nil && !removedTransfers.contains($0.id) }
        case .transmission:
            return transfers.contains { $0.engine == kind && moving.contains($0.status) }
        case .rclone:
            return remoteSetup != nil || records.values.contains { $0.id.engine == .rclone && moving.contains($0.status) }
        }
    }

    /// Motoru şu an gereken klasörlerle yeniden başlatır.
    /// - Parameters:
    ///   - reason: Günlükteki neden (yol içermez; ör. "network settings changed").
    ///   - detail: Günlüğün gizli ayrıntısı (ör. izin gereken klasör).
    func restartForSandbox(_ kind: EngineKind, reason: String, detail: String? = nil) async {
        // Aynı anda tek yeniden başlatma (iki eşzamanlı başlatma birini yetim bırakırdı); çıkarken hiç.
        guard !isTerminating, sandboxRestarts.insert(kind).inserted else { return }
        defer { sandboxRestarts.remove(kind) }
        appLog.info(.engine, "Restarting \(kind.rawValue): \(reason)", detail: detail)
        let kept = kind == .aria2 ? await pausedAria2BeforeRestart() : []
        await stopEngine(kind)
        engineStoppedForSandboxRestart?(kind)
        await startEngine(kind)
        if !kept.isEmpty { await readdAria2LostAtRestart(kept) }
        if kind == .rclone, engineStates[.rclone]?.isRunning == true { await refreshRemotes() }
    }

    /// Yeniden başlatmadan önce aria2'de duraklatılmış duran bağlantı indirmesi (madde 507): kaydı ve aria2'deki `out` adı.
    struct PausedAria2Download {
        let id: TransferID
        let output: String?
    }

    /// Madde 507: yeniden başlatmanın kaydedemediği oturum (durdurmadan önceki `saveSession` zaman aşımı) duraklatılmış
    /// indirmeleri kaybeder; klasör izni bekleyen (Başka Klasöre İndir'de aria2 meşgulken) ve az önce duraklatılmış yeniden
    /// eklenen indirme "motorda yok" olurdu. aria2'nin şu an bildiği, duraklatılmış (ya da klasör izni bekleyen) her düz
    /// bağlantı indirmesi önceden yazılır; aria2'nin bilmediği kayıt (zaten "motorda yok") yazılmaz, Yeniden Dene onundur.
    func pausedAria2BeforeRestart() async -> [PausedAria2Download] {
        guard let client = await aria2.client else { return [] }
        var kept: [PausedAria2Download] = []
        for (id, record) in records where id.engine == .aria2 && !removedTransfers.contains(id)
            && (record.status == .paused || record.note == .waitingForFolderAccess)
            && record.nameCheck == nil && record.diskWait == nil && record.fromMetalink != true && record.directory != nil {
            guard let source = record.source, !RemoteMetalink.isMetalinkURL(source), LinkClassifier.classify(source)?.kind == .web,
                  let options = try? await client.options(of: id.native) else { continue }
            kept.append(PausedAria2Download(id: id, output: options["out"].flatMap { $0.isEmpty ? nil : $0 }))
        }
        return kept
    }

    /// Yeniden başlayan aria2'nin bilmediği duraklatılmış indirmeler kayıttan bir kez yeniden eklenir: aynı bağlantı, klasör,
    /// özet ve `out` adı, duraklatılmış (klasör izni bekleyen, notuyla; `releaseWaitingTransfers` sürdürür). Dosya yolla
    /// eşlenir (Yeniden Dene gibi): kaydın yolu klasördeyse onun adı verilir, `.aria2` denetim dosyasıyla kaldığı yerden sürer.
    /// aria2 listeyi vermezse ya da ekleme başarısız olursa hiçbir şey denenmez (kayıt "motorda yok" olur; döngü yok).
    func readdAria2LostAtRestart(_ kept: [PausedAria2Download]) async {
        guard let client = await aria2.client, let statuses = try? await client.statuses() else { return }
        let known = Set(statuses.compactMap { $0["gid"]?.string })
        for download in kept where !known.contains(download.id.native) {
            guard let record = records[download.id], !removedTransfers.contains(download.id), let directory = record.directory else { continue }
            let folder = URL(fileURLWithPath: directory, isDirectory: true)
            let current = record.localPath.map { URL(fileURLWithPath: $0) }
            let file = current.flatMap { $0.deletingLastPathComponent().standardizedFileURL.path == folder.standardizedFileURL.path ? $0 : nil }
            do {
                let new = try await readdPausedAria2(record, in: folder, file: file, output: download.output, client: client)
                removedTransfers.insert(download.id)
                // Klasör aynıdır: diski ve en üst öğesi kalır.
                records[new]?.volume = record.volume
                records[new]?.topItemInode = record.topItemInode
                appLog.info(.transfer, "Paused link download re-added after a sandbox restart lost it",
                            detail: "id: \(download.id.description) → \(new.description)\nname: \(record.name)")
            } catch {
                appLog.error(.transfer, "Paused link download lost at a sandbox restart could not be re-added",
                             detail: "id: \(download.id.description)\n\(error.localizedDescription)")
            }
        }
        saveRecords(force: true)
    }

    /// Klasörüne artık yazılabilen bekleyen aktarımlar başlatılır.
    func releaseWaitingTransfers(_ kind: EngineKind) async {
        for (id, record) in records where id.engine == kind && record.note == .waitingForFolderAccess {
            if waitsForFolderAccess(record) { continue }
            records[id]?.note = nil
            recordsDirty = true
            // Ekleme penceresinde "Hemen başlat" kapalıydı: izin geldi, torrent duraklatılmış kalır.
            if record.staysPausedAfterFolderAccess {
                records[id]?.staysPausedAfterFolderAccess = false
                continue
            }
            switch kind {
            case .aria2: try? await aria2.client?.unpause(id.native)
            case .transmission: try? await transmission.client?.start([id.native])
            case .rclone: break // Sıradadır; `startQueuedRcloneTransfers` başlatır.
            }
        }
    }

    /// Bu aktarım klasör izni bekliyor mu (rclone sırası ve sürdürme için).
    func waitsForFolderAccess(_ record: TransferRecord) -> Bool {
        guard let active = activeSandboxes[record.id.engine] else { return false }
        if sandboxFolders(for: record).contains(where: { !active.allowsWriting(into: $0) }) { return true }
        // Madde 520 (d): bağlantısının okuyacağı, henüz izin verilmemiş bir öğe de bekletir.
        return waitsForReadAccess(record, in: active)
    }

    /// aria2 ve Transmission'ın başlatılırken aldığı varsayılan indirme klasörü (servis onu oluşturur ve kendi yazılabilir
    /// klasörlerine ekler). Madde 520: kum havuzuna verilemeyen bir klasör (korunan bir yerde, kullanıcı izin vermedi) motora
    /// verilmez ve oluşturulmaz; motor o zamana dek kendi durum klasöründeki boş bir klasörle başlar. Uygulama her aktarıma
    /// klasörünü kendisi verir: bu klasöre hiçbir şey inmez. İzin gelince `reconcileSandboxGrants` motoru asıl klasörle
    /// yeniden başlatır.
    func engineDefaultFolder(for kind: EngineKind) -> URL {
        guard isSandboxed(kind), !mayGrant(settings.downloadDirectory), let state = stateFolders[kind] else { return settings.downloadDirectory }
        return state.appendingPathComponent("no-default-folder", isDirectory: true)
    }

    // MARK: Kum havuzu başlatılamadı

    /// Motorun başlamamasının kum havuzundan olduğu görülebiliyor mu (bulunamayan araç, uygulanamayan profil, motorun
    /// "izin verilmedi" hatası, kum havuzundaki parola komutu).
    static func isSandboxProblem(_ error: Error) -> Bool {
        switch error {
        case EngineError.sandboxUnavailable, EngineError.sandboxFailed: return true
        case EngineError.notResponding(let message), EngineError.launchFailed(let message):
            let text = message.lowercased()
            return text.contains("not permitted") || text.contains("password-command") || text.contains("password command")
        default: return false
        }
    }

    /// Kum havuzunda başlatılamayan motorlar için tek uyarı: kum havuzu olmadan çalıştırma seçeneğiyle. Hiçbir motor
    /// sessizce kum havuzu olmadan çalıştırılmaz.
    func presentSandboxFailures() {
        guard !sandboxFailures.isEmpty else { return }
        let kinds = EngineKind.allCases.filter { sandboxFailures[$0] != nil }
        let names = kinds.map(\.displayName).joined(separator: ", ")
        let details = kinds.compactMap { kind in sandboxFailures[kind].map { "\(kind.displayName): \($0)" } }.joined(separator: "\n")
        alert = AlertItem(
            title: settings.t(.sandboxFailedTitle, names), message: settings.t(.sandboxFailedMessage) + "\n\n" + details,
            actionTitle: settings.t(.sandboxRunWithout), action: { [weak self] in self?.runWithoutSandbox(kinds) }, isDestructive: true,
            cancelAction: { [weak self] in self?.sandboxFailures = [:] }, settingsPane: .engines
        )
    }

    /// Kullanıcı seçti: bu motorlar kum havuzu olmadan çalışır (Ayarlar › Motorlar'da yeniden açılabilir).
    func runWithoutSandbox(_ kinds: [EngineKind]) {
        for kind in kinds {
            settings.setSandboxed(false, for: kind)
            sandboxFailures[kind] = nil
            restartEngine(kind)
        }
    }

    /// Ayarlar › Motorlar: kum havuzu açılır ya da kapatılır, motor yeniden başlatılır.
    func setSandboxed(_ sandboxed: Bool, for kind: EngineKind) {
        guard settings.isSandboxed(kind) != sandboxed else { return }
        settings.setSandboxed(sandboxed, for: kind)
        sandboxGrantAttempts[kind] = nil
        restartEngine(kind)
    }

    // MARK: Yüklemeler

    /// Kum havuzundaki rclone'un okuyamayacağı yükleme kaynakları ve onları içeren kişisel veri klasörü. Kişisel bir
    /// dosyanın başka bir yerdeki ikinci adı (sabit bağlantı, madde 90) da yüklenmez: kum havuzu yolu denetler, içeriği
    /// okutup gönderirdi; o zaman klasör, asıl dosyanın korunan yeridir. Denetim ana iş parçacığında çalışmaz (madde 442):
    /// çok adlı bir dosya korunan yerlerin taranmasını gerektirir ve büyük bir tarama arayüzü dondururdu.
    func protectedUploads(_ items: [URL]) async -> [(item: URL, folder: String)] {
        guard isSandboxed(.rclone) else { return [] }
        let links = personalDataLinks()
        let home = sandboxHome
        let sandbox = activeSandboxes[.rclone]
        return await Task.detached { Self.protectedUploads(items, links: links, home: home, sandbox: sandbox) }.value
    }

    nonisolated static func protectedUploads(_ items: [URL], links: PersonalDataLinks, home: URL,
                                             sandbox: EngineSandbox?) -> [(item: URL, folder: String)] {
        // Madde 530: kişisel veri yerleri bütün öğeler için bir kez çözülür.
        let places = EngineSandbox.PersonalPlaces(home: home)
        return items.compactMap { item in
            guard let folder = places.item(containing: item) else {
                return links.protectedOriginal(ofPath: item.path).map { (item: item, folder: $0) }
            }
            if sandbox?.allowsReading(item) == true { return nil }
            return (item, folder)
        }
    }

    /// Bu işlemin kişisel veri denetimi (madde 90; klasör okuyucusu testlerde değiştirilebilir).
    func personalDataLinks() -> PersonalDataLinks { PersonalDataLinks(home: sandboxHome, list: personalDataLister) }

    /// Klasör yüklemesi ya da eşitlemesi başlarken (madde 90–91): yerel klasörün içindeki, rclone'un kum havuzunun
    /// okumadığı kişisel veri klasörleri ve dosyaları (eski kodda yükleme "bitti" der, onlar sessizce eksik kalırdı) ve kişisel dosyaların ikinci
    /// adları (kum havuzundan geçip gönderilirdi). İkisi de köke bağlı kurallarla işin dışında tutulur. Kum havuzu
    /// kapalıysa (kullanıcı kapattı) ve tek dosyalarda denetlenmez (onlar `protectedUploads`'tan geçti).
    /// Madde 449: kum havuzu kapalıyken de yalnızca iCloud'da duran (dataless) öğeler bulunur (tek dosya yüklemesinde
    /// dosyanın kendisi); motor onları okusa iCloud'dan indirirdi.
    func protectedContents(of spec: RcloneSpec, direction: TransferDirection) async -> SourceCheck? {
        let folder: String
        if let run = spec.sync {
            folder = run.localPath
        } else if spec.isDirectory, direction == .upload {
            folder = spec.srcFs
        } else if direction == .upload, let name = spec.srcRemote {
            let file = URL(fileURLWithPath: spec.srcFs).appendingPathComponent(name)
            return await Task.detached {
                SourceCheck.datalessSize(file).map { SourceCheck(datalessFiles: [name], datalessBytes: $0) }
            }.value
        } else {
            return nil
        }
        let links = isSandboxed(.rclone) ? personalDataLinks() : PersonalDataLinks(rules: [], list: personalDataLister)
        let sandbox = activeSandboxes[.rclone]
        let url = URL(fileURLWithPath: folder)
        return await Task.detached {
            SourceCheck.scan(url, links: links, isReadable: { sandbox?.allowsReading(URL(fileURLWithPath: $0)) == true })
        }.value
    }
}
