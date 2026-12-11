// SPDX-License-Identifier: GPL-3.0-only
import DescarcatorCore
import SwiftUI
import UniformTypeIdentifiers

struct ContentView: View {
    @Environment(AppModel.self) private var model
    @Environment(AppSettings.self) private var settings
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var labelName = ""

    var body: some View {
        @Bindable var model = model
        // Madde 530: karşılama ekranı gövde başına bir kez, listeyi süzmeden belirlenir (karşılama ekranı ve geçişin değeri
        // aynı sonucu kullanır).
        let welcome = model.showsWelcome
        NavigationSplitView {
            SidebarView()
                .navigationSplitViewColumnWidth(min: MainWindowLayout.sidebar.min, ideal: MainWindowLayout.sidebar.ideal,
                                                max: MainWindowLayout.sidebar.max)
        } detail: {
            ZStack {
                switch model.sidebarSelection {
                case .remote:
                    RemoteBrowserView(session: model.mainBrowser)
                case .label:
                    TransferListView()
                case .filter, .home:
                    // Karşılama ekranı ana sayfada her zaman, süzgeçlerde yalnızca "Tümü"nde (aktarım yokken): başka bir
                    // süzgeç seçilince onun boş hâli gösterilir.
                    if welcome {
                        WelcomeView()
                            .transition(.opacity)
                    } else {
                        TransferListView()
                            .transition(.opacity)
                    }
                }
            }
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.3), value: welcome)
            // Yeni Descarcator ya da motor sürümü (açılıştaki sessiz denetim; Arhivar ve Curatare'deki bant).
            .safeAreaInset(edge: .top, spacing: 0) { UpdateBanner(model: model, settings: settings) }
            // Bildirimlere izin yokken ve bildirime bağlı bir ayar açıkken (madde 450).
            .safeAreaInset(edge: .top, spacing: 0) { NotificationPermissionBanner(model: model, settings: settings) }
            // Aktarımlar bitince Mac'i uyut (madde 101): seçim ve geri sayım.
            .safeAreaInset(edge: .top, spacing: 0) { SleepWhenDoneBanner(model: model, settings: settings) }
            // Kuyruk bekletiliyor (madde 105) ve zamanlanmış duraklatma (madde 106).
            .safeAreaInset(edge: .top, spacing: 0) { QueueControlBanner(model: model, settings: settings) }
            .safeAreaInset(edge: .bottom, spacing: 0) { StatusBar() }
            // İçerik AppKit'e kendi en küçük genişliğini değil `MainWindowLayout.contentMinWidth`'i bildirir: pencerenin
            // en küçük genişliği ve sütun üst sınırları içeriğe her zaman yer bırakır.
            .frame(minWidth: MainWindowLayout.contentMinWidth, maxWidth: .infinity)
            // Ayrıntılar: aktarım listesinde seçili aktarımın, uzak tarayıcıda seçili öğenin bilgisi (madde 30). Sütun
            // sınırları ikisinde de aynıdır (`MainWindowLayout`).
            .inspector(isPresented: Binding(get: { model.isInspectorVisible }, set: { model.isInspectorVisible = $0 })) {
                Group {
                    if model.isBrowsingRemote {
                        RemoteInfoView(session: model.mainBrowser)
                    } else {
                        TransferDetailView()
                    }
                }
                .inspectorColumnWidth(min: MainWindowLayout.inspector.min, ideal: MainWindowLayout.inspector.ideal,
                                      max: MainWindowLayout.inspector.max)
            }
        }
        // Parça çubukları ve Ayrıntılar yalnızca pencere görünürken okunur (madde 459).
        .background(WindowVisibilityReader { model.isMainWindowVisible = $0 })
        .navigationTitle(settings.t(.appName))
        .navigationSubtitle(subtitle)
        .toolbar { toolbarContent }
        // Arama alanı gösterilen görünüme yazar (madde 29): tarayıcıda geçerli klasörü süzer, aktarım listesinde aktarımları.
        .searchable(text: searchBinding, placement: .toolbar,
                    prompt: Text(settings.t(model.isBrowsingRemote ? .searchPromptBrowser : .searchPrompt)))
        .dropDestination(for: URL.self) { urls, _ in
            if case .remote = model.sidebarSelection {
                // Madde 128: ayar açıksa önce sorulur.
                model.uploadDropped(urls)
            } else {
                model.handleDrop(urls)
            }
            return !urls.isEmpty
        } isTargeted: { model.isDropTargeted = $0 }
        // ⌘V (madde 122): sunucu açıkken Finder'da kopyalanan öğeler yüklenir; öbür durumlarda Bağlantı Ekle. Metin alanları
        // yapıştırmayı kendileri alır.
        .onPasteCommand(of: [.fileURL, .url, .plainText]) { providers in
            Task { @MainActor in
                if model.isBrowsingRemote, model.pasteUpload(await PasteReader.fileURLs(from: providers)) { return }
                let text = await PasteReader.text(from: providers)
                if !text.isEmpty { model.beginAddLinks(text) }
            }
        }
        .overlay(alignment: .bottom) {
            // Yedeklere Göz At açıkken balon sayfadadır (madde 501).
            if let toast = model.toast, model.syncBackupsRequest == nil {
                ToastView(toast: toast, undo: toast.putBack.isEmpty ? nil : { model.undoTrash(toast) })
                    .padding(.bottom, 44)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(.spring(duration: 0.35), value: model.toast)
        .sheet(item: $model.addLinksRequest) { AddLinksSheet(request: $0) }
        // "Descarcator ile Yükle" (madde 97): Finder hizmetinin ve hedefi belirsiz kestirmenin öğeleri.
        .sheet(item: $model.uploadTargetRequest) { UploadTargetSheet(request: $0) }
        .sheet(item: $model.addTorrentRequest) { _ in AddTorrentSheet() }
        .sheet(item: $model.createTorrentRequest) { _ in CreateTorrentSheet() }
        .sheet(item: $model.pauseLaterRequest) { PauseLaterSheet(request: $0) }
        .sheet(item: $model.itemLimitRequest) { ItemLimitSheet(request: $0) }
        .sheet(item: $model.fileChecksumRequest) { FileChecksumSheet(request: $0) }
        .sheet(item: $model.newConnectionRequest) { NewConnectionSheet(request: $0) }
        .sheet(item: Binding(get: { model.syncPairRequest }, set: { if $0 == nil { model.closeSyncPairSheet() } })) { _ in SyncPairSheet() }
        .sheet(item: Binding(get: { model.syncBackupsRequest }, set: { if $0 == nil { model.closeSyncBackups() } })) { SyncBackupsSheet(request: $0) }
        // Yeni etiket (madde 21): ad yazılır, seçili aktarımlara eklenir.
        .alert(settings.t(.labelNewTitle), isPresented: Binding(get: { model.labelPrompt != nil },
                                                                 set: { if !$0 { model.labelPrompt = nil } })) {
            LabelPromptFields(name: $labelName, settings: settings)
            Button(settings.t(.labelCreate)) {
                if let prompt = model.labelPrompt { model.createLabel(labelName, for: prompt.ids) }
                labelName = ""
            }
            .disabled(!TransferLabels.isValid(labelName))
            Button(settings.t(.buttonCancel), role: .cancel) { labelName = "" }
        } message: {
            Text(LabelPromptFields.problem(labelName, settings: settings) ?? settings.t(.labelNewMessage))
        }
        .onChange(of: model.sidebarSelection) { _, selection in
            if case .remote(let name) = selection { model.selectRemote(name) }
            model.sidebarSelectionChanged()
        }
        // Tek paylaşılan Hızlı Bakış paneli (madde 89): liste ile tarayıcı arasında geçmek onu değiştirmez.
        .modifier(QuickLookPanelHost(model: model))
        .alertItem($model.alert, settings: settings)
    }

    /// Aramanın yazıldığı yer: tarayıcı gösterilirken klasörün araması, yoksa aktarım listesininki (ikisi ayrı tutulur).
    private var searchBinding: Binding<String> {
        Binding(get: { model.isBrowsingRemote ? model.mainBrowser.query : model.searchText },
                set: { text in
                    if model.isBrowsingRemote { model.setBrowserQuery(text) } else { model.searchText = text }
                })
    }

    private var subtitle: String {
        if case .remote(let name) = model.sidebarSelection { return OpenSafety.visibleName(name) }
        let active = model.activeCount
        return active > 0 ? settings.t(.subtitleActive, active) : ""
    }

    @ToolbarContentBuilder
    private var toolbarContent: some ToolbarContent {
        let selected = model.selectedTransfers
        ToolbarItemGroup(placement: .primaryAction) {
            Button {
                model.beginAddLinks()
            } label: {
                Label(settings.t(.toolbarAddLinks), systemImage: "link.badge.plus")
            }
            .help(settings.t(.menuAddLinks))
            .accessibilityIdentifier("descarcator.toolbar.addLinks")

            Button {
                TorrentPanels.chooseTorrents(model: model, settings: settings)
            } label: {
                Label(settings.t(.toolbarOpenTorrent), systemImage: "doc.badge.plus")
            }
            .help(settings.t(.menuOpenTorrent))

            Button {
                model.beginNewConnection()
            } label: {
                Label(settings.t(.toolbarNewConnection), systemImage: "server.rack")
            }
            .help(settings.t(.menuNewConnection))
        }

        ToolbarSpacer(.fixed, placement: .primaryAction)

        ToolbarItemGroup(placement: .primaryAction) {
            Button {
                model.resume(model.selection)
            } label: {
                Label(settings.t(.toolbarResume), systemImage: "play.fill")
            }
            .help(settings.t(.menuResume))
            .disabled(!selected.contains(where: AppModel.canResume))

            Button {
                model.pause(model.selection)
            } label: {
                Label(settings.t(.toolbarPause), systemImage: "pause.fill")
            }
            .help(settings.t(.menuPause))
            .disabled(!selected.contains(where: AppModel.canPause))

            Menu {
                Button(settings.t(.menuRemove), systemImage: "minus.circle") { model.requestRemove(model.selection, trashData: false) }
                    .disabled(selected.isEmpty)
                Button(settings.t(.menuRemoveAndTrash), systemImage: "trash", role: .destructive) {
                    model.requestRemove(model.selection, trashData: true)
                }
                .disabled(!selected.contains { $0.direction == .download })
                Divider()
                Button(settings.t(.menuRemoveCompleted), systemImage: "checkmark.circle") { model.removeCompleted() }
                    .disabled(!model.transfers.contains { $0.status == .completed })
                ClearListButton(model: model, settings: settings)
            } label: {
                Label(settings.t(.toolbarRemove), systemImage: "trash")
            }
            .help(settings.t(.toolbarRemove))
            .accessibilityIdentifier("descarcator.toolbar.remove")
        }

        ToolbarSpacer(.fixed, placement: .primaryAction)

        ToolbarItemGroup(placement: .primaryAction) {
            // Alternatif hız sınırları (madde 14; Transmission'daki kaplumbağa): üç motora birden.
            Toggle(isOn: Binding(get: { settings.altSpeedEnabled }, set: { model.setAlternativeSpeed($0) })) {
                Label(settings.t(.toolbarAltSpeed), systemImage: settings.altSpeedEnabled ? "tortoise.fill" : "tortoise")
            }
            .help(settings.t(.menuAltSpeed))
            .accessibilityIdentifier("descarcator.toolbar.altSpeed")

            // Kuyruğu beklet (madde 105): sıradakiler başlamaz, sürenler sürer.
            Toggle(isOn: Binding(get: { settings.queueHeld }, set: { model.setQueueHeld($0) })) {
                Label(settings.t(.menuHoldQueue), systemImage: settings.queueHeld ? "pause.circle.fill" : "pause.circle")
            }
            .help(settings.t(.menuHoldQueue))
            .accessibilityIdentifier("descarcator.toolbar.holdQueue")

            Button {
                model.toggleInspector()
            } label: {
                Label(settings.t(.toolbarInspector), systemImage: "sidebar.trailing")
            }
            .help(settings.t(.menuInspector))
        }
    }
}

/// Ana pencerenin ve sütunlarının genişlik sınırları (tek kaynak: pencere sahnesi, `ContentView` ve düzen testleri).
///
/// macOS 26'da ayrıntı sütunu kenar çubuğunun, içerik de ayrıntılar (denetçi) sütununun altına uzanır; ayrıntılar
/// açıkken SwiftUI ayrıntı sütunu için AppKit'ten 2 × kenar çubuğu + içerik + ayrıntılar genişliğini ister: kenar
/// çubuğu iki kez sayılır (içeriğin güvenli alanında ve sütunun kendi güvenli alanında), ayrıntıların en küçüğü değil o
/// anki genişliği eklenir. Ölçüm: 2 × 230 + 182,5 + 320 = 962,5 nk (sütunlar en genişken 1282,5); pencerenin en küçüğü
/// 860 nk kaldığı için dar pencere, dar bir kayıtlı çerçeve ya da genişletilen bir sütun AppKit'i "more Update
/// Constraints in Window passes than there are views" istisnasına sokuyordu.
///
/// Çözüm: içerik AppKit'e `contentMinWidth` bildirir ve sütun üst sınırları `widestColumnsRequirement`'ı `minWidth`'in
/// altında tutar; böylece kısıtlar her pencere genişliğinde (durum geri yüklemesi ve `setFrame` en küçük boyutu
/// uygulamasa da) karşılanır. İçeriğe en dar hâlde `narrowestContentWidth` (290 nk) kalır; içeriğin kendi en küçüğü
/// ~185 nk (karşılama ekranı). `contentMinWidth` 0 olamaz: ~20 noktanın altında, pencere tek seferde birkaç yüz nokta
/// daralınca listenin tablosu eski genişliğinde kalıyordu (satırlar ayrıntıların altına taşıyordu); 40 nk listenin
/// kendi en küçük genişliğidir.
enum MainWindowLayout {
    static let minWidth: CGFloat = 860
    static let minHeight: CGFloat = 520
    static let sidebar: (min: CGFloat, ideal: CGFloat, max: CGFloat) = (200, 230, 240)
    static let inspector: (min: CGFloat, ideal: CGFloat, max: CGFloat) = (270, 320, 330)
    static let contentMinWidth: CGFloat = 40

    /// Ayrıntılar açık ve sütunlar en genişken AppKit'in istediği genişlik (2 × 240 + 40 + 330 = 850 ≤ `minWidth`).
    static var widestColumnsRequirement: CGFloat { 2 * sidebar.max + contentMinWidth + inspector.max }
    /// Sütunlar en genişken en dar pencerede içeriğe kalan alan (860 − 240 − 330 = 290 nk).
    static var narrowestContentWidth: CGFloat { minWidth - sidebar.max - inspector.max }
}

/// Pencerenin altındaki şerit: toplam indirme ve gönderme hızı (Transmission'daki gibi). Her şey geniş aralıklarla ve motor
/// adlarıyla sığıyorsa öyle çizilir; sığmıyorsa sıkı aralıklarla ve yalnızca motorların durum noktalarıyla (adları ve
/// durumları ipucunda ve erişilebilirlik adındadır). Hızlar her iki düzende önce yer alır (`layoutPriority(1)`), en dar içerik
/// genişliğinde (290 nk) rozetle de kısalmaz (madde 65). Tek satırdır, `fixedSize` yoktur; `ViewThatFits` yalnızca yatay ölçer.
struct StatusBar: View {
    @Environment(AppModel.self) private var model
    @Environment(AppSettings.self) private var settings

    var body: some View {
        ViewThatFits(in: .horizontal) {
            bar(compact: false)
            bar(compact: true)
        }
        .font(.caption.monospacedDigit())
        .foregroundStyle(.secondary)
        .labelStyle(.titleAndIcon)
        .lineLimit(1)
        .padding(.vertical, 6)
        .background(.bar)
    }

    /// Sıkı düzen: aralıklar 6 nk (hızların arası 8), kenarlar 10 nk, motorlar yalnızca nokta. 290 nk'de en uzun (Türkçe)
    /// hızlar, yavaş mod kaplumbağası ve iki simgeli uyku rozetiyle de sığar (`PowerLayoutTests`).
    private func bar(compact: Bool) -> some View {
        HStack(spacing: compact ? 6 : 14) {
            HStack(spacing: compact ? 8 : 14) {
                Label(settings.speed(model.totalDownloadSpeed), systemImage: "arrow.down")
                    .help(settings.t(.statusBarDownload))
                Label(settings.speed(model.totalUploadSpeed), systemImage: "arrow.up")
                    .help(settings.t(.statusBarUpload))
            }
            .layoutPriority(1)
            if settings.altSpeedEnabled {
                let limits = settings.alternativeLimits
                let detail = settings.t(.statusAltSpeedOn, settings.speed(limits.download), settings.speed(limits.upload))
                Image(systemName: "tortoise.fill")
                    .help(detail)
                    .accessibilityLabel(detail)
            }
            // Uyku engeli tutulurken (doğrulandı mı) ve güç uyarısı (Copiator'dan).
            // Pil beklemesi (madde 445) rozette güç uyarısının yerini alır; rozet yokken tek başına gösterilir.
            if let status = model.sleepStatus {
                SleepStatusBadge(status: status, advice: model.powerAdvice, snapshot: model.powerSnapshot, settings: settings,
                                 batteryHold: model.batteryHold)
            } else if model.batteryHold {
                BatteryHoldIcon(settings: settings)
            }
            Spacer(minLength: compact ? 0 : nil)
            // Açılışta ve yeniden başlatmada motorlar birkaç saniye başlar: bu sürede dönen bir gösterge ve kısa bir not.
            if model.isStartingEngines {
                HStack(spacing: 5) {
                    ProgressView()
                        .controlSize(.mini)
                        .accessibilityHidden(true)
                    Text(settings.t(.enginesStarting))
                }
                .accessibilityElement(children: .combine)
            }
            HStack(spacing: compact ? 4 : 14) {
                ForEach(EngineKind.allCases) { kind in
                    EngineDot(kind: kind, state: model.engineStates[kind] ?? .stopped, settings: settings, showsName: !compact)
                }
            }
        }
        .padding(.horizontal, compact ? 10 : 14)
    }
}

/// Motor durumu: yeşil çalışıyor, turuncu başlıyor, kırmızı durdu.
struct EngineDot: View {
    let kind: EngineKind
    let state: EngineState
    let settings: AppSettings
    var showsName = true

    var body: some View {
        HStack(spacing: 4) {
            Circle()
                .fill(color)
                .frame(width: 7, height: 7)
                .accessibilityHidden(true)
            if showsName { Text(kind.displayName) }
        }
        .help(help)
        // `.combine` yalnızca gizli bir nokta kalınca (adsız) öğeyi ağaçtan düşürüyordu; `.ignore` her zaman tek bir öğedir.
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(help)
    }

    private var color: Color {
        switch state {
        case .running: .green
        case .starting: .orange
        case .stopped, .failed: .red
        }
    }

    private var help: String {
        switch state {
        case .running(let version): settings.t(.engineRunning, kind.displayName, version)
        case .starting: settings.t(.engineStarting, kind.displayName)
        case .stopped: settings.t(.engineStopped, kind.displayName)
        case .failed(let message): settings.t(.engineFailed, kind.displayName) + "\n" + message
        }
    }
}

struct ToastView: View {
    let toast: Toast
    /// Geri Al (madde 454): Çöp Sepeti'ne az önce taşınan öğeleri geri koyar.
    var undo: (() -> Void)? = nil
    @Environment(AppSettings.self) private var settings

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: toast.systemImage)
                .foregroundStyle(.tint)
                .accessibilityHidden(true)
            // Üç satır: Gatekeeper kapalıyken riskli öğenin bildirimi iki tümcedir (madde 446).
            Text(toast.message)
                .lineLimit(3)
            if let url = toast.revealURL {
                Button(settings.t(.buttonShowInFinder)) { NSWorkspace.shared.activateFileViewerSelecting([url]) }
                    .buttonStyle(.borderless)
            }
            if let undo {
                Button(settings.t(.toastUndo), action: undo)
                    .buttonStyle(.borderless)
                    .fixedSize()
                    .accessibilityIdentifier("descarcator.toast.undo")
            }
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 11)
        .glassEffect(.regular, in: .capsule)
    }
}

/// Yapıştırılan metin ya da bağlantılar.
enum PasteReader {
    /// Panodaki yerel öğeler (Finder'da kopyalanan dosyalar ve klasörler).
    static func fileURLs(from providers: [NSItemProvider]) async -> [URL] {
        var urls: [URL] = []
        for provider in providers where provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
            if let url = try? await provider.loadURL(), url.isFileURL { urls.append(url) }
        }
        return urls
    }

    static func text(from providers: [NSItemProvider]) async -> String {
        var lines: [String] = []
        for provider in providers {
            if provider.canLoadObject(ofClass: URL.self), let url = try? await provider.loadURL() {
                lines.append(url.isFileURL ? url.path : url.absoluteString)
            } else if provider.canLoadObject(ofClass: String.self), let text = try? await provider.loadString() {
                lines.append(text)
            }
        }
        return lines.joined(separator: "\n")
    }
}

extension NSItemProvider {
    func loadURL() async throws -> URL? {
        try await withCheckedThrowingContinuation { continuation in
            _ = loadObject(ofClass: URL.self) { url, error in
                if let error { continuation.resume(throwing: error) } else { continuation.resume(returning: url) }
            }
        }
    }

    func loadString() async throws -> String? {
        try await withCheckedThrowingContinuation { continuation in
            _ = loadObject(ofClass: String.self) { text, error in
                if let error { continuation.resume(throwing: error) } else { continuation.resume(returning: text) }
            }
        }
    }
}
