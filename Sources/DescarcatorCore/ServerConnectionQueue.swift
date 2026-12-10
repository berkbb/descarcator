// SPDX-License-Identifier: GPL-3.0-only
import Foundation

/// Bir rc çağrısının kullandığı rclone `fs` adları ve ağırlığı (madde 531).
public struct ServerRequest: Equatable, Sendable {
    /// Çağrıdaki `fs` adları ("ad:yol"); aynı ad iki kez geçebilir (kaynak ve hedef).
    public var fs: [String]
    /// Ağaç işi (klasör kopyalama, eşitleme, klasör silme, karşılaştırma): her `fs`'te bir listeleyen ve bir aktaran
    /// bağlantı. Diğer çağrılar `fs` başına tek bağlantı kullanır.
    public var heavy: Bool

    public init(fs: [String], heavy: Bool) {
        self.fs = fs
        self.heavy = heavy
    }

    static let fsKeys = ["fs", "srcFs", "dstFs", "path1", "path2"]
    static let heavyPaths: Set<String> = [
        "sync/copy", "sync/move", "sync/sync", "sync/bisync", "operations/purge", "operations/delete", "operations/rmdirs",
        "operations/check", "operations/hashsum",
    ]

    /// `fs` adı taşımayan çağrılar (iş durumu, ayarlar) için nil.
    public init?(path: String, parameters: JSONValue) {
        let fs = Self.fsKeys.compactMap { parameters[$0]?.string }
        guard !fs.isEmpty else { return nil }
        self.init(fs: fs, heavy: Self.heavyPaths.contains(path))
    }
}

extension RcloneSpec {
    /// Aktarımın sunucu bağlantı yükü (madde 531).
    public var serverRequest: ServerRequest {
        if let sync { return ServerRequest(fs: [sync.remoteFs], heavy: true) }
        return ServerRequest(fs: [srcFs, dstFs], heavy: isDirectory)
    }
}

/// Bir FTP sunucusuna açık bağlantıların defteri (madde 531).
///
/// rclone'un FTP arka ucu bağlantıları `fs` başına bir havuzda tutar: havuz o `fs`'te aynı anda süren iş kadar büyür ve
/// son işten sonra `--ftp-idle-timeout` dolana dek kapanmaz. Defter bunu olduğu gibi sayar: bir `fs`'in yükü, ısındığından
/// beri gördüğü en yüksek eşzamanlı ağırlıktır ve boşaldıktan `cooldown` sonra sıfırlanır.
struct ConnectionLedger {
    struct Use: Equatable, Sendable {
        var server: String
        var fs: String
        var weight: Int
    }

    struct Pool {
        var server: String
        var active = 0
        var high = 0
        var idleSince: ContinuousClock.Instant?
    }

    let cooldown: Duration
    private(set) var pools: [String: Pool] = [:]

    init(cooldown: Duration) {
        self.cooldown = cooldown
    }

    /// Sunucunun sayılan bağlantıları (süren ve havuzda bekleyen).
    func total(_ server: String) -> Int { pools.values.reduce(0) { $0 + ($1.server == server ? $1.high : 0) } }

    /// Aynı `fs`'i iki kez kullanan iş (sunucuda kopyalama) o havuzda iki bağlantı tutar.
    private static func merged(_ uses: [Use]) -> [Use] {
        uses.reduce(into: [Use]()) { result, use in
            if let index = result.firstIndex(where: { $0.fs == use.fs }) { result[index].weight += use.weight } else { result.append(use) }
        }
    }

    /// İş başlarsa sunucunun sayılan bağlantıları `cap`'i aşmaz mı. Boş sunucu her işi alır (hiçbir iş sonsuza dek beklemez).
    func fits(_ uses: [Use], cap: Int) -> Bool {
        var added: [String: Int] = [:]
        for use in Self.merged(uses) {
            let pool = pools[use.fs]
            added[use.server, default: 0] += max(pool?.high ?? 0, (pool?.active ?? 0) + use.weight) - (pool?.high ?? 0)
        }
        return added.allSatisfy { server, extra in
            let current = total(server)
            return current == 0 || current + extra <= cap
        }
    }

    mutating func begin(_ uses: [Use]) {
        for use in Self.merged(uses) {
            var pool = pools[use.fs] ?? Pool(server: use.server)
            pool.active += use.weight
            pool.high = max(pool.high, pool.active)
            pool.idleSince = nil
            pools[use.fs] = pool
        }
    }

    mutating func end(_ uses: [Use], now: ContinuousClock.Instant) {
        for use in Self.merged(uses) {
            guard var pool = pools[use.fs] else { continue }
            pool.active = max(0, pool.active - use.weight)
            if pool.active == 0 { pool.idleSince = now }
            pools[use.fs] = pool
        }
    }

    /// İşin bağlantıları beklemeden düşülür (aria2 indirmesi bitince bağlantılarını kendisi kapatır; havuz tutmaz).
    mutating func remove(_ uses: [Use]) {
        for use in Self.merged(uses) {
            guard var pool = pools[use.fs] else { continue }
            pool.active = max(0, pool.active - use.weight)
            pools[use.fs] = pool.active == 0 ? nil : pool
        }
    }

    /// Boşaldıktan sonra `cooldown` geçen havuzlar kapanmıştır.
    mutating func expire(now: ContinuousClock.Instant) {
        pools = pools.filter { _, pool in pool.idleSince.map { now < $0 + cooldown } ?? true }
    }

    /// Bekleyen havuzlardan ilkinin kapanacağı an.
    func nextExpiry() -> ContinuousClock.Instant? { pools.values.compactMap { $0.idleSince.map { $0 + cooldown } }.min() }
}

/// FTP sunucularına giden bütün rclone işlerinin ortak bağlantı kuyruğu (madde 531).
///
/// Paylaşımlı sunucular IP başına bağlantıyı sınırlar (Pure-FTPd: "421 Too many connections (8) from this IP"). rclone
/// kendi başına bu sınırı kolayca aşar: iki klasör yüklemesi 11 bağlantı bırakır, tek klasör silme 9 bağlantı açar
/// (v1.76.1, yerel `rclone serve ftp` önünde sayan vekille ölçüldü, 2026-12-10). Reddedilen bağlantıyı rclone yeniden
/// dener, ama açık TLS'te ikinci deneme denetim bağlantısını TLS ile başlatır ve hata "tls: first record does not look
/// like a TLS handshake" diye görünür (`backend/ftp` `ftpConnection`: `initialConnection` yeniden denemede sıfırlanmaz).
///
/// Bu yüzden FTP bağlantısına (ve onu saran alias, crypt gibi bağlantılara) giden her rc çağrısı `RcloneClient.call`
/// içinde bu kuyruktan geçer: çağrıya `_config` ile rclone'un iç paralelliği kapatılır (`overrides`) ve çağrı, sunucunun
/// sayılan bağlantıları payını aşmayacaksa başlar, yoksa sırasını bekler. Üç pay vardır: aktarımlar `transferLimit`'e,
/// iş olarak yürüyen dosya işleri (silme, sunucuda kopyalama, boyut, özet; uzun sürebilirler) `limit`'e, arayüzün yanıtını
/// beklediği kısa çağrılar (klasör listeleme, bilgi, klasör oluşturma) `interactiveLimit`'e kadar yer alır: uzun işler
/// sunucuyu doldurmuşken de gezinme beklemez. Aktarımlar hiç beklemez: yer yoksa sırada kalır (`tryBegin`). Finder
/// birimleri (`rclone nfsmount`) ayrı süreçlerdir ve sayılmaz. aria2'nin aynı sunucudan `ftp://` indirmeleri de bu sayaca
/// yazılır (`tryBeginExternal`, madde 533).
public actor ServerConnectionQueue {
    /// Aktarımlar ve dosya işleri bir sunucuya aynı anda en çok bu kadar bağlantı açar (yaygın sınır 8'dir).
    public static let limit = 6
    /// Aktarımların payı: kalan iki bağlantı dosya işleri ve gezinme için boş kalır.
    public static let transferLimit = 4
    /// Kısa çağrıların (gezinme) payı: aktarımlar ve işler `limit`'i doldurmuşken de bir bağlantı onlara kalır. Sekizinci
    /// bağlantı başka istemcilere kalır.
    public static let interactiveLimit = 7
    /// rcd'nin `--ftp-idle-timeout` değeri (saniye): biten işin bağlantıları 2 sn'de kapanır (varsayılan 1 dakikadır).
    public static let idleTimeoutSeconds = 2
    /// Havuzun kapanması için beklenen süre: `idleTimeoutSeconds` ve bağlantıların kapanma payı.
    public static let cooldown: Duration = .seconds(3)
    /// FTP'ye giden çağrıların `_config`'i: tek listeleyen, tek aktaran, büyük dosyada tek akış. Ağırlıklar bunlarla ölçüldü.
    public static let overrides: [String: JSONValue] = ["Checkers": 1, "Transfers": 1, "MultiThreadStreams": 0]

    /// Sıraya girmiş işin yeri; iş bitince `leave` ile geri verilir.
    public struct Ticket: Sendable {
        let uses: [ConnectionLedger.Use]
    }

    private struct Waiter {
        let id: Int
        let interactive: Bool
        let uses: [ConnectionLedger.Use]
        let continuation: CheckedContinuation<Void, any Error>
    }

    /// Bağlantı adı → sunucu (FTP sunucusunun adresi); FTP'ye gitmeyen bağlantılar yoktur.
    private var servers: [String: String] = [:]
    private let limit: Int
    private let transferLimit: Int
    private let interactiveLimit: Int
    private var ledger: ConnectionLedger
    private var waiters: [Waiter] = []
    private var transfers: [String: [ConnectionLedger.Use]] = [:]
    private var external: [String: [ConnectionLedger.Use]] = [:]
    private var wake: Task<Void, Never>?
    private var nextID = 0

    public init(limit: Int = ServerConnectionQueue.limit, transferLimit: Int = ServerConnectionQueue.transferLimit,
                interactiveLimit: Int = ServerConnectionQueue.interactiveLimit, cooldown: Duration = ServerConnectionQueue.cooldown) {
        self.limit = limit
        self.transferLimit = transferLimit
        self.interactiveLimit = interactiveLimit
        ledger = ConnectionLedger(cooldown: cooldown)
    }

    /// Sırasını bekleyen iş var mı (rclone yeniden başlatılmadan önce sorulur).
    public var hasWaiters: Bool { !waiters.isEmpty }

    /// Sunucunun sayılan bağlantıları (kapanmış havuzlar düşülerek). aria2 de sorar: aynı sunucudan reddedilen indirmesi
    /// rclone'un işleri bitene kadar bekler (madde 532).
    public func total(_ server: String) -> Int {
        ledger.expire(now: .now)
        return ledger.total(server)
    }

    // MARK: Bağlantılar

    /// `config/dump` yanıtından FTP'ye giden bağlantıları öğrenir (her yanıtta yenilenir).
    public func learn(dump: JSONValue) { servers = Self.servers(from: dump) }

    /// `type = ftp` bağlantılar ve tek bir bağlantıyı saranlar (alias, crypt, chunker, compress, hasher: `remote = ad:yol`),
    /// sunucularıyla. Aynı sunucuya giden bağlantılar tek sınırı paylaşır. Birden çok bağlantıyı birleştirenler (union,
    /// combine) sayılmaz.
    static func servers(from dump: JSONValue) -> [String: String] {
        let sections = dump.object ?? [:]
        func server(_ name: String, depth: Int) -> String? {
            guard depth < 8, let section = sections[name]?.object else { return nil }
            if section["type"]?.string == "ftp" {
                let host = section["host"]?.string?.lowercased() ?? ""
                return host.isEmpty ? name : host
            }
            guard let target = section["remote"]?.string, let inner = remoteName(of: target.trimmingCharacters(in: .whitespaces)) else {
                return nil
            }
            return server(inner, depth: depth + 1)
        }
        return sections.keys.reduce(into: [:]) { result, name in result[name] = server(name, depth: 0) }
    }

    /// "ad:yol" ya da "ad,seçenek=değer:yol" içindeki bağlantı adı; yerel yollar ve yerinde arka uçlar (":tür,…:") için nil.
    static func remoteName(of fs: String) -> String? {
        guard let first = fs.first, first != "/", first != ":", let colon = fs.firstIndex(of: ":") else { return nil }
        let head = fs[..<colon]
        guard !head.contains("/") else { return nil }
        let name = head.split(separator: ",", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? ""
        return name.isEmpty ? nil : name
    }

    private func uses(of request: ServerRequest) -> [ConnectionLedger.Use] {
        request.fs.compactMap { fs in
            guard let name = Self.remoteName(of: fs), let server = servers[name] else { return nil }
            var key = fs
            while key.hasSuffix("/") { key.removeLast() }
            return ConnectionLedger.Use(server: server, fs: key, weight: request.heavy ? 2 : 1)
        }
    }

    /// Çağrı bir FTP sunucusuna gidiyorsa `_config`'i sınırlanmış parametreler; gitmiyorsa nil (çağrı olduğu gibi gider).
    public func limited(_ parameters: JSONValue, for request: ServerRequest) -> JSONValue? {
        guard !uses(of: request).isEmpty, var object = parameters.object else { return nil }
        object["_config"] = .object((object["_config"]?.object ?? [:]).merging(Self.overrides) { _, own in own })
        return .object(object)
    }

    // MARK: Gezinme ve dosya işleri (bekler)

    /// İşi sıraya alır ve sunucuda yer açılınca döner. FTP'ye gitmeyen iş beklemez (nil). Görev iptal edilirse sıradan çıkar.
    /// - Parameter interactive: Arayüzün yanıtını beklediği kısa çağrı: `interactiveLimit`'e kadar yer alır ve bekleyen
    ///   işlerin arkasında durmaz (yalnızca kendisi gibi kısa çağrıların).
    public func enter(_ request: ServerRequest, interactive: Bool = false) async throws -> Ticket? {
        let uses = uses(of: request)
        guard !uses.isEmpty else { return nil }
        try Task.checkCancellation()
        ledger.expire(now: .now)
        let involved = Set(uses.map(\.server))
        // Aynı sunucuyu bekleyen iş varken yeni gelen öne geçmez; kısa çağrı yalnızca kısa çağrıları bekler.
        let queued = waiters.contains { waiter in
            (waiter.interactive || !interactive) && waiter.uses.contains { involved.contains($0.server) }
        }
        if !queued, ledger.fits(uses, cap: interactive ? interactiveLimit : limit) {
            ledger.begin(uses)
            return Ticket(uses: uses)
        }
        let id = nextID
        nextID += 1
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                waiters.append(Waiter(id: id, interactive: interactive, uses: uses, continuation: continuation))
                scheduleWake()
            }
        } onCancel: {
            Task { await self.cancel(id) }
        }
        return Ticket(uses: uses)
    }

    /// İş bitti: bağlantıları havuzda bekler, `cooldown` sonra yer açılır.
    public func leave(_ ticket: Ticket?) {
        guard let ticket else { return }
        ledger.end(ticket.uses, now: .now)
        admitWaiters()
    }

    private func cancel(_ id: Int) {
        guard let index = waiters.firstIndex(where: { $0.id == id }) else { return }
        waiters.remove(at: index).continuation.resume(throwing: CancellationError())
        admitWaiters()
    }

    /// Bekleyenleri geliş sırasıyla başlatır; yer bulamayan iş, aynı sunucuyu bekleyen sonrakileri de tutar. Yer bulamayan
    /// uzun iş kısa çağrıları tutmaz (onların payı ayrıdır).
    private func admitWaiters() {
        ledger.expire(now: .now)
        var blocked: Set<String> = []
        var blockedJobs: Set<String> = []
        var remaining: [Waiter] = []
        for waiter in waiters {
            let involved = Set(waiter.uses.map(\.server))
            let free = blocked.isDisjoint(with: involved) && (waiter.interactive || blockedJobs.isDisjoint(with: involved))
            if free, ledger.fits(waiter.uses, cap: waiter.interactive ? interactiveLimit : limit) {
                ledger.begin(waiter.uses)
                waiter.continuation.resume()
            } else {
                if waiter.interactive { blocked.formUnion(involved) } else { blockedJobs.formUnion(involved) }
                remaining.append(waiter)
            }
        }
        waiters = remaining
        scheduleWake()
    }

    /// Bekleyen varsa, ilk havuz kapanınca yeniden bakılır.
    private func scheduleWake() {
        wake?.cancel()
        wake = nil
        guard !waiters.isEmpty, let expiry = ledger.nextExpiry() else { return }
        wake = Task { [weak self] in
            try? await Task.sleep(until: expiry, clock: .continuous)
            guard !Task.isCancelled else { return }
            await self?.admitWaiters()
        }
    }

    // MARK: Aktarımlar (beklemez)

    /// Aktarım şimdi başlayabilir mi; başlayabilirse yeri ayrılır. Yer yoksa ya da aynı sunucuyu bir dosya işi bekliyorsa
    /// aktarım sırada kalır. FTP'ye gitmeyen aktarım her zaman başlar.
    public func tryBegin(transfer id: String, _ request: ServerRequest) -> Bool {
        guard transfers[id] == nil else { return true }
        let uses = uses(of: request)
        guard !uses.isEmpty else { return true }
        ledger.expire(now: .now)
        let involved = Set(uses.map(\.server))
        let queued = waiters.contains { waiter in waiter.uses.contains { involved.contains($0.server) } }
        guard !queued, ledger.fits(uses, cap: transferLimit) else { return false }
        ledger.begin(uses)
        transfers[id] = uses
        return true
    }

    /// Yalnızca hâlâ çalışan aktarımların yeri kalır: biten, duraklatılan ve kaldırılanların bağlantıları bırakılır.
    public func retainTransfers(_ running: Set<String>) {
        let ended = transfers.keys.filter { !running.contains($0) }
        guard !ended.isEmpty else { return }
        for id in ended {
            if let uses = transfers.removeValue(forKey: id) { ledger.end(uses, now: .now) }
        }
        admitWaiters()
    }

    // MARK: Başka motorun bağlantıları (aria2'nin `ftp://` indirmeleri, madde 533)

    /// rclone dışındaki bir motorun aynı sunucuya açtığı bağlantılar aynı sayaca yazılır: yer varsa (aktarımların payı,
    /// `transferLimit`) ayrılır, yoksa ya da sunucuyu bir dosya işi bekliyorsa `false` döner ve iş bekletilir.
    /// - Parameter server: Sunucunun adresi (`ServerBusy.server(of:)`; FTP bağlantılarının `host` değeriyle aynı biçim).
    public func tryBeginExternal(_ id: String, server: String, connections: Int) -> Bool {
        guard external[id] == nil else { return true }
        ledger.expire(now: .now)
        let uses = [ConnectionLedger.Use(server: server, fs: id, weight: connections)]
        let queued = waiters.contains { waiter in waiter.uses.contains { $0.server == server } }
        guard !queued, ledger.fits(uses, cap: transferLimit) else { return false }
        ledger.begin(uses)
        external[id] = uses
        return true
    }

    /// Yalnızca hâlâ süren işlerin yeri kalır; ötekilerin bağlantıları hemen düşülür (kapanmayı bekleyen havuzları yoktur).
    public func retainExternal(_ running: Set<String>) {
        let ended = external.keys.filter { !running.contains($0) }
        guard !ended.isEmpty else { return }
        for id in ended {
            if let uses = external.removeValue(forKey: id) { ledger.remove(uses) }
        }
        admitWaiters()
    }
}
