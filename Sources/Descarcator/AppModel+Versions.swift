// SPDX-License-Identifier: GPL-3.0-only
import DescarcatorCore
import Foundation

/// Önceki sürümler sayfası (bir uzak dosya için).
struct VersionsRequest: Identifiable {
    let id = UUID()
    let remote: RemoteConnection
    let entry: RemoteEntry
    /// Ekran dışı çizim ve düzen testleri: sayfa bu sürümlerle açılır (rclone'a gidilmez).
    var preview: [RemoteVersion]?
}

/// Sunucudaki dosyaların önceki sürümleri (madde 47): üzerine yazarken saklama, listeleme ve geri yükleme.
extension AppModel {
    /// Üzerine yazılan öğenin önceki sürümünün yeri; Ayarlar'da sürüm saklama kapatıldıysa nil.
    func backup(forItem name: String, isDirectory: Bool, in folder: String, on remote: RemoteConnection) -> RemoteBackup? {
        settings.keepRemoteVersions ? RemoteBackup.item(named: name, isDirectory: isDirectory, in: folder, on: remote) : nil
    }

    func requestVersions(_ entry: RemoteEntry, in session: BrowserSession? = nil) {
        let session = session ?? mainBrowser
        guard let remote = session.browser?.remote, !entry.isDirectory else { return }
        session.versionsRequest = VersionsRequest(remote: remote, entry: entry)
    }

    /// Dosyanın önceki sürümleri, en yeniden en eskiye.
    func versions(for request: VersionsRequest) async throws -> [RemoteVersion] {
        if let preview = request.preview { return preview }
        guard let client = await rclone.client else { throw EngineError.notFound(.rclone) }
        let versions = try await client.versions(of: request.entry.path, on: request.remote)
        touchSession(request.remote.name)
        return versions
    }

    /// Sürümü dosyanın yerine geri yükler; şimdiki dosya (ayar açıksa) önceki sürüm olarak saklanır.
    /// - Parameter session: Geri yükleyen tarayıcı (balon orada, madde 159); verilmezse sayfası bu isteği gösteren tarayıcı.
    func restore(_ version: RemoteVersion, for request: VersionsRequest, in session: BrowserSession? = nil) async throws {
        let acting = session ?? browserSessions.first { $0.versionsRequest?.id == request.id }
        guard let client = await rclone.client else { throw EngineError.notFound(.rclone) }
        let folder = RemotePath.parent(request.entry.path)
        let backup = backup(forItem: request.entry.name, isDirectory: false, in: folder, on: request.remote)
        try await client.restore(version, to: request.entry.path, on: request.remote, backup: backup)
        touchSession(request.remote.name)
        // Saklama kuralı (madde 100): yeni sürüm bırakıldı; onay verilen sunucuda eskiler kaldırılır.
        if backup != nil { await pruneVersions(of: request.entry.name, in: folder, on: request.remote) }
        showToast(settings.t(.versionsRestored, OpenSafety.visibleName(request.entry.name)), systemImage: "clock.arrow.circlepath",
                  in: acting)
        // Bu bağlantıyı gösteren her tarayıcı yeniden listelenir (madde 37).
        await reloadSessions(showing: request.remote.name)
    }

    /// Sürümü indirme klasörüne indirir (sürümün adıyla; aynı adlı öğe varsa yeni ad seçilir).
    func download(_ version: RemoteVersion, for request: VersionsRequest, in session: BrowserSession? = nil) {
        let acting = session ?? browserSessions.first { $0.versionsRequest?.id == request.id }
        let directory = settings.downloadDirectory
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let target = UniqueName.available(for: version.name, in: directory)
        let spec = RcloneSpec(srcFs: version.fs, srcRemote: version.path, dstFs: directory.path, dstRemote: target.lastPathComponent,
                              isDirectory: false)
        insertRecord(TransferRecord(
            id: TransferID(engine: .rclone, native: UUID().uuidString), name: target.lastPathComponent, status: .queued,
            direction: .download, source: version.fs + version.path, directory: directory.path, localPath: target.path,
            totalBytes: version.size, sawIncomplete: true, rclone: spec
        ))
        showToast(settings.t(.toastAdded, 1), systemImage: "arrow.down.circle.fill", in: acting)
        Task { await refresh() }
    }
}
