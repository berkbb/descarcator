// SPDX-License-Identifier: GPL-3.0-or-later
import DescarcatorCore
import Foundation
import Observation

/// Tarayıcıda oturum açılan bir bağlantının kurulumu (Google Drive, OneDrive, Dropbox, Box, pCloud).
///
/// rclone'un etkileşimsiz yapılandırma akışı adım adım yürütülür: `config/create` ilk soruyu döndürür, her yanıt
/// `config/update` (`continue`, `state`, `result`) ile gönderilir. "config_is_local" sorusu kendiliğinden "evet" diye
/// yanıtlanır: rclone 127.0.0.1:53682'de kendi doğrulama sunucusunu açar ve yanıtı oturum açılana kadar bekletir.
/// Tarayıcıyı rclone değil uygulama açar (`config_auth_no_browser`; adres `config/oauthstatus`'tan okunur). rclone
/// beklemeyi kendisi bitirmez: vazgeçilirse ya da `signInTimeout` dolarsa `config/oauthstop` ile durdurulur.
///
/// rclone bağlantıyı (oturum belirteciyle) ilk adımda yazar; OneDrive'ın drive türü ve drive'ı gibi sorular sonra gelir.
/// Bu yüzden yarım kalan bağlantı (vazgeçme, hata) yapılandırmadan silinir ve akış bitince bağlantı kaydedilmeden önce
/// kökü bir kez listelenerek denenir: listelenemeyen bağlantı da silinir.
@Observable
final class RemoteSetup {
    enum Phase: Equatable {
        case working
        /// Kullanıcı tarayıcıda oturum açıyor (adres henüz bilinmiyorsa nil).
        case browser(URL?)
        case question(RcloneConfigStep)
        /// rclone akışı bitti; bağlantının kökü listeleniyor.
        case verifying
        case failed(String)
        case finished
    }

    let name: String
    /// Menüde seçilen profil (SharePoint, OneDrive arka ucunu kullanır).
    let profile: ConnectionProfile
    var kind: ConnectionKind { profile.kind }
    private(set) var phase: Phase = .working
    /// Akış bitti ama rclone bir açıklama bıraktı (ör. hesapta ortak drive bulunamadı).
    private(set) var notice: String?

    /// Tarayıcıda oturum açmak için verilen en uzun süre.
    static let defaultSignInTimeout: Duration = .seconds(600)
    let signInTimeout: Duration
    var signInTimeoutMinutes: Int { max(1, Int(signInTimeout.components.seconds / 60)) }

    @ObservationIgnored var onFinish: (() async -> Void)?
    /// Bitmiş bağlantıyı dener (varsayılan: kökünü bir kez listeler). Testler gerçek hizmete gitmeden değiştirir.
    @ObservationIgnored var verify: (RemoteConnection) async throws -> Void
    @ObservationIgnored private let client: RcloneClient
    @ObservationIgnored private let settings: AppSettings
    @ObservationIgnored private let openURL: (URL) -> Void
    @ObservationIgnored private var flow: Task<Void, Never>?
    @ObservationIgnored private var created = false
    @ObservationIgnored private var cancelled = false
    @ObservationIgnored private var timedOut = false

    init(name: String, profile: ConnectionProfile, client: RcloneClient, settings: AppSettings,
         signInTimeout: Duration = RemoteSetup.defaultSignInTimeout, openURL: @escaping (URL) -> Void) {
        self.name = name
        self.signInTimeout = signInTimeout
        self.profile = profile
        self.client = client
        self.settings = settings
        self.openURL = openURL
        verify = { [client] remote in _ = try await client.list(remote, path: "") }
    }

    func start(parameters: [String: String]) {
        flow = Task { await self.begin(parameters: parameters) }
    }

    func answer(_ value: String) {
        guard case .question(let step) = phase else { return }
        phase = .working
        flow = Task { await self.reply(to: step, with: value) }
    }

    func reopenBrowser() {
        if case .browser(let url?) = phase { openURL(url) }
    }

    /// Vazgeçer: süren oturum açma durdurulur, akışın bitmesi beklenir ve yarım bağlantı silinir. rclone'un yanıtı
    /// beklenen yapılandırma adımları kesilmez (yanıt bağlantıyı silindikten sonra yeniden yazabilirdi); yalnızca
    /// salt okunur deneme listelemesi kesilir (ağ yoksa rclone yeniden denerken uzun sürebilir).
    func cancel() async {
        guard !cancelled, phase != .finished else { return }
        cancelled = true
        if phase == .verifying { flow?.cancel() }
        try? await client.stopOAuth()
        await flow?.value
        await removePartialRemote()
    }

    // MARK: - Akış

    private func begin(parameters: [String: String]) async {
        do {
            // `config/create` aynı adlı bağlantının üzerine yazar: ad rclone'un güncel listesinde denetlenir.
            if try await client.remotes().contains(where: { $0.name == name }) {
                phase = .failed(settings.t(.connectionProblemNameInUse))
                return
            }
            created = true
            await advance(try await client.beginRemoteSetup(name: name, type: kind.backend, parameters: parameters))
        } catch {
            await fail(error)
        }
    }

    private func reply(to step: RcloneConfigStep, with value: String) async {
        do {
            await advance(try await client.continueRemoteSetup(name: name, state: step.state, result: value))
        } catch {
            await fail(error)
        }
    }

    /// Bir adım sonra en çok bu kadar soru sorulmadan durum değiştirilir (rclone döngüye girerse akış hatayla biter).
    static let maxJumps = 8

    private func advance(_ step: RcloneConfigStep, jumps: Int = 0) async {
        guard !cancelled else { return }
        if step.isFinished {
            await verifyAndFinish(notice: step.error)
        } else if step.isJump {
            // rclone hatayı gösterip başka bir duruma geçiyor (ör. drive'lar listelenemedi → drive kimliği sorusu):
            // akış o durumdan sürer, hata sonraki sorunun üstünde gösterilir.
            guard jumps < Self.maxJumps else {
                await fail(RPCError.engine(step.error ?? step.state))
                return
            }
            do {
                let next = try await client.continueRemoteSetup(name: name, state: step.state, result: "")
                await advance(next.showing(step.error), jumps: jumps + 1)
            } catch {
                await fail(error)
            }
        } else if step.option == "config_is_local" {
            await signIn(step)
        } else {
            phase = .question(step)
        }
    }

    /// Bağlantı kaydedilmeden önce kökü listelenir; listelenemezse silinir ve nedeni gösterilir.
    private func verifyAndFinish(notice: String?) async {
        phase = .verifying
        do {
            try await verify(RemoteConnection(name: name, type: kind.backend))
        } catch {
            guard !cancelled else { return }
            await removePartialRemote()
            phase = .failed(settings.t(.setupVerifyFailed, settings.engineError(error)))
            return
        }
        guard !cancelled else { return }
        created = false
        self.notice = notice
        phase = .finished
        await onFinish?()
    }

    private func signIn(_ step: RcloneConfigStep) async {
        phase = .browser(nil)
        let client = self.client
        // rclone doğrulama sunucusunu yanıt beklenirken açar; adresi gelince tarayıcıda açılır.
        let poller = Task { [weak self] in
            for _ in 0..<100 {
                if Task.isCancelled { return }
                if let url = try? await client.oauthURL() {
                    self?.showBrowser(url)
                    return
                }
                try? await Task.sleep(for: .milliseconds(200))
            }
        }
        let timeout = signInTimeout
        let watchdog = Task { [weak self] in
            try? await Task.sleep(for: timeout)
            guard !Task.isCancelled else { return }
            self?.timedOut = true
            try? await client.stopOAuth()
        }
        defer {
            poller.cancel()
            watchdog.cancel()
        }
        do {
            // Yanıt, kullanıcı tarayıcıda oturum açınca (ya da oturum açma durdurulunca) döner.
            let next = try await client.continueRemoteSetup(name: name, state: step.state, result: "true",
                                                            parameters: ["config_auth_no_browser": "true"],
                                                            timeout: Double(timeout.components.seconds) + 300)
            await advance(next)
        } catch {
            await fail(error)
        }
    }

    private func showBrowser(_ url: URL) {
        guard case .browser = phase else { return }
        if cancelled {
            Task { [client] in try? await client.stopOAuth() }
            return
        }
        phase = .browser(url)
        openURL(url)
    }

    private func fail(_ error: Error) async {
        guard !cancelled else { return }
        await removePartialRemote()
        phase = .failed(timedOut ? settings.t(.setupTimedOut) : settings.engineError(error))
    }

    private func removePartialRemote() async {
        guard created else { return }
        created = false
        try? await client.deleteRemote(name)
    }

    // MARK: - Ekran dışı çizim testleri

    func showForPreview(_ phase: Phase) { self.phase = phase }
}
