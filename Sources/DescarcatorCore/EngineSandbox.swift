// SPDX-License-Identifier: GPL-3.0-only
import Darwin
import Foundation

/// Motorların kum havuzu (madde 1): her motor `/usr/bin/sandbox-exec` altında, kendisi için üretilen bir profille çalışır.
///
/// Yaklaşım Copiator'ın rsync kum havuzundan (`CopiatorCore/Sandbox.swift`, GPL-3.0-only, aynı yazar) uyarlandı:
/// her şeye izin veren bir temelin üzerine yazma yasağı, yalnızca verilen klasörlere yazma izni, kişisel veri
/// klasörlerine okuma yasağı, yasaktan SONRA gelen istisnalar (SBPL'de son eşleşen kural kazanır) ve yalnızca motorun
/// kendisini çalıştırmaya izin veren `process-exec` kuralı. Farklar: motorların ağa ihtiyacı vardır (ağ açıktır); profil
/// komut satırına değil, yalnızca sahibinin okuyabildiği bir dosyaya yazılır (`sandbox-exec -f`); yollar `-D`
/// parametreleri yerine kaçışlı dizgelerle verilir.
///
/// Bu Mac'te (macOS 27, 2026-10-25) denendi:
/// - `sandbox-exec` motoru yerinde çalıştırır (`execvp`): PID motorundur; `ChildProcessGuard` gerçek motoru izler ve
///   SIGTERM motorun kendisine gider. Profil uygulanamazsa "sandbox-exec: …" yazıp 65 (profil) ya da 71 (exec) ile çıkar.
/// - Çekirdek gerçek yolu denetler: büyük/küçük harf farkı, "..", sembolik bağlantı, sabit bağlantı, taşıma ve kopyalama
///   yasağı aşamaz. Unicode NFC ve NFD yazımları aynı yol sayılır. Dizgelerde `\"`, `\\` ve `\xHH` çalışır.
/// - `/usr/bin/security find-generic-password` anahtar zinciri dosyasını kendisi okur ve `com.apple.SecurityServer`
///   (securityd) ister: klasörü yasaklanınca bulamaz (çıkış 44), yalnızca o dosyaya okuma izni yeter; yazma gerekmez.
/// - `rclone nfsmount`, `/sbin/mount` ve `/sbin/mount_nfs`'i çalıştırır; `file-mount` yasaklanınca bağlayamaz,
///   `file-mount`/`file-unmount` yalnızca bağlama noktasında izinliyken bağlar ve ayırır.
/// - Kum havuzundaki bir süreç launchd'ye iş ekleyemez (`launchctl submit` başarısız); pano (`com.apple.pasteboard.1`)
///   yasaklanınca okunamaz. `network-bind` adres süzgeci 0.0.0.0'ı engellemedi; bu yüzden kullanılmaz.
public struct EngineSandbox: Sendable, Equatable {
    /// Bir yol kuralı.
    public enum Rule: Sendable, Hashable {
        /// Klasör ve içindeki her şey.
        case subpath(String)
        /// Yalnızca bu yol.
        case literal(String)
        /// Bu yol ve onunla başlayan kardeş adlar ("rclone.conf", "rclone.conf.old", rclone'un "rclone.conf123" geçici
        /// dosyası).
        case prefix(String)
        /// Ev klasörünün hemen altındaki gizli öğeler (".zshrc", ".config", ".ssh"…).
        case hiddenItems(in: String)

        public var path: String {
            switch self {
            case .subpath(let path), .literal(let path), .prefix(let path), .hiddenItems(let path): path
            }
        }

        /// Kural bu yolu kapsıyor mu (çekirdeğin karşılaştırmasıyla aynı: Unicode biçimi fark etmez).
        public func matches(_ path: String) -> Bool { matches(key: EngineSandbox.key(path)) }

        /// `matches` için hedef anahtarı önceden hesaplanmış hâli (`decision` her kural için yeniden hesaplamaz).
        func matches(key target: String) -> Bool {
            let own = EngineSandbox.key(self.path)
            switch self {
            case .subpath: return own == "/" || target == own || target.hasPrefix(own + "/")
            case .literal: return target == own
            case .prefix: return target.hasPrefix(own)
            case .hiddenItems: return target.hasPrefix(own + "/.")
            }
        }

        /// SBPL süzgeci.
        var filter: String {
            switch self {
            case .subpath(let path): "(subpath \(EngineSandbox.quoted(path)))"
            case .literal(let path): "(literal \(EngineSandbox.quoted(path)))"
            case .prefix(let path): "(prefix \(EngineSandbox.quoted(path)))"
            case .hiddenItems(let home): "(regex \(EngineSandbox.quoted("^" + EngineSandbox.regexEscaped(home) + "/\\.")))"
            }
        }
    }

    public static let launcher = URL(fileURLWithPath: "/usr/bin/sandbox-exec")

    /// Çalıştırılabilen programlar (motor ve gerekirse yardımcıları; gerçek yollar).
    public var executables: [String]
    /// Yazılabilen yerler.
    public var writable: [Rule]
    /// Yazılabilir bir klasörün içinde olsalar da yazılamayan yerler: program başlatan ya da ayar tutan konumlar
    /// (`~/Library`, ev klasöründeki gizli dosyalar, uygulama klasörleri).
    public var protectedFromWriting: [Rule]
    /// Okunamayan ve yazılamayan yerler: kişisel veriler ve uygulamanın bu motora ait olmayan dosyaları.
    public var denied: [Rule]
    /// Yasaklı ya da korunan bir yerin içinde kalan, motora verilmiş yerler (yeniden izinli; yasaktan sonra gelir).
    public var reallowed: [Rule]
    /// Yeniden izinli bir yerin İÇİNDE kalan yasaklı yerler (ör. rclone'un durum klasöründeki düz metin yapılandırma
    /// yedekleri): yeniden izinden SONRA yine kapatılır, yoksa son eşleşen kural (yeniden izin) onları açardı.
    public var closedAgain: [Rule]
    /// Yasaklı bir yerin içinde kalan, motorun okuması gereken öğeler (rclone yapılandırmasının adını verdiği SSH
    /// anahtarı, parola komutunun anahtar zinciri).
    public var readable: [Rule]
    /// `rclone nfsmount`: bağlanabilen ve ayrılabilen noktalar.
    public var mountPoints: [String]
    /// Madde 520 (b): uygulamanın çalıştırdığı programlar (uygulama paketi, her motor, yardımcılar): hangi klasörde
    /// olurlarsa olsunlar, yazılabilir ya da yeniden izinli bir klasörün içinde de yazılamazlar. Kum havuzu dışında
    /// çalıştırılan bir programı değiştirebilen motor kum havuzundan çıkmış olurdu.
    public var lockedPrograms: [Rule]
    /// O programlara giden klasörlerin (ve sembolik bağların) KENDİLERİ: yeniden adlandırılamaz, silinemez, yerlerine
    /// başka bir klasör ya da bağ konamaz (çekirdek çözülmüş yolu denetler: programın yolundaki kural, üst klasörü
    /// taşınınca onu korumazdı; gerçek `sandbox-exec` ile denendi). Yalnızca o yol (`literal`): klasörün içindeki öbür
    /// öğeler yazılabilir kalır.
    public var lockedAncestors: [Rule]
    /// Ağ açık mı. Motorlar için açıktır; yalnızca sürüm okuma ve yapılandırma şifreleme gibi tek seferlik çalıştırmalar
    /// (`EngineSandbox.oneShot`) ağsız çalışır.
    public var allowsNetwork: Bool

    public static var isAvailable: Bool { FileManager.default.isExecutableFile(atPath: launcher.path) }

    public init(executables: [String], writable: [Rule], protectedFromWriting: [Rule], denied: [Rule], reallowed: [Rule],
                readable: [Rule], mountPoints: [String], closedAgain: [Rule] = [], lockedPrograms: [Rule] = [],
                lockedAncestors: [Rule] = [], allowsNetwork: Bool = true) {
        self.executables = executables
        self.writable = writable
        self.protectedFromWriting = protectedFromWriting
        self.denied = denied
        self.reallowed = reallowed
        self.closedAgain = closedAgain
        self.readable = readable
        self.mountPoints = mountPoints
        self.lockedPrograms = lockedPrograms
        self.lockedAncestors = lockedAncestors
        self.allowsNetwork = allowsNetwork
    }

    // MARK: Kurallar

    /// Kimlik bilgisi ve kişisel veri taşıyan klasörler. Sabit liste eksiksiz olamaz; en yaygın gizli konumlar.
    public static func personalDataFolders(home: URL) -> [String] {
        [
            // Kimlik bilgileri ve erişim belirteçleri
            ".ssh", ".gnupg", ".aws", ".azure", ".oci", ".kube", ".docker", ".password-store", ".terraform.d", ".gem",
            ".cargo", ".m2", ".gradle", ".config/gcloud", ".config/gh", ".config/hub", ".config/op", ".config/Code",
            "Library/Application Support/Code",
            // Sistem ve iletişim verileri
            "Library/Keychains", "Library/Cookies", "Library/HTTPStorages", "Library/Mail", "Library/Messages",
            "Library/Safari", "Library/Accounts", "Library/Calendars", "Library/IdentityServices",
            "Library/Application Support/AddressBook", "Library/Application Support/CallHistoryDB",
            "Library/Application Support/MobileSync",
            // Uygulama kapları (kum havuzlu uygulamaların verileri, çerezleri, parola yöneticileri)
            "Library/Containers", "Library/Group Containers",
            // Tarayıcı profilleri (çerezler, kayıtlı parolalar, oturumlar)
            "Library/Application Support/Google", "Library/Application Support/Chromium", "Library/Application Support/Firefox",
            "Library/Application Support/BraveSoftware", "Library/Application Support/Microsoft Edge",
            "Library/Application Support/Microsoft Edge Beta", "Library/Application Support/Microsoft Edge Dev",
            "Library/Application Support/Microsoft Edge Canary", "Library/Application Support/Arc",
            "Library/Application Support/Vivaldi", "Library/Application Support/com.operasoftware.Opera",
            "Library/Application Support/com.operasoftware.OperaGX", "Library/Application Support/Orion",
            "Library/Application Support/zen", "Library/Application Support/Yandex",
            // Sohbet uygulamaları ve parola yöneticileri (oturum belirteçleri, ileti veritabanları)
            "Library/Application Support/Signal", "Library/Application Support/Slack", "Library/Application Support/discord",
            "Library/Application Support/Telegram Desktop", "Library/Application Support/1Password",
            "Library/Application Support/Bitwarden",
        ].map { home.appendingPathComponent($0).path }
    }

    /// Kimlik bilgisi taşıyan dosyalar (ve onlarla başlayan kardeşleri, ör. ".zsh_history.LOCK").
    public static func personalDataFiles(home: URL) -> [String] {
        [
            ".netrc", ".npmrc", ".pypirc", ".git-credentials", ".pgpass", ".my.cnf", ".s3cfg", ".boto", ".vault-token",
            // Kabuk ve yorumlayıcı geçmişi (komut satırına yazılmış parolalar, belirteçler)
            ".zsh_history", ".bash_history", ".python_history", ".node_repl_history", ".psql_history", ".mysql_history",
            ".sqlite_history",
        ].map { home.appendingPathComponent($0).path }
    }

    /// Hiçbir motorun yazamayacağı yerler: yazılabilir bir klasör bunları içerse de (ör. indirme klasörü olarak ev
    /// klasörü seçildi). Buralara yazabilen bir motor oturum açılışında program başlatabilir (LaunchAgents, `.zshrc`),
    /// uygulamanın ayarlarını değiştirebilir (`~/Library/Preferences`: özel motor yolu) ya da kullanıcının çalıştırdığı
    /// programları değiştirebilirdi (uygulama klasörleri, Homebrew'un `/opt/homebrew`'u, `/usr/local`).
    public static func protectedFromWriting(home: URL) -> [Rule] { protectedFromWriting(home: home, mounts: localNFSMounts()) }

    static func protectedFromWriting(home: URL, mounts: [String]) -> [Rule] {
        [
            .subpath(resolved(home.appendingPathComponent("Library"), avoiding: mounts).path),
            .hiddenItems(in: resolved(home, avoiding: mounts).path),
            .subpath(resolved(home.appendingPathComponent("Applications"), avoiding: mounts).path), .subpath("/Applications"),
            .subpath("/opt"), .subpath("/usr/local"),
        ]
    }

    /// Madde 520: bu klasöre verilen yazma izni korunan ya da yasaklı bir yeri (`protectedFromWriting`, kişisel veriler)
    /// yeniden açar mı; öyleyse izin yalnızca kullanıcı onaylarsa verilir. iCloud Drive (`~/Library/Mobile Documents`)
    /// sayılmaz: kullanıcının belgeleridir, oradan program başlamaz; indirme klasörü olarak seçilebilir kalır. Korunan
    /// yerleri İÇEREN klasör (ör. ev klasörü) sayılmaz: `make` onların yasağını sürdürür.
    public static func isProtectedPlace(_ folder: URL, home: URL) -> Bool {
        let mounts = localNFSMounts()
        let rule = Rule.subpath(resolved(folder, avoiding: mounts).path)
        let iCloud = Rule.subpath(resolved(home.appendingPathComponent("Library/Mobile Documents", isDirectory: true), avoiding: mounts).path)
        if iCloud.covers(rule) { return false }
        return (protectedFromWriting(home: home, mounts: mounts) + personalData(home: home, mounts: mounts)).contains { $0.covers(rule) }
    }

    /// Kişisel veri kuralları (klasörler ve dosyalar).
    static func personalData(home: URL, mounts: [String]) -> [Rule] {
        personalDataFolders(home: home).map { Rule.subpath(resolved(URL(fileURLWithPath: $0), avoiding: mounts).path) }
            + personalDataFiles(home: home).map { Rule.prefix(resolved(URL(fileURLWithPath: $0), avoiding: mounts).path) }
    }

    /// Bir motorun profili.
    /// - Parameters:
    ///   - executable: Motor; yalnızca o (ve `helpers`) çalıştırılabilir.
    ///   - writableFolders: Motorun kendi klasörleri (durum, önbellek, bağlama noktası); `setup.writableFolders` eklenir.
    ///   - writableFiles: Motorun yazdığı tek dosyalar ve onlardan türeyen adlar (rclone yapılandırması).
    ///   - mountPoints: `rclone nfsmount`'un bağlayabileceği noktalar.
    ///   - allowsNetwork: false: tek seferlik, ağsız çalıştırma (`oneShot`).
    public static func make(executable: URL, helpers: [URL] = [], writableFolders: [URL], writableFiles: [URL] = [],
                            mountPoints: [URL] = [], allowsNetwork: Bool = true, setup: SandboxSetup) -> EngineSandbox {
        let mounts = localNFSMounts()
        func real(_ url: URL) -> String { resolved(url, avoiding: mounts).path }
        let privateRules = setup.privateFolders.map { Rule.subpath(real($0)) } + setup.privateFiles.map { Rule.prefix(real($0)) }
        let denied = unique(personalData(home: setup.home, mounts: mounts) + privateRules)
        let writable = unique((writableFolders + setup.writableFolders).map { Rule.subpath(real($0)) }
                              + writableFiles.map { Rule.prefix(real($0)) })
        let protected = protectedFromWriting(home: setup.home, mounts: mounts)
        // Yasaklı ya da korunan bir yerin İÇİNDEKİ verilen yerler yeniden izinlidir; verilen yer yasaklı yeri İÇERİYORSA
        // (ör. indirme klasörü ev klasörü) yasak sürer.
        // Uygulamanın verdiği (`setup.writableFolders`) ama uygulamanın bu motordan sakladığı bir yerin içinde kalan klasör
        // yeniden izinli olmaz: yapılandırmadan ya da bir kayıttan gelen böyle bir klasör profilleri, kayıtları ve öbür
        // motorların durumunu açardı. Motorun kendi klasörleri (`writableFolders`, `writableFiles`) bunun dışındadır.
        let own = Set(writableFolders.map { Rule.subpath(real($0)) } + writableFiles.map { Rule.prefix(real($0)) })
        let reallowed = writable.filter { rule in
            guard (denied + protected).contains(where: { $0.covers(rule) }) else { return false }
            return own.contains(rule) || !privateRules.contains { $0.covers(rule) }
        }
        // Yeniden izinli bir yerin içindeki yasaklı yerler (ör. `~/Library`'deki durum klasörünün içindeki yapılandırma
        // yedekleri) yeniden kapatılır. İçinde yeniden izinli bir yer olan yasak (motorun, saklanan bir klasörün içindeki
        // kendi klasörü) kapatılmaz: kapatılsaydı o yer de kapanırdı.
        let closedAgain = denied.filter { rule in
            reallowed.contains { $0.covers(rule) } && !reallowed.contains { rule.covers($0) }
        }
        // İstisnalar yalnızca yasaklı yerlerin içindekiler için gerekir.
        let readable = unique(setup.readableItems.map { resolved($0, avoiding: mounts) }.compactMap { url -> Rule? in
            let rule: Rule = isDirectory(url) ? .subpath(url.path) : .literal(url.path)
            return denied.contains { $0.covers(rule) } ? rule : nil
        })
        // Madde 520 (b): bu motor, yardımcıları ve uygulamanın çalıştırdığı öbür programlar yazılamaz.
        let locks = programLocks([executable] + helpers + setup.programs, avoiding: mounts)
        return EngineSandbox(
            executables: unique(([executable] + helpers).map(real)),
            writable: writable, protectedFromWriting: protected, denied: denied, reallowed: reallowed,
            readable: readable, mountPoints: unique(mountPoints.map(real)), closedAgain: closedAgain,
            lockedPrograms: locks.programs, lockedAncestors: locks.ancestors, allowsNetwork: allowsNetwork
        )
    }

    /// Tek seferlik bir çalıştırmanın (sürüm okuma, `rclone config encryption`) kum havuzu: ağ yok, yalnızca verilen
    /// dosyalara (ve onlardan türeyen adlara) yazılır, kişisel veriler okunmaz (`readableItems` dışında), yalnızca program
    /// ve yardımcıları çalışır. Profil dosyaya yazılmaz (`sandbox-exec -p`; yalnızca yollar içerir).
    public static func oneShot(executable: URL, helpers: [URL] = [], writableFiles: [URL] = [], home: URL,
                               readableItems: [URL] = []) -> EngineSandbox {
        make(executable: executable, helpers: helpers, writableFolders: [], writableFiles: writableFiles, allowsNetwork: false,
             setup: SandboxSetup(profileDirectory: URL(fileURLWithPath: "/dev/null"), home: home, readableItems: readableItems))
    }

    /// Programların ve onlara giden klasörlerin kilit kuralları (madde 520 (b)). Yol bileşen bileşen yürünür: her üst
    /// klasörün ve yoldaki her sembolik bağın kendisi (`ancestors`), sonunda programın kendisi (`programs`; klasörse, yani
    /// uygulama paketiyse, içindeki her şey). Bağın hedefi de aynı biçimde yürünür: Ayarlar'da seçilen yol bir bağsa
    /// (ör. Homebrew'un `bin` klasöründeki) hem bağ hem asıl dosya kilitlenir. Yollar diskteki yazımlarıyla yazılır
    /// (çekirdek gerçek yolu denetler). Descarcator'ın NFS birimlerinin içine inilmez.
    static func programLocks(_ programs: [URL], avoiding mounts: [String]) -> (programs: [Rule], ancestors: [Rule]) {
        var locked: [Rule] = []
        var ancestors: [Rule] = []
        for program in programs {
            let path = program.standardizedFileURL.path
            guard path.hasPrefix("/"), path != "/" else { continue }
            if mounts.contains(where: { key(path) == $0 || key(path).hasPrefix($0 + "/") }) {
                locked.append(.literal(path))
                continue
            }
            var pending = path.split(separator: "/").map(String.init)
            var current = ""
            var hops = 0
            while !pending.isEmpty {
                let name = pending.removeFirst()
                if name == "." { continue }
                if name == ".." {
                    current = (current as NSString).deletingLastPathComponent
                    if current == "/" { current = "" }
                    continue
                }
                let candidate = onDiskPath(current + "/" + name)
                var info = stat()
                if hops < Int(MAXSYMLINKS), lstat(candidate, &info) == 0, info.st_mode & S_IFMT == S_IFLNK,
                   let target = try? FileManager.default.destinationOfSymbolicLink(atPath: candidate) {
                    // Bağın kendisi değiştirilemez; hedefi yürünür.
                    hops += 1
                    ancestors.append(.literal(candidate))
                    current = target.hasPrefix("/") ? "" : (candidate as NSString).deletingLastPathComponent
                    if current == "/" { current = "" }
                    pending = target.split(separator: "/").map(String.init) + pending
                    continue
                }
                current = candidate
                if pending.isEmpty {
                    locked.append(isDirectory(URL(fileURLWithPath: candidate)) ? .subpath(candidate) : .literal(candidate))
                } else {
                    ancestors.append(.literal(candidate))
                }
            }
        }
        let programRules = unique(locked)
        // Kilitli bir paketin içindeki yollar ayrıca yazılmaz.
        let folders = programRules.filter { if case .subpath = $0 { true } else { false } }
        func covered(_ rule: Rule) -> Bool { folders.contains { $0 != rule && $0.covers(rule) } }
        return (programRules.filter { !covered($0) }, unique(ancestors).filter { !covered($0) && !programRules.contains($0) })
    }

    /// Öğenin kendisinin (sembolik bağsa bağın) diskteki yazımıyla yolu; açılamıyorsa verilen yol.
    static func onDiskPath(_ path: String) -> String {
        let descriptor = open(path, O_SYMLINK | O_EVTONLY)
        guard descriptor >= 0 else { return path }
        defer { close(descriptor) }
        var buffer = [CChar](repeating: 0, count: Int(MAXPATHLEN))
        guard fcntl(descriptor, F_GETPATH, &buffer) == 0 else { return path }
        let real = String(cString: buffer)
        return real.hasPrefix("/") ? real : path
    }

    // MARK: Profil metni

    /// SBPL profili. Gizli bilgi içermez: yalnızca yollar.
    public var profileText: String {
        func rule(_ action: String, _ rules: [Rule]) -> String? {
            rules.isEmpty ? nil : "(\(action)\n" + rules.map { "    " + $0.filter }.joined(separator: "\n") + ")"
        }
        let lines: [String?] = [
            "(version 1)",
            ";; Descarcator engine sandbox (generated; see EngineSandbox.swift). Last matching rule wins.",
            "(allow default)",
            ";; 1. Writes only into the folders this engine was given.",
            "(deny file-write*)",
            rule("allow file-write*", [.subpath("/dev")] + writable),
            ";; 2. Places that start programs or hold settings stay read-only, even inside a writable folder.",
            rule("deny file-write*", protectedFromWriting),
            ";; 3. Personal data and the app's other files: no reading, no writing.",
            rule("deny file-read* file-write*", denied),
            ";; 4. Folders this engine was given inside 2 or 3.",
            rule("allow file-read* file-write*", reallowed),
            ";; 4b. Places of 3 that lie inside a folder of 4 stay closed.",
            rule("deny file-read* file-write*", closedAgain),
            ";; 4c. Programs the app runs (the app itself, every engine) and the folders that lead to them: never writable.",
            rule("deny file-write*", lockedPrograms + lockedAncestors),
            ";; 5. Single items inside 3 this engine must read.",
            rule("allow file-read*", readable),
            ";; 6. No other programs.",
            "(deny process-exec*)",
            rule("allow process-exec", executables.map { .literal($0) }),
            ";; 7. No mounts, except rclone nfsmount at its own mount point.",
            "(deny file-mount file-unmount)",
            rule("allow file-mount file-unmount", mountPoints.map { .subpath($0) }),
            ";; 8. No way to open documents or apps, send Apple events, add launchd jobs or read the clipboard.",
            "(deny lsopen)",
            "(deny appleevent-send)",
            "(deny job-creation)",
            "(deny mach-lookup",
            "    (global-name \"com.apple.coreservices.launchservicesd\")",
            "    (global-name \"com.apple.coreservices.appleevents\")",
            "    (global-name \"com.apple.pasteboard.1\"))",
            allowsNetwork ? nil : ";; 9. One-shot runs (version probe, configuration encryption) need no network.",
            allowsNetwork ? nil : "(deny network*)",
        ]
        return lines.compactMap { $0 }.joined(separator: "\n") + "\n"
    }

    /// Profili yalnızca sahibin okuyabildiği bir dosyaya yazar (klasör 0700, dosya 0600).
    public func write(to url: URL) throws {
        try PrivateFiles.directory(url.deletingLastPathComponent())
        try PrivateFiles.write(Data(profileText.utf8), to: url)
    }

    // MARK: Değerlendirme

    /// Motor bu yola yazabilir mi (profilin kurallarıyla aynı sırada; son eşleşen kazanır).
    public func allowsWriting(_ url: URL) -> Bool { decision(for: Self.resolved(url).path, writing: true) }

    /// Motor bu yolu okuyabilir mi.
    public func allowsReading(_ url: URL) -> Bool { decision(for: Self.resolved(url).path, writing: false) }

    /// Motor bu klasörün içine yazabilir mi (klasörün kendisi ve içindeki yeni öğeler).
    /// Bir programa giden klasör (`lockedAncestors`) burada yazılabilir sayılır: kendisi yeniden adlandırılamaz, ama içine
    /// indirilebilir (uygulama ya da özel bir motor indirme klasöründe duruyorsa indirmeler sürer).
    public func allowsWriting(into folder: URL) -> Bool {
        let path = Self.resolved(folder).path
        return decision(for: path, writing: true, ignoringAncestorLocks: true)
            && decision(for: path + "/descarcator-sandbox-probe", writing: true)
    }

    func decision(for path: String, writing: Bool, ignoringAncestorLocks: Bool = false) -> Bool {
        // Hedefin anahtarı bir kez hesaplanır (her yenilemede klasör başına ~100 kural karşılaştırılır).
        let target = Self.key(path)
        var allowed = true
        if writing {
            allowed = Rule.subpath("/dev").matches(key: target) || writable.contains { $0.matches(key: target) }
            if protectedFromWriting.contains(where: { $0.matches(key: target) }) { allowed = false }
        }
        if denied.contains(where: { $0.matches(key: target) }) { allowed = false }
        if reallowed.contains(where: { $0.matches(key: target) }) { allowed = true }
        if closedAgain.contains(where: { $0.matches(key: target) }) { allowed = false }
        // 4c: programlar ve onlara giden klasörler.
        if writing, allowed {
            if lockedPrograms.contains(where: { $0.matches(key: target) }) { allowed = false }
            if !ignoringAncestorLocks, lockedAncestors.contains(where: { $0.matches(key: target) }) { allowed = false }
        }
        if !writing, readable.contains(where: { $0.matches(key: target) }) { allowed = true }
        return allowed
    }

    /// Kişisel veri klasörlerinden (ya da dosyalarından) hangisi bu öğeyi içeriyor; motorun kum havuzu onu okutmaz.
    /// Kullanıcının seçtiği bir yükleme kaynağı için sorulur.
    public static func protectedItem(containing url: URL, home: URL) -> String? {
        PersonalPlaces(home: home).item(containing: url)
    }

    /// Kişisel veri yerlerinin o anki gerçek yolları (madde 530): yaklaşık altmış yer bir kez çözülür ve bir dizi öğe için
    /// kullanılır (her öğede yeniden çözmek öğe başına milisaniyeler tutuyordu). Yalnızca tek bir işin süresince tutulur;
    /// saklanmaz (yerlerden biri sonradan bir bağa çevrilmiş olabilir).
    public struct PersonalPlaces: Sendable {
        let mounts: [String]
        let rules: [Rule]

        public init(home: URL) {
            mounts = EngineSandbox.localNFSMounts()
            rules = EngineSandbox.personalData(home: home, mounts: mounts)
        }

        /// Öğeyi içeren kişisel veri klasörü ya da dosyası (öğenin gerçek yoluna göre).
        public func item(containing url: URL) -> String? {
            let path = EngineSandbox.resolved(url, avoiding: mounts).path
            return rules.first { $0.matches(path) }?.path
        }
    }

    // MARK: Yardımcılar

    /// SBPL dizgesi: `\` ve `"` kaçışlı, denetim karakterleri `\xHH`; Unicode harfler UTF-8 olarak kalır (çekirdek
    /// NFC ve NFD yazımlarını aynı sayar).
    static func quoted(_ text: String) -> String {
        var bytes: [UInt8] = [UInt8(ascii: "\"")]
        for byte in text.utf8 {
            switch byte {
            case UInt8(ascii: "\\"): bytes += Array("\\\\".utf8)
            case UInt8(ascii: "\""): bytes += Array("\\\"".utf8)
            case 0x00..<0x20, 0x7F: bytes += Array(String(format: "\\x%02x", byte).utf8)
            default: bytes.append(byte)
            }
        }
        bytes.append(UInt8(ascii: "\""))
        return String(decoding: bytes, as: UTF8.self)
    }

    /// Düzenli ifadede özel anlamı olan karakterler kaçışlanır.
    static func regexEscaped(_ text: String) -> String {
        var result = ""
        for character in text {
            if "\\^$.|?*+()[]{}".contains(character) { result.append("\\") }
            result.append(character)
        }
        return result
    }

    /// Karşılaştırma anahtarı: Unicode ayrışık biçim, sondaki "/" yok.
    static func key(_ path: String) -> String {
        // Yalnızca ASCII yollarda (çoğu yol) ayrışık biçim yolun kendisidir ve "/" tek baytlık bir karakterdir: Character
        // sayımı ve Unicode dönüşümü atlanır. ASCII olmayan yollar eski hesaba gider.
        if path.utf8.allSatisfy({ $0 < 0x80 }) {
            var body = path.utf8[...]
            while body.count > 1, body.last == UInt8(ascii: "/") { body = body.dropLast() }
            return body.count == path.utf8.count ? path : String(Substring(body))
        }
        var trimmed = path
        while trimmed.count > 1, trimmed.hasSuffix("/") { trimmed.removeLast() }
        return trimmed.decomposedStringWithCanonicalMapping
    }

    /// Çekirdeğin denetlediği gerçek yol: sembolik bağlantılar çözülür (/tmp → /private/tmp), büyük/küçük harf diskteki
    /// gibi olur. Henüz var olmayan yollarda var olan en yakın üst klasör çözülür. `URL.resolvingSymlinksInPath()` baştaki
    /// "/private" kısmını sildiği için `realpath(3)` kullanılır. Descarcator'ın NFS birimlerinin içine hiç inilmez: ölü
    /// bir bağlamada `realpath` askıda kalırdı (bkz. `MountPaths`).
    public static func resolved(_ url: URL) -> URL { resolved(url, avoiding: localNFSMounts()) }

    /// Descarcator'ın NFS birimleri (rclone'un yerel sunucusundan bağlananlar); yalnızca bağlama tablosundan okunur.
    static func localNFSMounts() -> [String] { MountTable.entries().filter(\.isLocalNFS).map { key($0.path) } }

    static func resolved(_ url: URL, avoiding mounts: [String]) -> URL {
        let standardized = url.standardizedFileURL
        let path = standardized.path
        if mounts.contains(where: { key(path) == $0 || key(path).hasPrefix($0 + "/") }) { return standardized }
        var existing = standardized
        var suffix: [String] = []
        while !FileManager.default.fileExists(atPath: existing.path), existing.pathComponents.count > 1 {
            suffix.insert(existing.lastPathComponent, at: 0)
            existing = existing.deletingLastPathComponent()
        }
        var result = existing
        if let real = realpath(existing.path, nil) {
            result = URL(fileURLWithPath: String(cString: real))
            free(real)
        }
        for component in suffix { result.appendPathComponent(component) }
        return result
    }

    static func isDirectory(_ url: URL) -> Bool {
        var info = stat()
        return stat(url.path, &info) == 0 && info.st_mode & S_IFMT == S_IFDIR
    }

    static func unique(_ rules: [Rule]) -> [Rule] {
        var seen = Set<Rule>()
        return rules.filter { seen.insert($0).inserted }
    }

    static func unique(_ paths: [String]) -> [String] {
        var seen = Set<String>()
        return paths.filter { seen.insert($0).inserted }
    }
}

extension EngineSandbox.Rule {
    /// Bu kural öbür kuralın kapsadığı her yolu kapsıyor mu (öbürü bunun içinde mi).
    func covers(_ other: EngineSandbox.Rule) -> Bool {
        switch other {
        case .subpath(let path), .literal(let path), .prefix(let path): matches(path)
        case .hiddenItems: false
        }
    }
}

/// rclone yapılandırmasının adını verdiği yerel yollar: kum havuzu yalnızca bunlara (ve yasaklı klasörlerin içindeyse
/// yalnızca bu öğelere) izin verir. Yoksa yaygın kurulumlar bozulurdu: anahtarı `~/.ssh`'ta olan SFTP bağlantıları,
/// `env_auth` ile `~/.aws`, `~/.config/gcloud` ya da `~/.azure` kimlik bilgilerini okuyan S3, GCS ve Azure
/// bağlantıları, yerel bir klasöre giden alias ve crypt bağlantıları.
public struct RcloneConfigPaths: Codable, Equatable, Sendable {
    /// Yerel klasörlere giden bağlantıların hedefleri, bağlantı adına göre (`remote`, `upstreams`: alias, crypt, union…):
    /// rclone oraya yükler, oradan yeniden adlandırır ve siler.
    public var targets: [String: [String]]
    /// Okunan dosya ve klasörler (SFTP anahtarları, hizmet hesabı dosyaları, `env_auth` kimlik bilgisi klasörleri).
    public var readable: [String]
    /// Okunan öğeler, onları kullanan bağlantının adına göre (madde 520 (d)): kullanıcı izin verene kadar o bağlantının
    /// aktarımları bekler. Başka bir bağlantının üzerine kurulan bağlantı (crypt, alias, union…) onunkileri de sayar. Önceki
    /// sürümlerin sakladığı dosyada yoktur (boş okunur; ilk `config/dump` doldurur).
    public var readableBy: [String: [String]]

    public init(targets: [String: [String]] = [:], readable: [String] = [], readableBy: [String: [String]] = [:]) {
        self.targets = targets
        self.readable = readable
        self.readableBy = readableBy
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        targets = try container.decodeIfPresent([String: [String]].self, forKey: .targets) ?? [:]
        readable = try container.decodeIfPresent([String].self, forKey: .readable) ?? []
        readableBy = try container.decodeIfPresent([String: [String]].self, forKey: .readableBy) ?? [:]
    }

    /// Bütün yerel hedefler.
    public var writable: [String] { EngineSandbox.unique(targets.keys.sorted().flatMap { targets[$0] ?? [] }) }

    /// `config/dump` çıktısından. Yalnızca yol biçimindeki değerler okunur; parolalar ve belirteçler tutulmaz.
    public static func from(dump: JSONValue, home: URL) -> RcloneConfigPaths {
        var targets: [String: [String]] = [:]
        var readable: [String] = []
        // Bağlantının kendi okuduğu öğeler ve üzerine kurulduğu bağlantılar (madde 520 (d)).
        var own: [String: [String]] = [:]
        var wraps: [String: [String]] = [:]
        for (name, section) in (dump.object ?? [:]).sorted(by: { $0.key < $1.key }) {
            guard let values = section.object else { continue }
            let before = readable.count
            defer { if readable.count > before { own[name] = Array(readable[before...]) } }
            for (key, value) in values.sorted(by: { $0.key < $1.key }) {
                guard let text = value.string else { continue }
                if key == "remote" || key == "upstreams" {
                    let members = text.split(whereSeparator: \.isWhitespace).map(String.init)
                    let paths = members.compactMap { localPath(upstream: $0, home: home) }
                    if !paths.isEmpty { targets[name, default: []] += paths }
                    wraps[name, default: []] += members.compactMap(remoteName(upstream:))
                } else if let path = localPath(text, home: home) {
                    readable.append(path)
                }
            }
            // Ortamdan kimlik bilgisi (`env_auth`): SDK'ların varsayılan kimlik bilgisi klasörleri.
            let type = values["type"]?.string ?? ""
            if values["env_auth"]?.string == "true" {
                switch type {
                case "s3": readable.append(home.appendingPathComponent(".aws").path)
                case "google cloud storage", "drive": readable.append(home.appendingPathComponent(".config/gcloud").path)
                case "azureblob", "azurefiles": readable.append(home.appendingPathComponent(".azure").path)
                default: break
                }
            }
            // Oracle Object Storage kimlik bilgilerini `config_file` (varsayılan ~/.oci/config) ve yanındaki anahtardan okur.
            if type == "oracleobjectstorage" { readable.append(home.appendingPathComponent(".oci").path) }
        }
        // Her bağlantı, üzerine kurulduğu bağlantıların öğelerini de okur (döngüler bir kez gezilir).
        var readableBy: [String: [String]] = [:]
        for name in Set(own.keys).union(wraps.keys).sorted() {
            var seen: Set<String> = []
            var pending = [name]
            var items: [String] = []
            while let next = pending.popLast() {
                guard seen.insert(next).inserted else { continue }
                items += own[next] ?? []
                pending += wraps[next] ?? []
            }
            if !items.isEmpty { readableBy[name] = EngineSandbox.unique(items) }
        }
        return RcloneConfigPaths(targets: targets, readable: EngineSandbox.unique(readable), readableBy: readableBy)
    }

    /// union, combine, alias ve crypt üyesinin bağlantı adı ("ad:yol", "dizin=ad:yol", "ad:yol:ro"); yerel yol değilse.
    static func remoteName(upstream: String) -> String? {
        var value = upstream
        if let equals = value.firstIndex(of: "="), !value.hasPrefix("/") { value = String(value[value.index(after: equals)...]) }
        guard !value.hasPrefix("/"), !value.hasPrefix("~"), !value.hasPrefix("$"), let colon = value.firstIndex(of: ":"),
              colon != value.startIndex else { return nil }
        return String(value[..<colon])
    }

    /// Bir rclone `fs` değerinin bağlantı adı ("ad:yol" → "ad"); yerel yol ise nil.
    public static func remoteName(fs: String) -> String? { remoteName(upstream: fs) }

    /// "~/x", "$HOME/x", "${HOME}/x" ve mutlak yollar; kökün kendisi hiçbir zaman (bir alias'ın "/" hedefi bütün diske
    /// yazma izni olurdu). Kök sadeleştirilmiş ve gerçek yolla denetlenir: yalnızca yazılan metin denetlendiğinde "//", "/.",
    /// "/../.." ve köke giden bir sembolik bağ geçiyordu (madde 135'in bulanıklık testi buldu).
    public static func localPath(_ text: String, home: URL) -> String? {
        var value = text.trimmingCharacters(in: .whitespaces)
        for prefix in ["~/", "$HOME/", "${HOME}/"] where value.hasPrefix(prefix) {
            value = home.path + "/" + value.dropFirst(prefix.count)
        }
        guard value.hasPrefix("/"), !value.contains("\n") else { return nil }
        let url = URL(fileURLWithPath: value).standardizedFileURL
        guard url.path != "/", EngineSandbox.resolved(url).path != "/" else { return nil }
        return url.path
    }

    /// union ve combine üyeleri: "/yol", "/yol:ro", "ad=/yol".
    static func localPath(upstream: String, home: URL) -> String? {
        var value = upstream
        if let equals = value.firstIndex(of: "="), !value.hasPrefix("/") { value = String(value[value.index(after: equals)...]) }
        for suffix in [":ro", ":nc", ":writeback"] where value.hasSuffix(suffix) { value = String(value.dropLast(suffix.count)) }
        return localPath(value, home: home)
    }
}

/// Bir motorun kum havuzunda başlatılması: profil yazıldı, geçici klasör hazır.
public struct SandboxLaunch: Sendable {
    public let sandbox: EngineSandbox
    /// Yalnızca sahibin okuyabildiği profil dosyası (`sandbox-exec -f`).
    public let profile: URL
    public let launcher: URL
    /// Motorun kendi geçici klasörü (`TMPDIR`): kullanıcının paylaşılan geçici klasörüne (başka uygulamaların
    /// dosyalarına) yazamaz.
    public let temporaryDirectory: URL

    /// Profili üretip yazar.
    /// - Parameters:
    ///   - name: Profil dosyasının adı ("aria2", "rclone", "mount-<bağlantı>").
    ///   - writableFolders: Motorun kendi klasörleri; geçici klasör eklenir.
    public static func prepare(name: String, executable: URL, helpers: [URL] = [], writableFolders: [URL], writableFiles: [URL] = [],
                               mountPoints: [URL] = [], temporaryDirectory: URL, setup: SandboxSetup) throws -> SandboxLaunch {
        try PrivateFiles.directory(temporaryDirectory)
        let sandbox = EngineSandbox.make(executable: executable, helpers: helpers, writableFolders: writableFolders + [temporaryDirectory],
                                         writableFiles: writableFiles, mountPoints: mountPoints, setup: setup)
        let profile = setup.profileURL(name)
        try sandbox.write(to: profile)
        return SandboxLaunch(sandbox: sandbox, profile: profile, launcher: setup.launcher, temporaryDirectory: temporaryDirectory)
    }

    /// Motorun ortamı: geçici klasör kendi klasörüdür.
    public func environment(_ base: [String: String]) -> [String: String] {
        var environment = base
        environment["TMPDIR"] = temporaryDirectory.path + "/"
        return environment
    }
}

extension EngineProcess {
    /// Kum havuzunda (verildiyse) başlatılacak motor süreci.
    convenience init(executableURL: URL, arguments: [String], environment: [String: String], workingDirectory: URL?,
                     sandbox launch: SandboxLaunch?, scrubber: LogScrubber = LogScrubber(), logBook: EngineLogBook? = nil,
                     backgroundPriority: Bool = false) {
        self.init(executableURL: executableURL, arguments: arguments, environment: launch?.environment(environment) ?? environment,
                  workingDirectory: workingDirectory, sandboxProfile: launch?.profile,
                  sandboxLauncher: launch?.launcher ?? EngineSandbox.launcher, scrubber: scrubber, logBook: logBook,
                  backgroundPriority: backgroundPriority)
    }
}

/// Uygulamanın bir motora verdiği kum havuzu bilgileri; motora özgü klasörler (durum, yapılandırma, bağlama noktası)
/// servis tarafından eklenir.
public struct SandboxSetup: Sendable, Equatable {
    /// Profillerin yazıldığı klasör (0700; profiller 0600).
    public var profileDirectory: URL
    /// Kişisel verileri korunan ev klasörü (testler sahte bir ev klasörü verir).
    public var home: URL
    /// Uygulamanın bu motora ait olmayan klasörleri (öbür motorların durumu, düz metin yapılandırma yedekleri…).
    public var privateFolders: [URL]
    /// Uygulamanın bu motora ait olmayan dosyaları (kayıtlar; aria2 ve Transmission için rclone yapılandırması).
    public var privateFiles: [URL]
    /// Motorun yazabileceği klasörler (indirme klasörleri, düzenleme ve Hızlı Bakış klasörleri, yerel rclone hedefleri).
    public var writableFolders: [URL]
    /// Yasaklı yerlerin içinde motorun okuması gereken öğeler (rclone yapılandırmasındaki anahtar dosyaları, anahtar
    /// zinciri).
    public var readableItems: [URL]
    /// `sandbox-exec` (testler bulunmayan bir yol verebilir).
    public var launcher: URL
    /// Madde 520 (b): uygulamanın çalıştırdığı programlar (uygulama paketi, paketteki ve Ayarlar'da seçilen motorlar):
    /// hiçbir motor onları ya da onlara giden klasörleri değiştiremez. Başlatılan motorun kendisi ayrıca eklenir.
    public var programs: [URL]

    public init(profileDirectory: URL, home: URL = FileManager.default.homeDirectoryForCurrentUser, privateFolders: [URL] = [],
                privateFiles: [URL] = [], writableFolders: [URL] = [], readableItems: [URL] = [],
                launcher: URL = EngineSandbox.launcher, programs: [URL] = []) {
        self.profileDirectory = profileDirectory
        self.home = home
        self.privateFolders = privateFolders
        self.privateFiles = privateFiles
        self.writableFolders = writableFolders
        self.readableItems = readableItems
        self.launcher = launcher
        self.programs = programs
    }

    /// Profilin yazıldığı dosya.
    public func profileURL(_ name: String) -> URL {
        profileDirectory.appendingPathComponent(UniqueName.sanitized(name) + ".sb")
    }
}
