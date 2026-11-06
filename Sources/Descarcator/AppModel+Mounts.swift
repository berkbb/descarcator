// SPDX-License-Identifier: GPL-3.0-only
import AppKit
import DescarcatorCore
import Foundation

/// Finder'da bir birim olarak bağlanan bağlantı (madde 44, Mountain Duck'taki gibi).
struct FinderVolume: Identifiable, Equatable {
    enum State: Equatable {
        case mounting
        case mounted
        /// Kaldırılmadan önce önbellekteki değişikliklerin yüklenmesi bekleniyor.
        case waitingForUploads
        case unmounting
        /// Bağlanamadı ya da beklenmedik biçimde durdu; açılışta yeniden bağlanacaklar listesinde kalır.
        case failed(String)
    }

    /// Bağlantının adı.
    let name: String
    var mountPoint: URL
    var state: State
    /// Önbellekte sunucuya yüklenmeyi bekleyen dosyalar.
    var pendingUploads = 0
    /// Yüklemesi en az bir kez başarısız olan dosyalar (rclone yeniden dener).
    var failingUploads = 0

    var id: String { name }
    var isMounted: Bool { state == .mounted || state == .waitingForUploads }
    var isFailed: Bool { if case .failed = state { true } else { false } }
}

// MARK: - Finder birimleri (madde 44)

extension AppModel {
    /// Varsayılan bağlama klasörü: Spotlight `.noindex` klasörlerini dizinlemez (Mountain Duck da böyle yapar); yoksa
    /// sunucudaki her dosyayı okumak için indirirdi.
    var defaultMountRoot: URL { supportDirectory.appendingPathComponent("Volumes.noindex", isDirectory: true) }
    var mountRoot: URL {
        settings.mountFolderPath.flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: $0, isDirectory: true) } ?? defaultMountRoot
    }
    /// Varsayılan önbellek: uygulama desteği altında (Caches'i sistem boşaltabilir, yüklenmemiş değişiklikler kaybolurdu).
    var defaultMountCache: URL { supportDirectory.appendingPathComponent("VolumeCache.noindex", isDirectory: true) }
    var mountCacheDirectory: URL {
        settings.mountCachePath.flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: $0, isDirectory: true) } ?? defaultMountCache
    }

    var mountOptions: MountOptions {
        MountOptions(readOnly: settings.mountReadOnly, cacheDirectory: mountCacheDirectory,
                     cacheMaxAgeDays: settings.mountCacheMaxAgeDays, cacheMaxSizeGB: settings.mountCacheMaxSizeGB,
                     browsable: mountsVisibleInFinder, writeBackSeconds: mountWriteBackSeconds,
                     blockAllDotNames: settings.mountSkipDotFiles)
    }

    func volume(_ name: String) -> FinderVolume? { volumes.first { $0.name == name } }

    func isMounted(_ name: String) -> Bool { volume(name)?.isMounted == true }

    private func updateVolume(_ name: String, _ change: (inout FinderVolume) -> Void) {
        guard let index = volumes.firstIndex(where: { $0.name == name }) else { return }
        change(&volumes[index])
    }

    /// Bağlanabilir: rclone çalışıyor ve bağlantı bağlı değil (ya da bağlanamamış).
    func canMount(_ name: String) -> Bool {
        guard engineStates[.rclone]?.isRunning == true, remotes.contains(where: { $0.name == name }) else { return false }
        return volume(name).map(\.isFailed) ?? true
    }

    /// - Parameter session: Bağlamayı isteyen tarayıcı penceresi (madde 158): hata uyarısı orada gösterilir; nil: ana pencere.
    func mount(_ name: String, in session: BrowserSession? = nil) {
        Task { await mountNow(name, in: session) }
    }

    /// Bağlantıyı Finder'da bağlar.
    /// - Parameter atLaunch: Açılışta yeniden bağlama: başarısız olursa uyarı yerine bildirim, birim listede "bağlanamadı"
    ///   olarak kalır (Yeniden Bağla ya da Açılışta Bağlama).
    @discardableResult
    func mountNow(_ name: String, atLaunch: Bool = false, in session: BrowserSession? = nil) async -> Bool {
        guard canMount(name), let executable = engineInfos[.rclone]?.url else { return isMounted(name) }
        let target: URL
        do {
            target = try await prepareMountPoint(for: name)
        } catch {
            mountFailed(name, message: settings.engineError(error), atLaunch: atLaunch, in: session)
            return false
        }
        if let index = volumes.firstIndex(where: { $0.name == name }) {
            volumes[index] = FinderVolume(name: name, mountPoint: target, state: .mounting)
        } else {
            volumes.append(FinderVolume(name: name, mountPoint: target, state: .mounting))
        }
        let service = RcloneMount(remote: name + ":", mountPoint: target)
        mountServices[name] = service
        do {
            try PrivateFiles.directory(mountCacheDirectory)
            try await service.start(executable: executable, configFile: settings.rcloneConfigURL, passwordCommand: rclonePasswordCommand,
                                    options: mountOptions, sandbox: mountSandboxSetup(), environment: mountEnvironment) { [weak self] diagnostic, unexpected in
                Task { @MainActor in self?.mountExited(name, service: service, diagnostic: diagnostic, unexpected: unexpected) }
            }
        } catch {
            if mountServices[name] === service { mountServices[name] = nil }
            MountRecovery.removeEmptyMountPoint(target)
            mountFailed(name, message: settings.engineError(error), atLaunch: atLaunch, in: session)
            // Birimler rclone'un kum havuzu ayarını izler: kum havuzu yüzünden bağlanamadıysa kullanıcıya sorulur.
            if !atLaunch, isSandboxed(.rclone), Self.isSandboxProblem(error) {
                sandboxFailures[.rclone] = settings.engineError(error)
                presentSandboxFailures()
            }
            return false
        }
        guard mountServices[name] === service else { return false }
        // Bağlantı adı kullanıcının verdiği addır: ayrıntıdadır.
        appLog.info(.volume, "Volume mounted\(atLaunch ? " at launch" : "")", detail: "name: \(name)")
        updateVolume(name) { $0.state = .mounted }
        settings.mountedVolumes[name] = service.mountPath
        notifiedUploadFailures[name] = nil
        notifyVolume(title: settings.t(.notifyMountedTitle), body: OpenSafety.visibleName(name), name: name)
        return true
    }

    private func mountFailed(_ name: String, message: String, atLaunch: Bool, in session: BrowserSession?) {
        appLog.error(.volume, "Volume could not be mounted\(atLaunch ? " at launch" : "")", detail: "name: \(name)\n\(message)")
        if atLaunch {
            if volume(name) == nil { volumes.append(FinderVolume(name: name, mountPoint: mountRoot, state: .failed(message))) }
            updateVolume(name) { $0.state = .failed(message) }
            notifyVolume(title: settings.t(.mountFailedTitle, OpenSafety.visibleName(name)), body: message, name: name)
        } else {
            volumes.removeAll { $0.name == name && !$0.isMounted }
            showAlert(AlertItem(title: settings.t(.mountFailedTitle, OpenSafety.visibleName(name)), message: message), in: session ?? mainBrowser)
        }
    }

    /// Bağlama klasörü: `<kök>/<bağlantı adı>` (Finder birimi bu adla gösterir). Klasöre dokunmadan önce bağlama tablosuna
    /// bakılır: orada Descarcator'ın ölü bir bağlaması varsa önce zorla kaldırılır (yoksa `mkdir` askıda kalırdı); dolu
    /// bir klasör kullanılmaz (rclone boş olmayan klasöre bağlamaz, kullanıcının dosyalarına dokunulmaz), yeni bir ad seçilir.
    private func prepareMountPoint(for name: String) async throws -> URL {
        let root = mountRoot
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        var target = root.appendingPathComponent(UniqueName.sanitized(name), isDirectory: true)
        let entries = MountTable.entries()
        if let existing = MountTable.entry(at: MountPaths.canonical(target), in: entries) {
            if !MountTable.ours(in: [existing], roots: [MountPaths.canonicalRoot(root)], points: []).isEmpty {
                await MountRecovery.forceUnmount(existing.path)
            }
            if MountTable.entry(at: existing.path) != nil {
                target = UniqueName.available(for: UniqueName.sanitized(name), in: root, excluding: Set(entries.map { URL(fileURLWithPath: $0.path).lastPathComponent }))
            }
        }
        var isDirectory: ObjCBool = false
        if FileManager.default.fileExists(atPath: target.path, isDirectory: &isDirectory) {
            // `readdir` ile (madde 85): FileManager "._" ile başlayan dosyaları göstermez, dolu klasör boş sanılıp üzerine
            // bağlanırdı (içindekiler birim kalkana kadar görünmezdi).
            let contents = DirectoryEntries.names(atPath: target.path) ?? ["?"]
            if !isDirectory.boolValue || !contents.isEmpty {
                target = UniqueName.available(for: UniqueName.sanitized(name), in: root)
            }
        }
        try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
        return target
    }

    /// Birimin süreci bitti. Beklenmiyorsa: bağlama hâlâ tablodaysa rclone öldü ve birim ölü kaldı (Finder askıda kalır):
    /// zorla kaldırılır ve kullanıcıya söylenir. Bağlama yoksa birim Finder'dan çıkarıldı.
    func mountExited(_ name: String, service: RcloneMount, diagnostic: String, unexpected: Bool) {
        guard unexpected, !isTerminating, mountServices[name] === service, let volume = volume(name) else { return }
        mountServices[name] = nil
        let pending = volume.pendingUploads
        Task {
            let path = service.mountPath
            let stale = MountTable.entry(at: path) != nil
            appLog.log(stale ? .error : .info, .volume,
                       stale ? "Volume process exited unexpectedly; the dead mount is force-unmounted" : "Volume was ejected outside the app",
                       detail: "name: \(name)\npending uploads: \(pending)\n\(diagnostic)")
            if stale { await MountRecovery.forceUnmount(path) }
            MountRecovery.removeEmptyMountPoint(volume.mountPoint)
            if stale {
                updateVolume(name) { $0.state = .failed(settings.t(.volumeStopped)) }
                let detail = diagnostic.isEmpty ? "" : "\n" + OpenSafety.visibleName(diagnostic)
                let message = settings.t(.volumeStoppedMessage) + detail
                alert = AlertItem(title: settings.t(.volumeStoppedTitle, OpenSafety.visibleName(name)), message: message)
                notifyVolume(title: settings.t(.volumeStoppedTitle, OpenSafety.visibleName(name)), body: settings.t(.volumeStoppedMessage), name: name)
            } else {
                volumeRemoved(name, pending: pending)
            }
        }
    }

    /// Birim kalktı (kullanıcı kaldırdı ya da Finder'dan çıkardı): listeden ve açılışta bağlanacaklardan çıkar.
    private func volumeRemoved(_ name: String, pending: Int) {
        if let volume = volume(name) { MountRecovery.removeEmptyMountPoint(volume.mountPoint) }
        volumes.removeAll { $0.name == name }
        mountServices[name] = nil
        notifiedUploadFailures[name] = nil
        settings.mountedVolumes[name] = nil
        let body = pending > 0 ? settings.t(.notifyEjectedPending, OpenSafety.visibleName(name), pending) : OpenSafety.visibleName(name)
        notifyVolume(title: settings.t(.notifyUnmountedTitle), body: body, name: name)
    }

    /// Yenilemede: bekleyen ve başarısız yüklemeler (`vfs/queue`), dışarıdan kaldırılan birimler.
    func refreshVolumes() async {
        for volume in volumes where volume.isMounted {
            guard let service = mountServices[volume.name] else { continue }
            if MountTable.entry(at: service.mountPath) == nil {
                // Birim Finder'dan çıkarıldı ya da çekirdek ayırdı ama süreç sürüyor: süreç durdurulur.
                guard mountServices[volume.name] === service else { continue }
                await service.stopProcess()
                volumeRemoved(volume.name, pending: volume.pendingUploads)
                continue
            }
            // Yüklenmeyecek adlar (`._`, `.DS_Store`, `~$`…; ayar açıksa "." ile başlayan her ad) kuyrukta alıkonur ve
            // sayılmaz.
            await service.setBlocksAllDotNames(settings.mountSkipDotFiles)
            guard let queue = try? await service.uploads() else { continue }
            // Yalnızca art arda başarısız olan yüklemeler: süren ilk deneme (rclone'da `tries` 1) ve kaydedilirken
            // iptal edilip yeniden sıraya konan yükleme hata değildir (reflexion 30).
            let failing = Set(failingUploads(in: queue, writeBack: await service.writeBack).map(\.name))
            updateVolume(volume.name) {
                $0.pendingUploads = queue.count
                $0.failingUploads = failing.count
            }
            let known = notifiedUploadFailures[volume.name] ?? []
            let fresh = failing.subtracting(known).sorted()
            notifiedUploadFailures[volume.name] = failing
            if let first = fresh.first {
                let reason = await service.uploadError(for: first).map { "\n" + OpenSafety.visibleName($0) } ?? ""
                notifyVolume(title: settings.t(.notifyUploadFailedTitle, OpenSafety.visibleName(volume.name)),
                             body: settings.t(.notifyUploadFailedBody, OpenSafety.visibleName(first)) + reason, name: volume.name)
            }
        }
    }

    /// Kullanıcıya söylenecek yüklemeler: art arda başarısız olanlar (`VFSQueueItem.isFailing`), ada göre. AppleDouble
    /// ("._") ve diğer alıkonan adlar kuyruktan önce çıkarılır (`RcloneMount.uploads`): hata hep kullanıcının dosyasını
    /// adlandırır.
    func failingUploads(in queue: [VFSQueueItem], writeBack: Double) -> [VFSQueueItem] {
        queue.filter { $0.isFailing(writeBack: writeBack) }.sorted { $0.name < $1.name }
    }

    /// Bağlı birimlerde yüklenmeyi bekleyen dosyalar (taze sorgu). - Parameter flush: Bekleyenler hemen yüklemeye
    /// alınır (kapatılan dosyanın yazma gecikmesi beklenmez). Yüklenmeyecek adlar sayılmaz ve alıkonmuş kalır.
    func pendingMountUploads(flush: Bool = false, only name: String? = nil) async -> Int {
        var total = 0
        var problem: String?
        for volume in volumes where volume.isMounted && (name == nil || volume.name == name) {
            guard let service = mountServices[volume.name], let client = await service.client,
                  let queue = try? await service.uploads() else { continue }
            // Yalnızca yüklenecekler öne alınır: alıkonan adlar alıkonmuş kalır.
            if flush { await client.uploadNow(queue) }
            total += queue.count
            updateVolume(volume.name) { $0.pendingUploads = queue.count }
            if let failing = failingUploads(in: queue, writeBack: await service.writeBack).first {
                let reason = await service.uploadError(for: failing.name).map { "\n" + OpenSafety.visibleName($0) } ?? ""
                problem = settings.t(.notifyUploadFailedBody, OpenSafety.visibleName(failing.name)) + reason
            }
        }
        if name == nil {
            quitPendingUploads = total
            quitUploadProblem = problem
        }
        return total
    }

    var hasMountedVolumes: Bool { volumes.contains(where: \.isMounted) }

    /// Bekleyen yüklemeler bitene kadar bekler (bekleyenler hemen yüklemeye alınır). - Returns: Hepsi yüklendi mi.
    func waitForMountUploads(only name: String? = nil, timeout: TimeInterval) async -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if await pendingMountUploads(flush: true, only: name) == 0 { return true }
            try? await Task.sleep(for: .milliseconds(400))
        }
        return await pendingMountUploads(only: name) == 0
    }

    /// Kaldırmayı ister: yüklenmeyi bekleyen dosya varsa sorulur (yüklemeler bitince ya da şimdi), kullanımdaki birim
    /// zorla kaldırılmadan önce sorulur. Bağlanamamış birim için "Açılışta Bağlama": listeden çıkarılır.
    /// - Parameter session: İsteyen tarayıcı penceresi (madde 158): sorular ve hatalar orada gösterilir; nil: ana pencere.
    func requestUnmount(_ name: String, in session: BrowserSession? = nil) {
        guard let volume = volume(name) else { return }
        if volume.isFailed {
            volumes.removeAll { $0.name == name }
            settings.mountedVolumes[name] = nil
            return
        }
        guard volume.state == .mounted || volume.state == .waitingForUploads else { return }
        Task { await unmountOrAsk(name, in: session) }
    }

    /// Kaldırmanın beklenen kısmı: yüklenmeyi bekleyen dosya varsa sorar, yoksa kaldırır (Bağlamayı Kaldır kestirmesi,
    /// madde 98, bunu bekler).
    func unmountOrAsk(_ name: String, in session: BrowserSession? = nil) async {
        let pending = await pendingMountUploads(only: name)
        if pending > 0 { askBeforeUnmounting(name, pending: pending, in: session) } else { await unmount(name, force: false, in: session) }
    }

    private func askBeforeUnmounting(_ name: String, pending: Int, in session: BrowserSession?) {
        showAlert(AlertItem(
            title: settings.t(.unmountPendingTitle, pending), message: settings.t(.unmountPendingMessage, OpenSafety.visibleName(name)),
            actionTitle: settings.t(.unmountWaitButton), action: { [weak self] in Task { await self?.unmountWhenUploaded(name) } },
            secondaryTitle: settings.t(.unmountNowButton),
            secondaryAction: { [weak self] in Task { await self?.unmount(name, force: false, in: session) } }), in: session ?? mainBrowser)
    }

    /// Yüklemeler bitince kaldırır (birim satırında bekleyen sayı görünür; menüden "Şimdi Kaldır" seçilebilir).
    func unmountWhenUploaded(_ name: String) async {
        guard isMounted(name) else { return }
        updateVolume(name) { $0.state = .waitingForUploads }
        while volume(name)?.state == .waitingForUploads {
            if await pendingMountUploads(flush: true, only: name) == 0 { break }
            try? await Task.sleep(for: .milliseconds(500))
        }
        guard volume(name)?.state == .waitingForUploads else { return }
        await unmount(name, force: false)
    }

    /// Birimi kaldırır. Kullanımdaysa (açık dosyalar) ve `force` değilse sorulur (isteyen tarayıcı penceresinde, madde 158).
    func unmount(_ name: String, force: Bool, in session: BrowserSession? = nil) async {
        guard let service = mountServices[name] else {
            if volume(name) != nil { volumeRemoved(name, pending: 0) }
            return
        }
        let previous = volume(name)?.state ?? .mounted
        let pending = volume(name)?.pendingUploads ?? 0
        updateVolume(name) { $0.state = .unmounting }
        let result = await service.unmount(force: force)
        appLog.log(result == .unmounted ? .info : .warning, .volume, "Volume unmount\(force ? " (forced)" : ""): \(result.logName)",
                   detail: "name: \(name)")
        switch result {
        case .unmounted:
            if mountServices[name] === service { volumeRemoved(name, pending: pending) }
        case .busy:
            updateVolume(name) { $0.state = previous == .waitingForUploads ? .mounted : previous }
            showAlert(AlertItem(
                title: settings.t(.unmountBusyTitle, OpenSafety.visibleName(name)), message: settings.t(.unmountBusyMessage),
                actionTitle: settings.t(.unmountForceButton), action: { [weak self] in Task { await self?.unmount(name, force: true, in: session) } },
                isDestructive: true), in: session ?? mainBrowser)
        case .failed(let message):
            updateVolume(name) { $0.state = .mounted }
            showAlert(AlertItem(title: settings.t(.unmountFailedTitle, OpenSafety.visibleName(name)), message: OpenSafety.visibleName(message)),
                      in: session ?? mainBrowser)
        }
    }

    /// Çıkarken: tüm birimler kaldırılır (kullanımda olanlar da; rclone SIGTERM'de kendisi ayırır). Açılışta yeniden
    /// bağlanmaları için liste korunur.
    func unmountAllVolumesForQuit() async {
        let services = mountServices
        mountServices = [:]
        await withTaskGroup(of: Void.self) { group in
            for service in services.values {
                group.addTask { _ = await service.unmount(force: true) }
            }
        }
        for volume in volumes { MountRecovery.removeEmptyMountPoint(volume.mountPoint) }
        volumes = []
    }

    /// Önceki oturumdan kalan ölü birimler (rclone'u ölmüş NFS bağlamaları) zorla kaldırılır; yalnızca Descarcator'ın
    /// bağlama klasörlerindeki ve kayıtlı bağlama noktalarındaki rclone NFS bağlamaları. Çalışan birimlere dokunulmaz.
    /// - Returns: Kullanıcıya söylenecek açıklama (kaldırılan ya da kaldırılamayan birim yoksa nil).
    func recoverStaleMounts() async -> String? {
        let roots = Array(Set([defaultMountRoot, mountRoot]))
        let live = Set(mountServices.values.map(\.mountPath))
        let result = await MountRecovery.recoverStale(roots: roots, points: Array(settings.mountedVolumes.values), keeping: live)
        for path in result.recovered { MountRecovery.removeEmptyMountPoint(URL(fileURLWithPath: path, isDirectory: true)) }
        guard !result.recovered.isEmpty || !result.failed.isEmpty else { return nil }
        let names = { (paths: [String]) in paths.map { OpenSafety.visibleName(URL(fileURLWithPath: $0).lastPathComponent) }.joined(separator: ", ") }
        var message = result.recovered.isEmpty ? "" : settings.t(.staleRecoveredMessage, names(result.recovered))
        if !result.failed.isEmpty { message += (message.isEmpty ? "" : "\n\n") + settings.t(.staleFailedMessage, names(result.failed)) }
        return message
    }

    /// Ölü birimlerin kaldırıldığını söyler: uyarı yeri boşsa uyarıyla, değilse (ör. şifreleme önerisi) kısa notla.
    func reportStaleMounts(_ message: String?) {
        guard let message else { return }
        if alert == nil {
            alert = AlertItem(title: settings.t(.staleRecoveredTitle), message: message)
        } else {
            showToast(settings.t(.staleRecoveredTitle), systemImage: "externaldrive.badge.exclamationmark")
        }
    }

    /// Açılışta, çıkarken bağlı olan birimler yeniden bağlanır (madde 45). Silinen bağlantılar listeden çıkar.
    func remountVolumes() async {
        guard settings.remountAtLaunch, engineStates[.rclone]?.isRunning == true else { return }
        let names = settings.mountedVolumes.keys.sorted()
        for name in names where !remotes.contains(where: { $0.name == name }) { settings.mountedVolumes[name] = nil }
        await withTaskGroup(of: Void.self) { group in
            for name in names where remotes.contains(where: { $0.name == name }) {
                group.addTask { await self.mountNow(name, atLaunch: true) }
            }
        }
    }

    /// Birimi Finder'da açar.
    func showVolume(_ name: String) {
        guard let volume = volume(name), volume.isMounted else { return }
        NSWorkspace.shared.open(volume.mountPoint)
    }

    /// "." ile başlayan adları engelleme ayarı bağlı birimlere hemen uygulanır (Ayarlar › Birimler'deki anahtar
    /// değişince; yenileme de her seferinde uygular). Beklemeden uygulanmazsa yenilemeye kadar yazılan bir ".env"
    /// kısa yazma gecikmesinde yüklenebilirdi.
    func applyVolumeUploadFilter() async {
        for service in mountServices.values { await service.setBlocksAllDotNames(settings.mountSkipDotFiles) }
    }

    /// Önizleme ve düzen testleri için birimler (süreç yok).
    func volumesForPreview(_ list: [FinderVolume]) { volumes = list }
}
