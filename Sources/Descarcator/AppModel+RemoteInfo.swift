// SPDX-License-Identifier: GPL-3.0-or-later
import DescarcatorCore
import Foundation

/// Bilgi panelindeki öğenin durumu (madde 30).
struct RemoteInfoState: Equatable {
    /// Özetlerin durumu. Sunucunun hazır sakladığı özetler bilgiyle birlikte gelir; dosyayı okuyarak hesaplanan özetler
    /// (yerel diskler, SFTP) ve indirerek hesaplanan SHA-256 (özetsiz sunucular) yalnızca istenince hesaplanır.
    enum Checksums: Equatable {
        /// Henüz istenmedi (yavaş özetli ya da özetsiz arka uç).
        case notRequested
        case computing
        /// İstenip hesaplandı ya da sunucuda hazırdı (boş olabilir).
        case shown
        case failed(String)
    }

    let remote: String
    let path: String
    var info: RemoteItemInfo?
    var isLoading = true
    var error: String?
    var checksums: Checksums = .notRequested
}

/// Bilgi paneli (madde 30): tarayıcıda Ayrıntılar açıkken seçili öğenin boyutu, zamanı, MIME türü, izinleri ve sahibi
/// (arka uç bildiriyorsa; değiştirilemez) ve özetleri. Büyük bir dosyanın özetini sunucuda hesaplamak yavaş ve pahalı
/// olabilir: yalnızca sunucunun hazır sakladığı özetler kendiliğinden istenir.
extension AppModel {
    /// Ayrıntılar'da tek seçili öğenin bilgisini okur (görünüm `task(id:)` ile çağırır; seçim değişince iptal edilir).
    func loadRemoteInfo(_ entry: RemoteEntry, in session: BrowserSession? = nil) async {
        let session = session ?? mainBrowser
        guard let remote = session.browser?.remote else { return }
        session.checksumTask?.cancel()
        session.remoteInfo = RemoteInfoState(remote: remote.name, path: entry.path, info: RemoteItemInfo(entry: entry))
        do {
            guard let client = await rclone.client else { throw EngineError.notFound(.rclone) }
            let support: RemoteHashSupport
            if let known = remoteHashSupport[remote.name] {
                support = known
            } else {
                support = try await client.hashSupport(remote)
                remoteHashSupport[remote.name] = support
            }
            let types = entry.isDirectory ? [] : support.freeTypes
            let info = try await client.info(remote, path: entry.path, hashTypes: types)
            touchSession(remote.name)
            guard !Task.isCancelled, isShowingInfo(remote: remote.name, path: entry.path, in: session) else { return }
            session.remoteInfo?.info = info ?? RemoteItemInfo(entry: entry)
            session.remoteInfo?.isLoading = false
            if info == nil { session.remoteInfo?.error = settings.t(.infoItemMissing) }
            if !types.isEmpty { session.remoteInfo?.checksums = .shown }
        } catch is CancellationError {
            return
        } catch {
            guard !Task.isCancelled, isShowingInfo(remote: remote.name, path: entry.path, in: session) else { return }
            session.remoteInfo?.isLoading = false
            session.remoteInfo?.error = settings.engineError(error)
        }
    }

    /// Kullanıcı istedi: özetler hesaplanır. Arka uç özet bildirebiliyorsa sunucuda ya da dosya okunarak (yaygın türler),
    /// bildiremiyorsa dosya indirilerek SHA-256.
    func computeChecksums(in session: BrowserSession? = nil) {
        let session = session ?? mainBrowser
        guard let state = session.remoteInfo, let remote = session.browser?.remote, remote.name == state.remote,
              let entry = state.info?.entry, !entry.isDirectory else { return }
        session.checksumTask?.cancel()
        session.remoteInfo?.checksums = .computing
        session.checksumTask = Task { [weak self] in
            guard let self else { return }
            do {
                guard let client = await self.rclone.client else { throw EngineError.notFound(.rclone) }
                let support: RemoteHashSupport
                if let known = self.remoteHashSupport[remote.name] { support = known } else { support = try await client.hashSupport(remote) }
                var hashes = state.info?.hashes ?? [:]
                if support.types.isEmpty {
                    hashes["sha256"] = try await client.hashByDownloading(remote, path: entry.path, type: "sha256")
                } else if let info = try await client.info(remote, path: entry.path, hashTypes: support.onDemandTypes) {
                    hashes.merge(info.hashes) { $1 }
                }
                guard !Task.isCancelled, self.isShowingInfo(remote: remote.name, path: entry.path, in: session), let current = session.remoteInfo?.info else { return }
                session.remoteInfo?.info = RemoteItemInfo(entry: current.entry, hashes: hashes, metadata: current.metadata)
                session.remoteInfo?.checksums = .shown
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled, self.isShowingInfo(remote: remote.name, path: entry.path, in: session) else { return }
                session.remoteInfo?.checksums = .failed(self.settings.engineError(error))
            }
        }
    }

    /// Seçim değişti ya da panel kapandı: süren özet hesaplaması durdurulur (rclone'daki iş de).
    func clearRemoteInfo(in session: BrowserSession? = nil) {
        let session = session ?? mainBrowser
        session.checksumTask?.cancel()
        session.checksumTask = nil
        session.remoteInfo = nil
    }

    /// "Bilgi Al": öğe seçilir ve Ayrıntılar açılır.
    func showInfo(_ entry: RemoteEntry, in session: BrowserSession? = nil) {
        let session = session ?? mainBrowser
        session.selection = [entry.id]
        if session.isMain { isInspectorVisible = true } else { session.isInspectorVisible = true }
    }

    private func isShowingInfo(remote: String, path: String, in session: BrowserSession) -> Bool {
        session.remoteInfo?.remote == remote && session.remoteInfo?.path == path
    }
}
