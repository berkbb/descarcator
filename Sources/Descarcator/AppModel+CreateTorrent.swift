// SPDX-License-Identifier: GPL-3.0-only
import DescarcatorCore
import Foundation

/// Create Torrent kaynağının denetim sonucu (madde 90–92; metinler ana iş parçacığında yazılır).
nonisolated enum TorrentSourceVerdict: Equatable, Sendable {
    /// Kaynak bir FIFO, soket ya da aygıt dosyası.
    case special
    /// Korunan bir öğe ya da kişisel bir dosyanın ikinci adı (kaynağa göre yol) ve korunan yeri.
    case protected(item: String, original: String)
    /// Oluşturulabilir; aracın atlayacağı özel dosyaların sayısı ve (madde 449) yalnızca iCloud'da duran öğeler (gerçek
    /// yollar) ile mantıksal boyutları; (madde 360) torrente girmeyecek korunan öğeler (kaynağa göre yollar).
    case allowed(skippedSpecial: Int, dataless: [String] = [], datalessBytes: Int64 = 0, leftOut: [String] = [])
}

/// Torrent oluşturma penceresinin durumu (madde 5).
struct CreateTorrentRequest: Identifiable, Equatable {
    let id = UUID()
    /// Seçilen dosya ya da klasör.
    var source: URL?
    /// Her satıra bir izleyici adresi.
    var trackersText = ""
    var comment = ""
    var isPrivate = false
    /// KiB; nil: otomatik.
    var pieceSizeKiB: Int?
    /// Oluşturunca Transmission'a ekleyip göndermeye başla.
    var seed = false
    var isCreating = false
    /// Okunan parça / toplam parça (araç bildirdikçe).
    var progressDone = 0
    var progressTotal = 0

    init(source: URL? = nil) { self.source = source }

    var creation: TorrentCreation? {
        source.map {
            TorrentCreation(source: $0, trackers: trackersText.split(whereSeparator: \.isNewline).map(String.init), comment: comment,
                            isPrivate: isPrivate, pieceSizeKiB: pieceSizeKiB)
        }
    }

    var needsTracker: Bool { isPrivate && (creation?.cleanTrackers.isEmpty ?? true) }
    var canCreate: Bool { !isCreating && creation?.isValid == true }

    /// Kaydet panelinin önerdiği ad.
    var suggestedName: String { (source?.lastPathComponent ?? "torrent") + ".torrent" }
}

// MARK: - Torrent oluşturma (madde 5)

/// Paketteki `transmission-create` kendi kum havuzunda (`CreatorSandbox`: yalnızca seçilen öğeyi okur, yalnızca hazırlık
/// klasöründeki hedefe yazar, ağ yok) .torrent dosyasını oluşturur; uygulama izleyicileri ve yorumu ekler ve dosyayı
/// kullanıcının Kaydet panelinde seçtiği yere yazar (değiştirme onaylandıysa eski dosya Çöp Sepeti'ne gider).
/// İstenirse torrent öğenin bulunduğu klasörle Transmission'a duraklatılmış eklenir, veri doğrulanır ve ancak tamamı
/// doğrulandıysa gönderilir: oluşturmadan sonra değişen bir dosyanın üzerine eşlerden gelen parçalar hiç yazılmaz.
/// Doğrulaması eksik çıkan torrentin dosyalarını Transmission ".part" olarak yeniden adlandırır (`rename-partial-files`);
/// bu yüzden oluşturmadan önce ve eklemeden önce dosyaların boyutu ve değişiklik zamanı karşılaştırılır (`SourceSnapshot`;
/// değiştiyse torrent eklenmez), doğrulama yine de eksik çıkarsa torrent listeden kaldırılır ve adlar geri verilir.
/// Kum havuzu Transmission'ın ayarını izler (Ayarlar › Motorlar'da Transmission için kapatıldıysa araç da kum havuzsuz çalışır).
extension AppModel {
    /// Hazırlık klasörü (her oluşturmada yeni bir alt klasör; motorlar okuyamaz ve yazamaz).
    var torrentCreationDirectory: URL { supportDirectory.appendingPathComponent("torrent-creation", isDirectory: true) }

    /// transmission-create: Transmission'ın yanında (özel yol seçildiyse onun yanında), yoksa paketteki.
    var torrentCreatorTool: URL? {
        let daemon = engineInfos[.transmission]?.url ?? settings.customEnginePath(.transmission).map { URL(fileURLWithPath: $0) }
        return TorrentCreator.locate(next: daemon)
    }

    func beginCreateTorrent(source: URL? = nil) {
        if createTorrentRequest == nil { createTorrentRequest = CreateTorrentRequest(source: source) }
    }

    func updateCreateTorrent(_ change: (inout CreateTorrentRequest) -> Void) {
        guard var request = createTorrentRequest else { return }
        change(&request)
        createTorrentRequest = request
    }

    /// Pencere kapanır; süren oluşturma durdurulur (araç sonlandırılır, hiçbir dosya yazılmaz).
    func cancelCreateTorrent() {
        createTorrentTask?.cancel()
        createTorrentTask = nil
        createTorrentRequest = nil
    }

    /// Pencerenin Oluştur düğmesi: Kaydet panelinden sonra oluşturmayı başlatır.
    func startCreateTorrent(saveTo target: URL) {
        createTorrentTask?.cancel()
        createTorrentTask = Task { await createTorrent(saveTo: target) }
    }

    /// Torrenti oluşturur, `target`'a kaydeder ve istenirse göndermeye hazırlar.
    /// - Returns: Kaydedildi.
    @discardableResult
    /// - Parameter afterICloudDownload: Kaynağın iCloud'da bekleyen dosyaları indirildi (madde 449): hâlâ bekleyen varsa
    ///   bir daha sorulmaz, oluşturma yapılmaz.
    func createTorrent(saveTo target: URL, afterICloudDownload: Bool = false) async -> Bool {
        guard let request = createTorrentRequest, let creation = request.creation, creation.isValid, !request.isCreating else { return false }
        guard let tool = torrentCreatorTool else {
            alert = AlertItem(title: settings.t(.createTorrentFailedTitle), message: settings.t(.createTorrentToolMissing))
            return false
        }
        let requestID = request.id
        updateCreateTorrent {
            $0.isCreating = true
            $0.progressDone = 0
            $0.progressTotal = 0
        }
        // Kaynak denetimi (madde 90–92, 360): korunan yerler ve kişisel dosyaların ikinci adları torrente girmez: klasörde
        // dışarıda bırakılır (araç bağlantılı bir hazırlık ağacını okur) ve sonuç bunu söyler, tek dosyaysa oluşturma yapılmaz;
        // özel dosyaları araç atlar ve sonuç bunu söyler.
        let checked = await checkTorrentSource(creation.source)
        if let refusal = checked.refusal {
            if createTorrentRequest?.id == requestID { updateCreateTorrent { $0.isCreating = false } }
            alert = AlertItem(title: settings.t(.createTorrentFailedTitle), message: refusal)
            return false
        }
        // Madde 449: transmission-create bir dosyayı dışarıda bırakamaz; yalnızca iCloud'da duran dosyalar varsa önce
        // indirilmeleri sorulur (araç onları kum havuzunda okurken indirirdi), Vazgeç hiçbir şey başlatmaz.
        if !checked.dataless.isEmpty {
            if createTorrentRequest?.id == requestID { updateCreateTorrent { $0.isCreating = false } }
            if afterICloudDownload {
                alert = AlertItem(title: settings.t(.createTorrentFailedTitle), message: settings.t(.datalessStillInICloud, checked.dataless.count))
            } else {
                askAboutDatalessSource(checked.dataless, bytes: checked.datalessBytes, source: creation.source, target: target)
            }
            return false
        }
        let staging = torrentCreationDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: staging) }
        do {
            try PrivateFiles.directory(torrentCreationDirectory)
            let leftOut = checked.leftOut
            let snapshot = request.seed ? await Task.detached { SourceSnapshot.take(creation.source, leavingOut: leftOut) }.value : nil
            let sandbox = isSandboxed(.transmission) ? (profileDirectory: sandboxDirectory, home: sandboxHome) : nil
            let data = try await TorrentCreator.create(creation, tool: tool, staging: staging, name: target.lastPathComponent,
                                                       sandbox: sandbox, launcher: sandboxLauncher,
                                                       leavingOut: checked.leftOut) { [weak self] done, total in
                Task { @MainActor in
                    guard let self, self.createTorrentRequest?.id == requestID else { return }
                    self.updateCreateTorrent {
                        $0.progressDone = done
                        $0.progressTotal = total
                    }
                }
            }
            try Task.checkCancellation()
            try saveCreatedTorrent(data, to: target)
            if createTorrentRequest?.id == requestID { createTorrentRequest = nil }
            let saved = OpenSafety.visibleName(target.lastPathComponent)
            let message = if !checked.leftOut.isEmpty { settings.t(.createTorrentDoneLeftOut, saved, checked.leftOut.count) }
                else if checked.skippedSpecial > 0 { settings.t(.createTorrentDoneSkipped, saved, checked.skippedSpecial) }
                else { settings.t(.createTorrentDone, saved) }
            showToast(message, systemImage: "checkmark.circle", reveal: target)
            if request.seed { await seedCreatedTorrent(data, source: creation.source, unchangedSince: snapshot, leavingOut: leftOut) }
            return true
        } catch is CancellationError {
            return false
        } catch TorrentCreatorError.cancelled {
            return false
        } catch {
            if createTorrentRequest?.id == requestID { updateCreateTorrent { $0.isCreating = false } }
            alert = AlertItem(title: settings.t(.createTorrentFailedTitle), message: creatorError(error))
            return false
        }
    }

    /// Create Torrent kaynağı (madde 90–92). Kaynak bir FIFO, soket ya da aygıt dosyasıysa reddedilir. Klasördeki özel
    /// dosyaları transmission-create okumadan atlar (Transmission 4.1.4; ölçüldü: FIFO'lu klasör beklemeden oluştu), sayıları
    /// sonuçta söylenir. Transmission'ın kum havuzu açıkken klasörün içindeki kişisel veri yerleri ve kişisel dosyaların
    /// ikinci adları (sabit bağlantı) madde 360'tan beri dışarıda bırakılır (`leftOut`; araç bir öğeyi dışlayamadığı için
    /// `CreatorStaging` ağacını okur); tek bir dosya ya da yarıda kalan bir tarama reddedilir. Aracın zaten atladığı "." ile
    /// başlayan yollar (`.ssh`, `.zsh_history`) sayılmaz. Denetim ana iş parçacığında
    /// çalışmaz (madde 442): tek bir çok adlı dosya da korunan yerlerin taranmasını gerektirir.
    /// Madde 449: yalnızca iCloud'da duran dosyalar ve klasörler (`dataless`, gerçek yollar) ayrıca döner; araç "." ile
    /// başlayanları zaten okumaz.
    func checkTorrentSource(_ source: URL) async
        -> (refusal: String?, skippedSpecial: Int, dataless: [String], datalessBytes: Int64, leftOut: [String]) {
        let sandboxed = isSandboxed(.transmission)
        let links = personalDataLinks()
        switch await Task.detached(operation: { Self.torrentSourceVerdict(source, links: links, sandboxed: sandboxed) }).value {
        case .special:
            return (settings.t(.createTorrentSpecialSource, OpenSafety.visibleName(source.lastPathComponent)), 0, [], 0, [])
        case .protected(let item, let original):
            return (settings.t(.createTorrentProtectedItem, OpenSafety.visibleName(item), OpenSafety.visibleName(original)), 0, [], 0, [])
        case .allowed(let skippedSpecial, let dataless, let datalessBytes, let leftOut):
            return (nil, skippedSpecial, dataless, datalessBytes, leftOut)
        }
    }

    /// `checkTorrentSource`'un dosya sistemi kısmı (arka planda).
    nonisolated static func torrentSourceVerdict(_ source: URL, links: PersonalDataLinks, sandboxed: Bool) -> TorrentSourceVerdict {
        if SourceCheck.isSpecialFile(source) { return .special }
        let root = EngineSandbox.resolved(source).path
        var isFolder: ObjCBool = false
        guard FileManager.default.fileExists(atPath: source.path, isDirectory: &isFolder), isFolder.boolValue else {
            if sandboxed, let folder = links.protectedOriginal(ofPath: root) {
                return .protected(item: source.lastPathComponent, original: folder)
            }
            let size = SourceCheck.datalessSize(source)
            return .allowed(skippedSpecial: 0, dataless: size == nil ? [] : [root], datalessBytes: size ?? 0)
        }
        let check = SourceCheck.scan(source, links: links)
        let leftOut = sandboxed ? check.leftOut.filter { !SourceCheck.isHiddenFromCreator($0) } : []
        // Yarıda kalan bir taramanın bulmadığı korunan öğeler ağaca girerdi: o zaman eskisi gibi reddedilir.
        if check.isTruncated, let first = leftOut.first {
            let path = root + "/" + first
            return .protected(item: first, original: links.protectedOriginal(ofPath: path) ?? path)
        }
        let dataless = check.datalessItems.filter { !SourceCheck.isHiddenFromCreator($0) }.map { root + "/" + $0 }
        return .allowed(skippedSpecial: check.specialFiles.filter { !SourceCheck.isHiddenFromCreator($0) }.count,
                        dataless: dataless, datalessBytes: dataless.isEmpty ? 0 : check.datalessBytes, leftOut: leftOut.sorted())
    }

    private func creatorError(_ error: Error) -> String {
        switch error {
        case TorrentCreatorError.toolMissing: settings.t(.createTorrentToolMissing)
        case TorrentCreatorError.onlyProtectedItems: settings.t(.createTorrentOnlyProtected)
        case TorrentCreatorError.failed(let text): OpenSafety.visibleName(text)
        default: settings.engineError(error)
        }
    }

    /// Dosyayı yazar; aynı adlı bir dosya varsa (Kaydet paneli değiştirmeyi onayladı) önce Çöp Sepeti'ne taşınır, hiçbir
    /// dosyanın üzerine yazılmaz.
    func saveCreatedTorrent(_ data: Data, to target: URL) throws {
        if FileManager.default.fileExists(atPath: target.path) { try moveToTrash(target) }
        try data.write(to: target, options: .withoutOverwriting)
    }

    /// Oluşturulan torrenti öğenin bulunduğu klasörle duraklatılmış ekler; veri doğrulanınca gönderir.
    /// - Parameters:
    ///   - snapshot: Oluşturmadan önce alınan durum; nil: alınamadı (çok dosya), gönderilmez.
    ///   - checksChanges: false yalnızca testlerde: değişiklik denetimi atlanır (doğrulamanın eksik çıktığı durum denenir).
    ///   - leftOut: Torrente girmeyen korunan öğeler (madde 360): değişiklik denetimine girmez (madde 504).
    func seedCreatedTorrent(_ data: Data, source: URL, unchangedSince snapshot: SourceSnapshot?, checksChanges: Bool = true,
                            leavingOut leftOut: [String] = []) async {
        let item = source.standardizedFileURL
        let folder = item.deletingLastPathComponent()
        guard item.path != "/", folder.path != item.path else {
            alert = AlertItem(title: settings.t(.createTorrentSeedIncompleteTitle), message: settings.t(.createTorrentSeedNoParent))
            return
        }
        if checksChanges {
            let now = await Task.detached { SourceSnapshot.take(item, leavingOut: leftOut) }.value
            guard let snapshot, now == snapshot else {
                alert = AlertItem(title: settings.t(.createTorrentSeedIncompleteTitle), message: settings.t(.createTorrentSeedChanged))
                return
            }
        }
        // Klasör kum havuzunun dışındaysa ve Transmission meşgulse torrent eklenmez: izin sonradan gelince doğrulanmadan
        // başlayan bir torrent değişmiş dosyalara eşlerden gelen parçaları yazabilirdi.
        guard await prepareFolderAccess(folder, for: .transmission) else {
            alert = AlertItem(title: settings.t(.createTorrentSeedIncompleteTitle), message: settings.t(.createTorrentSeedBusy))
            return
        }
        do {
            guard let client = await transmission.client else { throw EngineError.notFound(.transmission) }
            let added = try await client.add(metainfo: data, directory: folder, paused: true)
            if added.isDuplicate {
                showToast(settings.t(.toastDuplicate, 1), systemImage: "doc.on.doc")
                return
            }
            let id = TransferID(engine: .transmission, native: added.hash)
            insertRecord(TransferRecord(id: id, name: added.name, status: .paused, directory: folder.path))
            saveRecords(force: true)
            try await client.verify([added.hash])
            await refresh()
            let paths = ((try? TorrentMetainfo.parse(data))?.files ?? []).map { folder.appendingPathComponent($0.path) }
            Task { await startSeedingWhenVerified(id, files: paths) }
        } catch {
            alert = AlertItem(title: settings.t(.errorAddTitle), message: settings.engineError(error))
            await refresh()
        }
    }

    /// Doğrulama bitince: verinin tamamı doğrulandıysa gönderir; değilse torrent Transmission'dan kaldırılır (veriye
    /// dokunulmaz), Transmission'ın ".part" eklediği dosyalar eski adlarına döner (o ad boşsa) ve kullanıcıya söylenir.
    func startSeedingWhenVerified(_ id: TransferID, files: [URL]) async {
        // Durumlar: 0 durdu, 1 doğrulama sırası, 2 doğrulanıyor (Transmission RPC). Doğrulama sıraya girmeden okunan bir
        // "durdu" eksik sayılmaz: tamamlanmamış görünen torrent birkaç yoklama daha beklenir.
        var sawCheck = false
        var polls = 0
        while !Task.isCancelled, !isTerminating {
            polls += 1
            guard let client = await transmission.client,
                  let torrent = try? await client.torrents(fields: ["hashString", "status", "leftUntilDone", "error"], hashes: [id.native]).first
            else { return }
            let status = torrent["status"]?.int ?? 0
            let complete = torrent["leftUntilDone"]?.int64 == 0 && (torrent["error"]?.int ?? 0) == 0
            if status == 1 || status == 2 || (status == 0 && !complete && !sawCheck && polls < 10) {
                sawCheck = sawCheck || status != 0
                try? await Task.sleep(for: .milliseconds(300))
                continue
            }
            // Bu arada kullanıcı başlattıysa ya da kaldırdıysa dokunulmaz.
            guard status == 0 else { return }
            if complete {
                try? await client.start([id.native])
            } else {
                removedTransfers.insert(id)
                try? await client.remove([id.native])
                records[id] = nil
                selection.remove(id)
                recordsDirty = true
                saveRecords(force: true)
                Self.restorePartialNames(files)
                alert = AlertItem(title: settings.t(.createTorrentSeedIncompleteTitle), message: settings.t(.createTorrentSeedIncomplete))
            }
            await refresh()
            return
        }
    }

    /// Transmission'ın eksik dosyalara eklediği ".part" geri alınır; hiçbir dosyanın üzerine yazılmaz.
    nonisolated static func restorePartialNames(_ files: [URL]) {
        let manager = FileManager.default
        for file in files {
            let partial = URL(fileURLWithPath: file.path + ".part")
            guard manager.fileExists(atPath: partial.path), !manager.fileExists(atPath: file.path) else { continue }
            try? manager.moveItem(at: partial, to: file)
        }
    }
}
