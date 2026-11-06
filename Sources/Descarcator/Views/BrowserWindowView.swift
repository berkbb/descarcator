// SPDX-License-Identifier: GPL-3.0-only
import AppKit
import DescarcatorCore
import SwiftUI

/// Tarayıcı penceresinin boyutları (madde 37). Kenar çubuğu yoktur; Ayrıntılar açıkken de içeriğe yer kalır.
enum BrowserWindowLayout {
    static let minWidth: CGFloat = 640
    static let minHeight: CGFloat = 420
    static let defaultSize = CGSize(width: 960, height: 620)
}

/// Tarayıcı penceresi (madde 37; `WindowGroup("Browser", for: UUID.self)`): Dosya › Yeni Tarayıcı Penceresi ya da bir
/// bağlantının "Yeni Pencerede Aç" komutuyla açılır, Finder'daki gibi sekmelerde birleştirilebilir. Değeri oturumun
/// kimliğidir; değersiz ya da oturumu olmayan pencere boş bir oturumla açılır.
struct BrowserWindow: View {
    @Binding var id: UUID?
    @Environment(AppModel.self) private var model

    var body: some View {
        if let id, let session = model.browserSession(id), !session.isMain {
            BrowserWindowContent(session: session)
        } else {
            Color.clear
                .frame(minWidth: BrowserWindowLayout.minWidth, minHeight: BrowserWindowLayout.minHeight)
                .onAppear { id = model.registerBrowserWindow(id).id }
        }
    }
}

/// Tarayıcı penceresinin içeriği: kendi tarayıcısı, Ayrıntılar'ı, araması, bırakılan dosyaların yüklemesi ve sayfaları.
/// Aktarımlar, bildirimler ve aktarımlarla ilgili uyarılar ana penceredir. Pencere kapanınca oturumu biter.
struct BrowserWindowContent: View {
    @Bindable var session: BrowserSession
    @Environment(AppModel.self) private var model
    @Environment(AppSettings.self) private var settings

    var body: some View {
        RemoteBrowserView(session: session)
            .frame(minWidth: BrowserWindowLayout.minWidth - MainWindowLayout.inspector.max, maxWidth: .infinity, maxHeight: .infinity)
            .inspector(isPresented: $session.isInspectorVisible) {
                RemoteInfoView(session: session)
                    .inspectorColumnWidth(min: MainWindowLayout.inspector.min, ideal: MainWindowLayout.inspector.ideal,
                                          max: MainWindowLayout.inspector.max)
            }
            // Bu pencerenin işlemlerinin bildirim balonu (madde 159), ana penceredekiyle aynı görünüm ve süre.
            .overlay(alignment: .bottom) {
                if let toast = session.toast {
                    ToastView(toast: toast, undo: toast.putBack.isEmpty ? nil : { model.undoTrash(toast, in: session) })
                        .padding(.bottom, 44)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                        .accessibilityElement(children: .combine)
                        .accessibilityIdentifier("descarcator.browserWindow.toast")
                }
            }
            .animation(.spring(duration: 0.35), value: session.toast)
            .toolbar {
                ToolbarItem(placement: .primaryAction) { BrowserConnectionMenu(session: session) }
            }
            .navigationTitle(title)
            .navigationSubtitle(session.browser.map { OpenSafety.visibleName($0.path) } ?? "")
            .searchable(text: Binding(get: { session.query }, set: { model.setBrowserQuery($0, in: session) }), placement: .toolbar,
                        prompt: Text(settings.t(.searchPromptBrowser)))
            // Pencereye bırakılan dosyalar bu pencerenin klasörüne yüklenir; aynı ad sorusu bu pencerede gösterilir.
            .dropDestination(for: URL.self) { urls, _ in
                guard session.browser != nil else { return false }
                return model.uploadDropped(urls, in: session)
            }
            // ⌘V (madde 122): Finder'da kopyalanan öğeler bu pencerenin klasörüne yüklenir.
            .onPasteCommand(of: [.fileURL]) { providers in
                Task { @MainActor in model.pasteUpload(await PasteReader.fileURLs(from: providers), in: session) }
            }
            // Menü komutları (Git, Hızlı Bakış, Ayrıntılar, Bağlantıyı Kes) öndeki pencerenin oturumunu kullanır.
            .focusedSceneValue(\.browserSession, session)
            .modifier(QuickLookPanelHost(model: model, endsMainPreviews: false))
            // Sekme değiştirmek görünümü kaldırabilir; oturum yalnızca pencere kapanınca biter.
            .background(HostWindowReader(onClose: {
                model.closeBrowserWindow(session.id)
                QuickLookPanelController.shared.show(model.quickLookPresentation, for: model)
            }))
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("descarcator.browserWindow")
    }

    private var title: String {
        session.browser.map { OpenSafety.visibleName($0.remote.name) } ?? settings.t(.browserWindowTitle)
    }
}

/// Tarayıcı penceresinde bağlantı seçimi (kenar çubuğunun yerine).
struct BrowserConnectionMenu: View {
    let session: BrowserSession
    @Environment(AppModel.self) private var model
    @Environment(AppSettings.self) private var settings

    var body: some View {
        Menu {
            ForEach(model.remotes, id: \.name) { remote in
                Button(OpenSafety.visibleName(remote.name), systemImage: RemoteIcon.systemImage(for: remote.type)) {
                    model.selectRemote(remote.name, in: session)
                }
            }
        } label: {
            Label(settings.t(.browserWindowConnection), systemImage: "server.rack")
        }
        .help(settings.t(.browserWindowConnection))
        .disabled(model.remotes.isEmpty || model.engineStates[.rclone]?.isRunning != true)
        .accessibilityIdentifier("descarcator.browserWindow.connection")
    }
}

/// Görünümün penceresini bildirir (madde 37): Finder'a sürüklemenin penceresi ve tarayıcı penceresinin kapanışı.
struct HostWindowReader: NSViewRepresentable {
    var onWindow: (NSWindow?) -> Void = { _ in }
    var onClose: (() -> Void)?

    func makeNSView(context: Context) -> ReaderView {
        let view = ReaderView()
        view.onWindow = onWindow
        view.onClose = onClose
        return view
    }

    func updateNSView(_ view: ReaderView, context: Context) {
        view.onWindow = onWindow
        view.onClose = onClose
    }

    final class ReaderView: NSView {
        var onWindow: (NSWindow?) -> Void = { _ in }
        var onClose: (() -> Void)?
        private var closeObserver: NSObjectProtocol?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let closeObserver { NotificationCenter.default.removeObserver(closeObserver) }
            closeObserver = nil
            onWindow(window)
            guard let window, onClose != nil else { return }
            closeObserver = NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: window,
                                                                   queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.onClose?() }
            }
        }
    }
}

extension View {
    /// `AlertItem` uyarısı: ana pencerenin (`AppModel.alert`) ve tarayıcı pencerelerinin (`BrowserSession.alert`) uyarısı.
    /// Kapanış yalnızca gösterilen uyarıyı kapatır (madde 479): aynı kapanışın ikinci bildirimi (eski bir bağlama, pencerenin
    /// kapanması) sıradaki uyarıyı düşürmez; sıradaki uyarı bir sonraki çizimde gösterilir.
    func alertItem(_ item: Binding<AlertItem?>, settings: AppSettings) -> some View {
        modifier(AlertItemModifier(item: item, settings: settings))
    }
}

/// `alertItem(_:settings:)`'in görünümü: Ayarları Aç (madde 130) için pencerenin `openSettings` eylemini okur.
private struct AlertItemModifier: ViewModifier {
    let item: Binding<AlertItem?>
    let settings: AppSettings
    @Environment(\.openSettings) private var openSettings

    func body(content: Content) -> some View {
        let shown = item.wrappedValue
        let shownID = shown?.id
        return content.alert(
            shown?.title ?? "",
            isPresented: Binding(get: { item.wrappedValue != nil },
                                 set: { if !$0, let shownID, item.wrappedValue?.id == shownID { item.wrappedValue = nil } }),
            presenting: shown
        ) { alert in
            if let actionTitle = alert.actionTitle, let action = alert.action {
                Button(actionTitle, role: alert.isDestructive ? .destructive : nil, action: action)
                if let secondaryTitle = alert.secondaryTitle, let secondaryAction = alert.secondaryAction {
                    Button(secondaryTitle, role: alert.secondaryIsDestructive ? .destructive : nil, action: secondaryAction)
                }
                settingsButton(alert)
                Button(alert.cancelTitle ?? settings.t(.buttonCancel), role: .cancel) { alert.cancelAction?() }
            } else {
                settingsButton(alert)
                Button(settings.t(.buttonOK)) {}
            }
        } message: { alert in
            Text(alert.message)
        }
    }

    /// Uyarı bir Ayarlar bölmesini adlandırıyorsa o bölmeyi açan düğme; uyarı vazgeçilmiş gibi kapanır.
    @ViewBuilder private func settingsButton(_ alert: AlertItem) -> some View {
        if let pane = alert.settingsPane {
            Button(settings.t(.buttonOpenSettings)) {
                alert.cancelAction?()
                SettingsNavigation.shared.pane = pane
                openSettings()
            }
        }
    }
}
