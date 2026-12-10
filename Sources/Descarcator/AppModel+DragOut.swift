// SPDX-License-Identifier: GPL-3.0-only
import DescarcatorCore
import Foundation

/// Uzak dosyayı Finder dışındaki bir uygulamaya sürükleme (madde 457): söz dosya tamamen inince tamamlanır.
extension AppModel {
    /// Sürüklenen dosyaların indirildiği özel klasör (0700; yalnızca rclone yazar, açılışta silinir).
    var dragOutDirectory: URL { supportDirectory.appendingPathComponent("drag-out", isDirectory: true) }

    /// Finder dışındaki bir uygulamaya bırakılan öğe: dosya özel klasöre indirilir (aktarım listesinde ilerlemesiyle görünür),
    /// karantinaya alınır ve `destination`'a taşınır; `completion` ancak o zaman (ya da hatayla) çağrılır. Klasörler
    /// reddedilir: alan uygulama bir klasörün tamamını beklemez, Finder'a sürüklemek ya da indirmek gerekir.
    func deliverPromised(_ entry: RemoteEntry, from remote: RemoteConnection, to destination: URL, session: BrowserSession?,
                         completion: @escaping @Sendable (Error?) -> Void) {
        let session = session ?? mainBrowser
        let name = OpenSafety.visibleName(entry.name)
        if entry.isDirectory {
            appLog.info(.remote, "Drag out: refused a folder dropped into another app")
            let error = FilePromiseError.folder(entry.name)
            showAlert(AlertItem(error: error, settings: settings), in: session)
            completion(promiseError(error))
            return
        }
        appLog.info(.remote, "Drag out: downloading a file another app waits for")
        let staging = dragOutDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        do {
            try PrivateFiles.directory(dragOutDirectory)
        } catch {
            completion(promiseError(error))
            return
        }
        FilePromiseDelivery.fulfil(to: destination, staging: staging, origin: remote.fs + entry.path, timeout: filePromiseTimeout,
                                   transfer: { [weak self] file in
                                       guard let self else { throw CancellationError() }
                                       try await self.fetchForPromise(entry, from: remote, to: file)
                                   },
                                   completion: { [weak self] error in
                                       Task { @MainActor in
                                           guard let self else { return completion(error) }
                                           guard let error else {
                                               self.appLog.info(.remote, "Drag out: handed the file to the other app")
                                               return completion(nil)
                                           }
                                           self.appLog.warning(.remote, "Drag out: the file was not handed to the other app",
                                                               detail: String(describing: error))
                                           // Kullanıcının duraklattığı ya da kaldırdığı aktarım için uyarı gösterilmez.
                                           if !(error is CancellationError) {
                                               self.showAlert(AlertItem(title: self.settings.t(.errorTitle),
                                                                        message: self.settings.t(.dragOutFailed, name) + "\n"
                                                                            + self.settings.engineError(error)), in: session)
                                           }
                                           completion(self.promiseError(error))
                                       }
                                   })
    }

    /// Alan uygulamanın gösterebileceği hata (uygulamanın dilinde).
    func promiseError(_ error: Error) -> NSError {
        NSError(domain: NSCocoaErrorDomain, code: CocoaError.fileWriteUnknown.rawValue,
                userInfo: [NSLocalizedDescriptionKey: settings.engineError(error), NSUnderlyingErrorKey: error as NSError])
    }

    /// Sözün dosyasını rclone'un ayrı bir `operations/copyfile` işiyle indirir; aktarım listesinde geçici bir satır ilerlemeyi
    /// gösterir (kaydedilmez, söz bitince kalkar). Satır duraklatılır ya da kaldırılırsa iş durur ve söz biter.
    func fetchForPromise(_ entry: RemoteEntry, from remote: RemoteConnection, to file: URL) async throws {
        if let fetch = promiseFetch { return try await fetch(entry, file) }
        let folder = file.deletingLastPathComponent()
        // Özel klasör rclone'un kum havuzunda hep yazılabilirdir; izin yine de denetlenir (istemci ondan sonra alınır).
        guard await prepareFolderAccess(folder, for: .rclone) else { throw EngineError.sandboxUnavailable }
        guard let client = await rclone.client else { throw EngineError.notFound(.rclone) }
        let spec = RcloneSpec.into(file, entry: entry, from: remote)
        let id = TransferID(engine: .rclone, native: UUID().uuidString)
        filePromiseTransfers.insert(id)
        insertRecord(TransferRecord(id: id, name: file.lastPathComponent, status: .downloading, direction: .download,
                                    source: remote.fs + entry.path, directory: folder.path, localPath: file.path,
                                    totalBytes: entry.size, sawIncomplete: true, rclone: spec))
        defer {
            records[id] = nil
            rcloneProgress[id] = nil
            filePromiseTransfers.remove(id)
            recordsDirty = true
            rebuildTransfers(live: Dictionary(uniqueKeysWithValues: transfers.filter { $0.id.engine != .rclone }.map { ($0.id, $0) }))
        }
        // Madde 531: sürüklenen dosyanın işi de FTP sunucusunun bağlantı kuyruğunda sırasını bekler ve yerini bitene kadar tutar.
        let ticket = try await rclone.queue.enter(spec.serverRequest)
        defer { Task { [queue = rclone.queue] in await queue.leave(ticket) } }
        let job = try await spec.start(with: client)
        guard records[id]?.status.isActive == true else {
            try? await client.stopJob(job)
            throw CancellationError()
        }
        records[id]?.rclone?.jobID = job
        do {
            while true {
                try await Task.sleep(for: filePromisePoll)
                // Duraklatma işi zaten durdurdu; kaldırma kaydı sildi.
                guard records[id]?.rclone?.jobID == job, records[id]?.status.isActive == true else { throw CancellationError() }
                let status = try await client.jobStatus(job)
                if let stats = try? await client.stats(job: job), records[id] != nil {
                    records[id]?.completedBytes = stats.bytes
                    if let total = stats.totalBytes { records[id]?.totalBytes = max(total, stats.bytes) }
                    rcloneProgress[id] = RcloneProgress(speed: status.finished ? 0 : stats.speed, eta: status.finished ? nil : stats.eta)
                    rebuildTransfers(live: Dictionary(uniqueKeysWithValues: transfers.filter { $0.id.engine != .rclone }.map { ($0.id, $0) }))
                }
                guard status.finished else { continue }
                guard status.success else { throw RPCError.engine(status.error ?? "") }
                return
            }
        } catch is CancellationError {
            try? await client.stopJob(job)
            throw CancellationError()
        }
    }
}
