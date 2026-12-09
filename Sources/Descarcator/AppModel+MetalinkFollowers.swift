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
            // Yarım dosyası olan indirme de toplanır (madde 498'in eşlemesi için); adları denetlenen grupta hepsi 0 olmalıdır.
            guard let parent = status["following"]?.string, !parent.isEmpty, status["status"]?.string == "paused",
                  records[TransferID(engine: .aria2, native: gid)] == nil,
                  !removedTransfers.contains(TransferID(engine: .aria2, native: gid)) else { continue }
            groups[parent, default: []].append(status)
        }
        var changed = false
        var given: [String: Set<String>] = [:]
        let live = Set(statuses.compactMap { $0["gid"]?.string })
        for (parentGID, followers) in groups.sorted(by: { $0.key < $1.key }) {
            let parentID = TransferID(engine: .aria2, native: parentGID)
            let gids = followers.compactMap { $0["gid"]?.string }
            // Madde 498: aria2 yeniden başladı ve oturumundaki bağlantının belgesinden indirmeleri yeniden yaptı: yolu eski bir
            // kayda uyanlar o kaydı sürdürür (bağlantının kaydı ister önceki oturumda kalkmış, ister birleştirmede yeni doğmuş olsun).
            if let parent = parents[parentGID], await adoptRestartedFollowers(followers, parent: parent, live: live, client: client) {
                changed = true
                records[parentID] = nil
                removedTransfers.insert(parentID)
                selection.remove(parentID)
                recordsDirty = true
                continue
            }
            // Yalnızca uygulamanın eklediği bağlantılar ve belgeden doğan bütün indirmeler duraklatılmışken.
            guard followers.allSatisfy({ $0["completedLength"]?.int64 ?? 0 == 0 }),
                  let parentRecord = records[parentID], let source = parentRecord.source, let parent = parents[parentGID],
                  Set(parent["followedBy"]?.array?.compactMap(\.string) ?? []) == Set(gids),
                  // Madde 520: belgenin indirmeleri bağlantının kaydındaki (uygulamanın verdiği) klasöre eklenir; aria2'nin
                  // bildirdiği `dir` kayda ve kum havuzu iznine geçmez.
                  let directory = parentRecord.directory, !directory.isEmpty,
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
                    added = try await client.addMetalink(prepared.data, directory: folder, referer: parentRecord.referer)
                }
                for gid in added {
                    var record = TransferRecord(id: TransferID(engine: .aria2, native: gid), name: gid, status: .queued, source: source,
                                                directory: folder.path, sawIncomplete: true, labels: parentRecord.labels, referer: parentRecord.referer)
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

    /// Madde 498 (aria2 1.37.0 ile ölçüldü): aria2'nin oturumu bir bağlantının açtığı Metalink'ten yalnızca bağlantıyı tutar.
    /// Yeniden başlayınca belgeyi yeniden indirir (eskisinin yanına "list.1") ve dosyalarına yeni, duraklatılmış indirmeler
    /// açar; eski kayıtlar "motorda yok" kalırdı ve yeni indirmeler düz satırlar olurdu. Burada her yeni indirme yoluyla eski
    /// bir kayda eşlenir: aria2'de olmayan, Metalink'ten gelen, bitmemiş (ya da yalnızca "motorda yok") kayıt yeni kimlikle
    /// sürer (ad, etiketler, zaman çizelgesi, geçmiş korunur; yarım dosya `.aria2` denetim dosyasıyla kaldığı yerden sürer);
    /// kullanıcının duraklattığı kayıt duraklatılmış kalır. Bitmiş bir kaydın dosyasına yeniden açılan indirme kaldırılır
    /// (aria2 yanına "a.1.txt" yazardı). Uymayan indirmelere dokunulmaz.
    /// - Returns: En az bir indirme eski bir kayda uydu; grup burada işlendi.
    func adoptRestartedFollowers(_ followers: [JSONValue], parent: JSONValue, live: Set<String>, client: Aria2Client) async -> Bool {
        var candidates: [String: TransferRecord] = [:]
        var ambiguous = Set<String>()
        for record in records.values where record.id.engine == .aria2 && record.fromMetalink == true && !live.contains(record.id.native)
            && !removedTransfers.contains(record.id) && record.status != .stopped && record.diskWait == nil && record.nameCheck == nil
            && (record.status != .failed || record.note == .missingInEngine) {
            guard let path = record.localPath, !path.isEmpty else { continue }
            let key = URL(fileURLWithPath: path).standardizedFileURL.path
            if candidates.updateValue(record, forKey: key) != nil { ambiguous.insert(key) }
        }
        var matches: [(gid: String, old: TransferRecord)] = []
        for follower in followers {
            guard let gid = follower["gid"]?.string, let path = follower["files"]?.array?.first?["path"]?.string, !path.isEmpty else { continue }
            let key = URL(fileURLWithPath: path).standardizedFileURL.path
            // Aynı yolu gösteren iki kayıt: hangisinin sürdüğü bilinemez, eşlenmez.
            guard !ambiguous.contains(key), let old = candidates.removeValue(forKey: key) else { continue }
            matches.append((gid, old))
        }
        // Yalnızca bitmemiş bir kayda uyan varsa yeniden başlamadır: bitmiş dosyalarına yalnızca uyan bir grup, aynı Metalink'in
        // bilerek yeniden eklenmesidir ve adları eskisi gibi denetlenir ("Proj 2").
        guard matches.contains(where: { !$0.old.status.isDone }) else { return false }
        var adopted = 0
        for (gid, old) in matches {
            let id = TransferID(engine: .aria2, native: gid)
            if old.status.isDone {
                try? await client.remove(gid)
                removedTransfers.insert(id)
                continue
            }
            leftoverChecks.removeValue(forKey: old.id)?.cancel()
            metalinkLinkWaits[old.id] = nil
            let staysPaused = old.status == .paused
            var record = old
            record.id = id
            record.note = nil
            record.errorMessage = nil
            record.status = staysPaused ? .paused : .queued
            record.noteEvent(.restarted)
            records[old.id] = nil
            removedTransfers.insert(old.id)
            if selection.remove(old.id) != nil { selection.insert(id) }
            if let resumed = spaceResumedAt.removeValue(forKey: old.id) { spaceResumedAt[id] = resumed }
            rekeyHistory(from: old.id, to: id)
            rekeySchedules(from: old.id, to: id)
            insertRecord(record)
            if old.speedLimitKB != nil { try? await client.changeOptions(gid, Aria2Configuration.itemLimitOptions(kilobytes: old.speedLimitKB)) }
            if !staysPaused {
                do { try await client.unpause(gid) } catch { records[id]?.status = .paused }
            }
            adopted += 1
        }
        // Madde 520 (e): belgenin kopyası eşlenen kayıtların klasöründe (uygulamanın verdiği) aranır, aria2'nin `dir`'inde değil.
        if let folder = matches.lazy.compactMap({ $0.old.directory }).first(where: { !$0.isEmpty }) {
            trashRepeatedMetalinkDocument(parent, in: URL(fileURLWithPath: folder, isDirectory: true))
        }
        recordsDirty = true
        appLog.info(.app, "Metalink downloads aria2 made again after a restart matched their records by path: \(adopted) kept, \(matches.count - adopted) already finished")
        return true
    }

    /// Madde 498 (aria2 1.37.0 ile ölçüldü): dosyaları çıkışta duraklatılmış bir Metalink bağlantısını aria2 oturuma yalnızca
    /// bağlantı olarak yazar (`<bağlantı>`, bağlantının kendi `gid`'i, `pause=true`, `pause-metadata=true`, `dir`); yeniden
    /// başlayınca bu duraklatılmış bağlantı belgeyi henüz indirmemiştir (`files[0].path` boş). Düz bir satır olmaz: aynı
    /// bağlantıdan ve aynı klasörden gelen, aria2'de olmayan, bitmemiş Metalink kayıtları duraklatılmış kalır ("motorda yok"
    /// sayılmaz) ve bağlantıyı bekler. Sürdürülen kayıt bağlantıyı sürdürür; aria2'nin belgeden yeniden açtığı indirmeler
    /// `adoptRestartedFollowers` ile yollarıyla eşlenir (yalnızca sürdürülen kayıtlar çalışır).
    /// - Returns: Bağlantı satırları (düz satır olarak gösterilmez).
    @discardableResult
    func holdPausedMetalinkLinks(_ statuses: [JSONValue]) -> Set<TransferID> {
        let live = Set(statuses.compactMap { $0["gid"]?.string })
        // Bağlantı bitti, hata verdi ya da kalktı: bekleyen kayıt eskisi gibi denetlenir (eşlenmeyen dosyası "motorda yok" olur).
        let pending = Set(statuses.filter { ["paused", "active", "waiting"].contains($0["status"]?.string ?? "") }.compactMap { $0["gid"]?.string })
        metalinkLinkWaits = metalinkLinkWaits.filter { pending.contains($0.value) && records[$0.key] != nil }
        var held = Set<TransferID>()
        for status in statuses {
            guard let gid = status["gid"]?.string, !gid.isEmpty, status["status"]?.string == "paused",
                  records[TransferID(engine: .aria2, native: gid)] == nil,
                  status["following"]?.string?.isEmpty != false, status["followedBy"]?.array?.isEmpty != false,
                  let file = status["files"]?.array?.first, file["path"]?.string?.isEmpty != false,
                  let uri = file["uris"]?.array?.first?["uri"]?.string, !uri.isEmpty,
                  let directory = status["dir"]?.string, !directory.isEmpty else { continue }
            let folder = URL(fileURLWithPath: directory, isDirectory: true).standardizedFileURL.path
            let waiting: [TransferRecord] = records.values.filter { record in
                record.id.engine == .aria2 && record.fromMetalink == true && !live.contains(record.id.native)
                    && !removedTransfers.contains(record.id) && record.source == uri
                    && record.directory.map({ URL(fileURLWithPath: $0, isDirectory: true).standardizedFileURL.path }) == folder
                    && !record.status.isDone && record.status != .stopped && record.diskWait == nil && record.nameCheck == nil
                    && (record.status != .failed || record.note == .missingInEngine)
            }
            guard !waiting.isEmpty else { continue }
            let linkID = TransferID(engine: .aria2, native: gid)
            held.insert(linkID)
            removedTransfers.insert(linkID)
            let newlyHeld = waiting.filter { metalinkLinkWaits[$0.id] != gid }
            guard !newlyHeld.isEmpty else { continue }
            for record in newlyHeld {
                leftoverChecks.removeValue(forKey: record.id)?.cancel()
                metalinkLinkWaits[record.id] = gid
                // Kullanıcının sürdürdüğü kayıt bağlantı sürünce çalışır; öbürleri duraklatılmış kalır.
                if record.status != .queued { records[record.id]?.status = .paused }
                records[record.id]?.note = nil
                records[record.id]?.errorMessage = nil
                recordsDirty = true
            }
            appLog.info(.app, "A paused Metalink link aria2 kept in its session holds \(newlyHeld.count) record(s) until it is resumed")
        }
        return held
    }

    /// Madde 498: bağlantısını bekleyen kayıt sürdürülünce bağlantı sürdürülür; kayıt "sırada" olur ki belgeden yeniden açılan
    /// indirmesi eşlenince başlasın. - Returns: Kayıt bir bağlantı bekliyordu.
    func resumeHeldMetalinkRecord(_ id: TransferID) async throws -> Bool {
        guard let link = metalinkLinkWaits[id] else { return false }
        records[id]?.status = .queued
        records[id]?.note = nil
        recordsDirty = true
        try await aria2.client?.unpause(link)
        return true
    }

    /// Madde 498: bağlantısını bekleyen son kayıt kaldırılınca duraklatılmış Metalink bağlantısı da aria2'den kaldırılır
    /// (`forceRemove` + `removeDownloadResult`); yoksa aria2'nin oturumunda kalır ve bir sonraki açılışta düz bir satır
    /// olurdu. Dosyalara dokunulmaz: bağlantı belgeyi bu oturumda indirmemiştir; önceki belge kopyası ve kayıtların yarım
    /// dosyaları kendi kurallarıyla kalır (Kaldır verileri yerinde bırakır, Çöp Sepeti seçeneği yalnızca kaydın öğelerini taşır).
    func releaseHeldMetalinkLink(of id: TransferID) async {
        guard let link = metalinkLinkWaits.removeValue(forKey: id) else { return }
        // Aynı bağlantıyı bekleyen ve kaldırılmayan başka bir kayıt varsa bağlantı onun için kalır.
        guard !metalinkLinkWaits.contains(where: { $0.value == link && records[$0.key] != nil && !removedTransfers.contains($0.key) })
        else { return }
        metalinkLinkWaits = metalinkLinkWaits.filter { $0.value != link }
        removedTransfers.insert(TransferID(engine: .aria2, native: link))
        try? await aria2.client?.remove(link)
        appLog.info(.app, "The paused Metalink link aria2 kept in its session was removed with the last record it held")
    }

    /// Madde 498: aria2'nin yeniden indirdiği belge kopyası ("list" → "list.1", "m.meta4" → "m.1.meta4") Çöp Sepeti'ne
    /// gider; yalnızca bağlantının kendi çıktısıysa (aria2'nin verdiği yol, indirme klasörünün içinde), adı aria2'nin
    /// yeniden adlandırma biçimindeyse, ilk kopya yanında duruyorsa ve ikisi bayt bayt aynıysa. Hiçbir şey silinmez.
    func trashRepeatedMetalinkDocument(_ parent: JSONValue, in folder: URL) {
        guard let saved = parent["files"]?.array?.first?["path"]?.string, !saved.isEmpty else { return }
        let copy = URL(fileURLWithPath: saved)
        guard (try? DownloadTrash.check(copy, inside: folder)) != nil,
              let original = Self.aria2RenamedOriginals(of: copy.lastPathComponent)
                  .map({ copy.deletingLastPathComponent().appendingPathComponent($0) })
                  .first(where: { Self.isPlainFile($0) }),
              Self.isPlainFile(copy), !FileManager.default.fileExists(atPath: copy.path + ".aria2"),
              let first = try? Self.readSmallFile(original), let second = try? Self.readSmallFile(copy), first == second else { return }
        do {
            try moveToTrash(copy)
            appLog.info(.app, "The Metalink document aria2 fetched again after a restart was moved to the Trash")
        } catch {
            appLog.warning(.app, "The Metalink document aria2 fetched again after a restart could not be moved to the Trash")
        }
    }

    /// aria2'nin `auto-file-renaming` adından olası ilk adlar: "ad.N" → "ad", "ad.N.uzantı" → "ad.uzantı" (N > 0).
    nonisolated static func aria2RenamedOriginals(of name: String) -> [String] {
        let parts = name.split(separator: ".", omittingEmptySubsequences: false).map(String.init)
        func isNumber(_ text: String) -> Bool { !text.isEmpty && text.allSatisfy(\.isASCII) && text.allSatisfy(\.isNumber) && Int(text) ?? 0 > 0 }
        var originals: [String] = []
        if parts.count >= 2, isNumber(parts[parts.count - 1]), !parts[0].isEmpty { originals.append(parts.dropLast().joined(separator: ".")) }
        if parts.count >= 3, isNumber(parts[parts.count - 2]), !parts[0].isEmpty {
            originals.append((parts.dropLast(2) + [parts[parts.count - 1]]).joined(separator: "."))
        }
        return originals
    }

    /// Bağlantı değil, sıradan bir dosya.
    nonisolated static func isPlainFile(_ url: URL) -> Bool {
        var info = stat()
        return lstat(url.path, &info) == 0 && info.st_mode & S_IFMT == S_IFREG
    }
}
