// SPDX-License-Identifier: GPL-3.0-only
import AppKit
import DescarcatorCore
import Foundation

/// "Descarcator ile Yükle" sayfasının isteği (madde 97): Finder hizmetinin ya da hedefi belirsiz bir kestirmenin öğeleri.
struct UploadTargetRequest: Identifiable {
    let id = UUID()
    var items: [URL]
    /// Sayfanın önerdiği bağlantı ve klasör (kestirmenin verdiği; yoksa ana tarayıcıda açık olan ya da ilk bağlantı).
    var remote: String?
    var folder: String?
    /// Ekran dışı çizim ve düzen testleri: klasör listesi rclone'a gidilmeden verilir.
    var preview: [RemoteEntry]?
}

/// Başka bir uygulamadan ya da kenar çubuğundan gelen bir yüklemenin `requestUpload`'dan sonraki durumu (madde 97).
enum UploadHandoffOutcome: Equatable {
    /// Yüklemeye eklenen öğe sayısı.
    case started(Int)
    /// Sunucuda aynı adlı öğeler var: ana penceredeki sayfa soruyor (hiçbir şeyin üzerine yazılmaz).
    case asking
    /// Hiçbir öğe eklenmedi (ör. korunan klasördeki öğeler: uyarıyı ana pencere gösterir).
    case nothingStarted
    /// Böyle bir bağlantı yok.
    case noConnection
    /// Sunucudaki klasör listelenemedi (ileti rclone'un hatasından, kullanıcının dilinde).
    case folderFailed(String)
}

/// Finder'dan, Kestirmeler'den ve kenar çubuğundan yükleme (madde 97, Copiator'ın "Send to a Copiator Routine" hizmeti,
/// `RunRoutineOnFilesIntent` ve kenar çubuğuna bırakma gibi). Üç giriş de ana tarayıcıyı bağlantının klasöründe açar, klasörü
/// yeniden listeler ve öğeleri `requestUpload`'a verir: korunan klasör uyarısı, aynı adlı öğe sayfası (madde 39, 86, 136,
/// 148) ve bitmemiş yüklemelerin adları her zamanki gibi uygulanır; hiçbir şey sormadan üzerine yazılmaz. Finder hizmeti
/// yalnızca sayfayı açar: kullanıcı Buraya Yükle'ye basana kadar hiçbir şey yüklenmez ve hiçbir sunucuya bağlanılmaz
/// (anayasa 16). Kestirme kullanıcının kendi otomasyonudur: bağlantısı tam olarak bulunursa yükler, bulunmazsa sayfayı açar.
extension AppModel {
    /// Yüklenebilecek yerel öğeler: var olan dosyalar ve klasörler, sırası korunmuş, yinelenmeden. Sembolik bağlar alınmaz
    /// (rclone'un yerel arka ucu onları atlar; yükleme boş biterdi), dosya olmayan adresler de.
    static func uploadableItems(_ urls: [URL]) -> [URL] {
        var seen = Set<String>()
        return urls.compactMap { url -> URL? in
            guard url.isFileURL else { return nil }
            let item = url.standardizedFileURL
            var status = stat()
            guard lstat(item.path, &status) == 0 else { return nil }
            let kind = status.st_mode & S_IFMT
            guard kind == S_IFREG || kind == S_IFDIR, seen.insert(item.path).inserted else { return nil }
            return item
        }
    }

    /// Finder hizmetinin öğeleri: ana pencere öne gelir ve "Descarcator ile Yükle" sayfası açılır (açıksa öğeler eklenir);
    /// açılış bitmediyse sonunda açılır. Günlüğe yalnızca sayı yazılır.
    func receiveUploadItems(_ items: [URL]) {
        guard !isQuitting else {
            appLog.info(.transfer, "Items to upload from the Services menu ignored: the app is quitting")
            return
        }
        appLog.info(.transfer, "Items to upload received from the Services menu: \(items.count)")
        guard !items.isEmpty else { return }
        presentMainWindow()
        guard launchFinished else {
            pendingUploadItems += items
            return
        }
        beginUploadTarget(items)
    }

    /// Açılışın sonunda: beklerken gelen yüklenecek öğeler tek bir sayfada. - Returns: Sayfa açıldı.
    @discardableResult
    func presentPendingUploadItems() -> Bool {
        let pending = Self.uploadableItems(pendingUploadItems)
        pendingUploadItems = []
        guard !pending.isEmpty, !isQuitting else { return false }
        presentMainWindow()
        beginUploadTarget(pending)
        return true
    }

    /// Sayfayı açar; açık bir sayfa varsa öğeleri ona ekler (sayfa yeniden açılmaz, seçilen bağlantı ve klasör kalır).
    func beginUploadTarget(_ items: [URL], remote: String? = nil, folder: String? = nil) {
        if var request = uploadTargetRequest {
            request.items = Self.uploadableItems(request.items + items)
            uploadTargetRequest = request
            return
        }
        // Önerilen bağlantı: verilen, yoksa ana tarayıcıda açık olan, yoksa ilk bağlantı; klasör onunla birlikte.
        let open = mainBrowser.browser
        let name = remote.flatMap { name in remotes.first { $0.name == name }?.name } ?? open?.remote.name ?? remotes.first?.name
        let path = folder.map(RemotePath.normalized) ?? (open?.remote.name == name ? open?.path : nil) ?? name.map { settings.startFolder(for: $0) }
        uploadTargetRequest = UploadTargetRequest(items: items, remote: name, folder: path)
    }

    /// Sayfanın (ve "Taşı…"nın) klasör listesi: sunucudaki klasörün alt klasörleri, ada göre.
    func remoteFolders(in path: String, on remote: RemoteConnection) async throws -> [RemoteEntry] {
        guard let client = await rclone.client else { throw EngineError.notFound(.rclone) }
        return try await client.list(remote, path: path).filter(\.isDirectory)
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    /// Öğeleri bağlantının klasörüne yükler: ana pencere öne gelir, tarayıcı bağlantıyı bu klasörde açar (klasör verilmezse
    /// tarayıcı bu bağlantıdaysa olduğu yerde kalır, değilse başlangıç klasöründe açılır), klasör yeniden listelenir ve öğeler
    /// `requestUpload`'a verilir. Sunucuya ad sorulursa (madde 148) o da beklenir.
    /// - Parameter symlinks: Madde 103: "Descarcator ile Yükle" sayfasında bu yüklemenin klasörleri için seçilen sembolik bağ
    ///   seçeneği; nil: Ayarlar'daki seçenek.
    func uploadFromOtherApp(_ urls: [URL], toRemote name: String, folder: String?,
                            symlinks: SymlinkMode? = nil) async -> UploadHandoffOutcome {
        guard remotes.contains(where: { $0.name == name }) else { return .noConnection }
        let session = mainBrowser
        presentMainWindow()
        // Önce tarayıcı (ContentView'ün seçim değişikliği bağlantıyı yolsuz açar: o zaman zaten burada olur).
        let listing = selectRemote(name, path: folder.map(RemotePath.normalized), in: session)
        sidebarSelection = .remote(name)
        if let listing { await listing.value } else { await reloadBrowser(in: session) }
        // Bu arada başlayan daha yeni bir listeleme (ör. biten bir yüklemeden sonra) bizimkini geçersiz kıldıysa o beklenir:
        // aynı ad denetimi eski bir listeyle yapılmaz.
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: .seconds(60))
        while session.browser?.isLoading == true, session.browser?.remote.name == name, clock.now < deadline {
            try? await Task.sleep(for: .milliseconds(50))
        }
        guard let state = session.browser, state.remote.name == name, !state.isLoading else { return .nothingStarted }
        if let error = state.error { return .folderFailed(error) }
        let before = Set(records.keys)
        let previousQuestion = session.sameNameRequest?.id
        await requestUpload(urls, in: session, symlinks: symlinks)?.value
        let asking = session.isClosed ? mainBrowser : session
        if let question = asking.sameNameRequest, question.id != previousQuestion { return .asking }
        let started = records.filter { !before.contains($0.key) && $0.value.direction == .upload }.count
        return started > 0 ? .started(started) : .nothingStarted
    }

    /// Kenar çubuğundaki bir bağlantıya bırakılan Finder öğeleri (madde 97): bağlantının açık klasörüne (tarayıcı o
    /// bağlantıdaysa) ya da başlangıç klasörüne, `uploadFromOtherApp` ile. - Returns: Yüklemenin görevi; öğe yoksa ya da önce soruluyorsa (madde 128) nil.
    @discardableResult
    func uploadDropped(_ urls: [URL], onConnection name: String) -> Task<UploadHandoffOutcome, Never>? {
        let items = Self.uploadableItems(urls)
        guard !items.isEmpty, remotes.contains(where: { $0.name == name }) else { return nil }
        appLog.info(.transfer, "Items dropped on a connection in the sidebar: \(items.count)")
        // Madde 128: ayar açıksa önce sorulur (yükleme yanıttan sonra başlar; görev yok).
        guard !settings.confirmDropUploads else {
            let open = mainBrowser.browser
            let folder = open?.remote.name == name ? open?.path ?? "" : settings.startFolder(for: name)
            confirmDroppedUpload(items.count, remote: name, folder: folder, in: mainBrowser) { [weak self] in
                Task { await self?.uploadFromOtherApp(items, toRemote: name, folder: nil) }
            }
            return nil
        }
        return Task { await uploadFromOtherApp(items, toRemote: name, folder: nil) }
    }

    /// Kenar çubuğundaki bir eşitleme çiftine bırakılan Finder öğeleri (madde 97): çiftin sunucudaki klasörüne,
    /// `uploadFromOtherApp` ile. Çiftin çalışması sürerken bırakılanlar alınmaz (çalışmanın gördüğü klasör değişmesin).
    /// - Returns: Yükleme başladı; bırakılanlar arasında öğe yoksa, çift ya da bağlantısı yoksa, çalışıyorsa ya da önce
    ///   soruluyorsa (madde 128) nil.
    @discardableResult
    func uploadDropped(_ urls: [URL], onSyncPair id: UUID) -> Task<UploadHandoffOutcome, Never>? {
        let items = Self.uploadableItems(urls)
        guard !items.isEmpty, let pair = syncPairs.first(where: { $0.id == id }), activeSyncRun(id) == nil,
              remotes.contains(where: { $0.name == pair.remote }) else { return nil }
        appLog.info(.transfer, "Items dropped on a sync pair in the sidebar: \(items.count)")
        guard !settings.confirmDropUploads else {
            confirmDroppedUpload(items.count, remote: pair.remote, folder: RemotePath.normalized(pair.remotePath), in: mainBrowser) { [weak self] in
                Task { await self?.uploadFromOtherApp(items, toRemote: pair.remote, folder: pair.remotePath) }
            }
            return nil
        }
        return Task { await uploadFromOtherApp(items, toRemote: pair.remote, folder: pair.remotePath) }
    }
}
