// SPDX-License-Identifier: GPL-3.0-only
import AppKit
@preconcurrency import QuickLookUI
import SwiftUI

/// Paylaşılan Hızlı Bakış panelinde ne gösterilecek (madde 89): aktarım listesinin biten öğeleri (oklarla adımlanır) ya da
/// tarayıcının önbelleğe indirdiği tek dosya. `current` her zaman `items`'tadır.
struct QuickLookPresentation: Equatable {
    enum Owner: Equatable {
        case transfers
        /// Tarayıcının (madde 37: hangi tarayıcının, `BrowserSession.id`) önbelleğe indirdiği dosya.
        case browser(UUID)
        /// Yedeklere Göz At sayfasındaki bir yedek dosyası (madde 104; yerinde gösterilir, kopyalanmaz).
        case syncBackups
    }

    let owner: Owner
    let items: [URL]
    let current: URL
}

/// Tek paylaşılan `QLPreviewPanel`'in denetleyicisi (madde 89; Arhivar 1.3.1'deki `QuickLookCoordinator` örnek alındı,
/// Descarcator'ın iki gösterimi için yazıldı). SwiftUI'ın `.quickLookPreview`'u yerine.
///
/// `_QuickLook_SwiftUI` paneli her görünümün kendi koordinatörüyle sürer ve 2026-10-30'da macOS 27.0.1'de ölçüldü:
/// - Bağlantı boş bir öğe listesiyle dolu olduğunda panelin yeniden yüklemesi (`-[QLPreviewPanelController
///   _doReloadDataIfNecessary]`) `currentPreviewItemIndex`'i `NSNotFound` yapar ve SwiftUI'ın KVO işleyicisi
///   `EXC_BREAKPOINT` ile tuzağa düşer (Arhivar'daki çökmenin yığını; tek öğeli biçimde liste, bağlantı her nil olunca
///   boşalır).
/// - Görünüm kaldırılınca (kenar çubuğunda başka bir yere geçmek) panel kapatılmaz; aynı bağlantıya bağlı yeni görünüm
///   paneli açınca eskisinin koordinatörü bağlantıyı nil yapar ya da eski öğeyi geri yazar: model ile panel ayrışır.
///
/// Bu denetleyici modelin istediğini (`AppModel.quickLookPresentation`) ana pencerenin kökünden alır ve panele uygular
/// (`QuickLookPanelHost`): öğeler kendi kopyasıdır, dizin değişikliği yalnızca listedeyse modele bildirilir, durumu panelin
/// görünürlüğünden değil kendi kaydından okunur (açılış ve kapanış canlandırmadır). Panel kendisi kapanınca (Esc, kapat
/// düğmesi, panelde Boşluk) model bir kez bilgilendirilir.
@MainActor
final class QuickLookPanelController: NSObject, QLPreviewPanelDataSource, QLPreviewPanelDelegate {
    static let shared = QuickLookPanelController()

    /// Gösterilen; kapalıyken nil.
    private(set) var shown: QuickLookPresentation?
    /// Veri kaynağının öğeleri: bir sonraki gösterime dek kalır (kapanış canlandırması sırasında da içerik aynıdır).
    private var items: [URL] = []
    private weak var model: AppModel?
    private var indexObservation: NSKeyValueObservation?
    private weak var observedPanel: QLPreviewPanel?

    /// Modelin istediğini uygular: nil kapatır; aynı öğelerde yalnızca dizin izlenir, yeni öğelerde panel yeniden yüklenir.
    func show(_ presentation: QuickLookPresentation?, for model: AppModel) {
        guard let presentation, let index = presentation.items.firstIndex(of: presentation.current) else {
            close()
            return
        }
        guard let panel = QLPreviewPanel.shared() else { return }
        self.model = model
        let previous = shown
        shown = presentation
        attach(panel)
        if previous == nil || previous?.owner != presentation.owner || items != presentation.items {
            items = presentation.items
            panel.reloadData()
        }
        if panel.currentPreviewItemIndex != index { panel.currentPreviewItemIndex = index }
        if previous == nil || !panel.isVisible { panel.makeKeyAndOrderFront(nil) }
    }

    /// Panel kapatılır (model zaten kapalı sayar; bildirilmez).
    func close() {
        guard shown != nil else { return }
        shown = nil
        guard QLPreviewPanel.sharedPreviewPanelExists(), let panel = QLPreviewPanel.shared(), panel.isVisible else { return }
        panel.orderOut(nil)
    }

    /// Panelin kaynağı ve temsilcisi her gösterimde yeniden verilir (başka bir denetleyici almış olabilir); dizin bir kez izlenir.
    private func attach(_ panel: QLPreviewPanel) {
        if panel.dataSource !== self { panel.dataSource = self }
        if panel.delegate !== self { panel.delegate = self }
        guard observedPanel !== panel else { return }
        observedPanel = panel
        indexObservation = panel.observe(\.currentPreviewItemIndex, options: [.new]) { [weak self] _, change in
            guard let index = change.newValue else { return }
            MainActor.assumeIsolated { self?.panelMoved(to: index) }
        }
    }

    /// Panel dizini değiştirdi (oklar ya da yeniden yükleme). `NSNotFound` ve eski listenin dizinleri yok sayılır.
    private func panelMoved(to index: Int) {
        guard let shown, items == shown.items, items.indices.contains(index), items[index] != shown.current else { return }
        self.shown = QuickLookPresentation(owner: shown.owner, items: shown.items, current: items[index])
        model?.quickLookPanelStepped(to: items[index], owner: shown.owner)
    }

    /// Panel kendisi kapandı ya da kapatılmak istendi: gösteren bir kez bilgilendirilir.
    private func panelClosed() {
        guard let shown else { return }
        close()
        model?.quickLookPanelClosed(shown.owner)
    }

    // MARK: - Yanıtlayıcı zincirindeki denetim (madde 155)

    /// Uygulama temsilcisi paneli aldı (`beginPreviewPanelControl`, Arhivar'daki gibi): kaynak ve temsilci yeniden verilir;
    /// başka bir denetleyici almışken gösterilen bir şey varsa yeniden yüklenir.
    func takeControl(of panel: QLPreviewPanel) {
        let foreign = panel.dataSource !== self
        attach(panel)
        if foreign, shown != nil { panel.reloadData() }
    }

    /// Uygulama temsilcisinin denetimi bitti (`endPreviewPanelControl`): panel kapanıyor ya da yanıtlayıcı zincirinde önde
    /// başka bir denetleyici (ör. ekli metin görünümü) onu aldı. AppKit aynı denetleyiciyi bırakıp yeniden de alabildiği için
    /// karar sonraki turdadır: kaynak artık bu denetleyici değilse önizleme biter ve gösteren bir kez bilgilendirilir; panel
    /// kapatılmaz (artık başkasınındır). Kapanışın kendisi `windowWillClose` ile bildirilir.
    func controlEnded(_ panel: QLPreviewPanel) {
        DispatchQueue.main.async { [weak self, weak panel] in
            MainActor.assumeIsolated {
                guard let self, let shown = self.shown, panel?.dataSource !== self else { return }
                self.shown = nil
                self.model?.quickLookPanelClosed(shown.owner)
            }
        }
    }

    // MARK: - QLPreviewPanelDataSource

    nonisolated func numberOfPreviewItems(in panel: QLPreviewPanel!) -> Int {
        MainActor.assumeIsolated { items.count }
    }

    nonisolated func previewPanel(_ panel: QLPreviewPanel!, previewItemAt index: Int) -> (any QLPreviewItem)! {
        MainActor.assumeIsolated {
            items.indices.contains(index) ? items[index] as NSURL : nil
        }
    }

    // MARK: - QLPreviewPanelDelegate

    /// Panelde değiştiricisiz Boşluk ya da Esc kapatır (Finder'daki gibi); oklar ve öbür tuşlar paneldedir.
    nonisolated func previewPanel(_ panel: QLPreviewPanel!, handle event: NSEvent!) -> Bool {
        // `QuickLookKeys.isPlainSpace`'in kuralı (Boşluk 49, Esc 53; değiştiricisiz); olay ana aktöre geçirilmez.
        guard let event, event.type == .keyDown, event.keyCode == 49 || event.keyCode == 53,
              event.modifierFlags.intersection([.command, .control, .option, .shift, .function]).isEmpty else { return false }
        return MainActor.assumeIsolated {
            guard shown != nil else { return false }
            panelClosed()
            return true
        }
    }

    /// Kapat düğmesi ve panelin kendi kapanışları.
    nonisolated func windowWillClose(_ notification: Notification) {
        MainActor.assumeIsolated { panelClosed() }
    }
}

/// Pencerenin Hızlı Bakış'ı (madde 89): modelin istediği gösterim her değiştiğinde tek paylaşılan panele uygulanır.
/// Ana pencerenin ve her tarayıcı penceresinin (madde 37) kökündedir; aynı gösterimi uygulamak paneli değiştirmez. Liste
/// ile tarayıcı, süzgeçler, etiketler ya da Karşılama ekranı arasında geçmek onu değiştirmez. Ana pencere kapanınca onun
/// önizlemeleri biter (tarayıcı penceresininki `AppModel.closeBrowserWindow` ile); panel kalan gösterime uyar.
struct QuickLookPanelHost: ViewModifier {
    let model: AppModel
    /// true: ana pencere (kaybolunca aktarım listesinin ve ana tarayıcının önizlemesi biter).
    var endsMainPreviews = true

    func body(content: Content) -> some View {
        content
            .onChange(of: model.quickLookPresentation, initial: true) { _, presentation in
                QuickLookPanelController.shared.show(presentation, for: model)
            }
            .onDisappear {
                guard endsMainPreviews else { return }
                model.endTransferQuickLook()
                model.endQuickLook()
                QuickLookPanelController.shared.show(model.quickLookPresentation, for: model)
            }
    }
}
