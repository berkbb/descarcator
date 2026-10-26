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
    func loadRemoteInfo(_ entry: RemoteEntry) async {
        guard let remote = browser?.remote else { return }
        remoteChecksumTask?.cancel()
        remoteInfo = RemoteInfoState(remote: remote.name, path: entry.path, info: RemoteItemInfo(entry: entry))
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
            guard !Task.isCancelled, isShowingInfo(remote: remote.name, path: entry.path) else { return }
            remoteInfo?.info = info ?? RemoteItemInfo(entry: entry)
            remoteInfo?.isLoading = false
            if info == nil { remoteInfo?.error = settings.t(.infoItemMissing) }
            if !types.isEmpty { remoteInfo?.checksums = .shown }
        } catch is CancellationError {
            return
        } catch {
            guard !Task.isCancelled, isShowingInfo(remote: remote.name, path: entry.path) else { return }
            remoteInfo?.isLoading = false
            remoteInfo?.error = settings.engineError(error)
        }
    }

    /// Kullanıcı istedi: özetler hesaplanır. Arka uç özet bildirebiliyorsa sunucuda ya da dosya okunarak (yaygın türler),
    /// bildiremiyorsa dosya indirilerek SHA-256.
    func computeChecksums() {
        guard let state = remoteInfo, let remote = browser?.remote, remote.name == state.remote,
              let entry = state.info?.entry, !entry.isDirectory else { return }
        remoteChecksumTask?.cancel()
        remoteInfo?.checksums = .computing
        remoteChecksumTask = Task { [weak self] in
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
                guard !Task.isCancelled, self.isShowingInfo(remote: remote.name, path: entry.path), let current = self.remoteInfo?.info else { return }
                self.remoteInfo?.info = RemoteItemInfo(entry: current.entry, hashes: hashes, metadata: current.metadata)
                self.remoteInfo?.checksums = .shown
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled, self.isShowingInfo(remote: remote.name, path: entry.path) else { return }
                self.remoteInfo?.checksums = .failed(self.settings.engineError(error))
            }
        }
    }

    /// Seçim değişti ya da panel kapandı: süren özet hesaplaması durdurulur (rclone'daki iş de).
    func clearRemoteInfo() {
        remoteChecksumTask?.cancel()
        remoteChecksumTask = nil
        remoteInfo = nil
    }

    /// "Bilgi Al": öğe seçilir ve Ayrıntılar açılır.
    func showInfo(_ entry: RemoteEntry) {
        browserSelection = [entry.id]
        isInspectorVisible = true
    }

    private func isShowingInfo(remote: String, path: String) -> Bool {
        remoteInfo?.remote == remote && remoteInfo?.path == path
    }
}
