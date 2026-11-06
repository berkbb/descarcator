// SPDX-License-Identifier: GPL-3.0-only
import DescarcatorCore
import Foundation

// MARK: - aria2'nin bir bağlantıdan açtığı Metalink'ler (madde 482)

/// Yalnızca Metalink'e yönlendiren, Metalink'i türüyle (`Content-Type`) ya da `Accept` görüşmesiyle veren bağlantıyı ve
/// `ftp://…/x.meta4` bağlantısını aria2 kendisi açar (`follow-metalink=true`) ve dosyalarını belgedeki adlarla var olan
/// klasöre yazabilirdi (madde 470). Her `aria2.addUri` `pause-metadata=true` ile eklenir: aria2 belgeden doğan indirmeleri
/// duraklatılmış oluşturur (1.37.0 ile ölçüldü: yönlendirme, tür ve `Accept` durumlarında üçünde de `paused`, `files[].path`
/// belgedeki adlarla, klasöre hiçbir şey yazılmadan). Uygulama aria2'nin kaydettiği belgeyi `MetalinkNames.prepare` ile
/// denetler: adlar klasörde boşsa indirmeleri sürdürür, değilse onları kaldırıp (duraklatılmış indirme klasöre dokunmamıştır)
/// belgeyi boş adlarla yeniden ekler ve söyler. Belge okunamazsa indirmeler kaldırılır ve ileti söyler.
extension AppModel {
    /// - Returns: aria2'de bir şey değişti (durumlar yeniden okunmalı).
    func checkMetalinkFollowers(_ statuses: [JSONValue], client: Aria2Client) async -> Bool {
        var parents: [String: JSONValue] = [:]
        var groups: [String: [JSONValue]] = [:]
        for status in statuses {
            guard let gid = status["gid"]?.string, !gid.isEmpty else { continue }
            if status["followedBy"]?.array?.isEmpty == false { parents[gid] = status }
            guard let parent = status["following"]?.string, !parent.isEmpty, status["status"]?.string == "paused",
                  status["completedLength"]?.int64 ?? 0 == 0, records[TransferID(engine: .aria2, native: gid)] == nil,
                  !removedTransfers.contains(TransferID(engine: .aria2, native: gid)) else { continue }
            groups[parent, default: []].append(status)
        }
        var changed = false
        var given: [String: Set<String>] = [:]
        for (parentGID, followers) in groups.sorted(by: { $0.key < $1.key }) {
            let parentID = TransferID(engine: .aria2, native: parentGID)
            let gids = followers.compactMap { $0["gid"]?.string }
            // Yalnızca uygulamanın eklediği bağlantılar ve belgeden doğan bütün indirmeler duraklatılmışken.
            guard let parentRecord = records[parentID], let source = parentRecord.source, let parent = parents[parentGID],
                  Set(parent["followedBy"]?.array?.compactMap(\.string) ?? []) == Set(gids),
                  let directory = followers.first?["dir"]?.string, !directory.isEmpty,
                  let saved = parent["files"]?.array?.first?["path"]?.string, !saved.isEmpty else { continue }
            let folder = URL(fileURLWithPath: directory, isDirectory: true)
            let name = Aria2Mapper.nameFromURI(source) ?? source
            changed = true
            do {
                guard let document = try? Self.readSmallFile(URL(fileURLWithPath: saved)) else {
                    throw MetalinkAddError.refused(name: name)
                }
                let prepared = try MetalinkNames.prepare(document, name: name, in: folder,
                                                         excluding: (given[folder.path] ?? []).union(unfinishedAria2TopLevels(in: folder)),
                                                         portable: destinationFileSystem(of: folder).restrictsNames)
                var added = gids
                if prepared.renames.isEmpty {
                    for gid in gids { try await client.unpause(gid) }
                } else {
                    for gid in gids { try await client.remove(gid) }
                    added = try await client.addMetalink(prepared.data, directory: folder)
                }
                for gid in added {
                    var record = TransferRecord(id: TransferID(engine: .aria2, native: gid), name: gid, status: .queued, source: source,
                                                directory: folder.path, sawIncomplete: true, labels: parentRecord.labels)
                    record.fromMetalink = true
                    insertRecord(record)
                }
                given[folder.path, default: []].formUnion(prepared.topLevels)
                if let renamed = prepared.renames.first {
                    showToast(prepared.renames.count == 1
                        ? settings.t(.toastMetalinkKeptBoth, OpenSafety.visibleName(renamed.old), OpenSafety.visibleName(renamed.new))
                        : settings.t(.toastMetalinkKeptBothMany, prepared.renames.count), systemImage: "doc.on.doc")
                }
                appLog.info(.app, "Metalink opened by aria2 checked: \(added.count) download(s), \(prepared.renames.count) renamed")
            } catch {
                // Denetlenemeyen belgenin indirmeleri klasöre yazmaz.
                for gid in gids { try? await client.remove(gid) }
                showToast(settings.engineError(error), systemImage: "exclamationmark.triangle")
                appLog.info(.app, "Metalink opened by aria2 removed: its document could not be checked")
            }
            // Bağlantının kendi satırı belgenin dosyalarına dönüşür (aria2 belgeyi bitmiş sayar, listede göstermez).
            records[parentID] = nil
            removedTransfers.insert(parentID)
            selection.remove(parentID)
            recordsDirty = true
        }
        return changed
    }
}
