// SPDX-License-Identifier: GPL-3.0-only
import DescarcatorCore
import Foundation
import SwiftUI

/// Bir uzak tarayıcının durumu (madde 37). Ana pencerenin tarayıcısı (`AppModel.mainBrowser`) ve her tarayıcı penceresi
/// (`WindowGroup("Browser", for: UUID.self)`, Finder'daki gibi sekme de olabilir) ayrı bir oturumdur: bağlantı, klasör,
/// öğeler, seçim, ad değiştirme, arama, Geri/İleri geçmişi, bilgi paneli ve tarayıcının sayfaları (taşı, aynı ad, önceki
/// sürümler, paylaşım bağlantısı, yeni klasör ve dosya, Hızlı Bakış, uyarı) burada tutulur. Motorlar, aktarımlar, kayıtlar
/// ve bağlantı listesi modeldedir; tarayıcı işlemleri oturumu alır (`AppModel.navigate(to:in:)` gibi).
@Observable
final class BrowserSession: Identifiable {
    let id: UUID
    /// Ana pencerenin oturumu: son bağlantı (madde 41) yalnızca onundur (tarayıcı pencereleri çıkarken ayrıca kaydedilir,
    /// madde 161), uyarıları ana pencerenin
    /// uyarısıdır (`AppModel.alert`), Ayrıntılar'ı ana pencereninkidir.
    let isMain: Bool
    let settings: AppSettings

    var browser: RemoteBrowserState?
    var selection: Set<RemoteEntry.ID> = []
    /// Adı yerinde değiştirilen öğe (Enter, Cyberduck'taki gibi).
    var renamingEntry: RemoteEntry.ID?
    /// Arama alanı (madde 29); başka bir klasöre geçilince temizlenir.
    var query = ""
    /// Arama alt klasörleri de kapsar (geçerli klasörün özyinelemeli listesi).
    var searchesSubfolders = false
    var search: RemoteSearchState = .idle
    @ObservationIgnored var searchTask: Task<Void, Never>?
    /// Bilgi panelinde gösterilen öğe (madde 30).
    var remoteInfo: RemoteInfoState?
    @ObservationIgnored var checksumTask: Task<Void, Never>?
    /// Klasörün boyutu (madde 102, `operations/size`): seçim değişince durdurulur.
    @ObservationIgnored var folderSizeTask: Task<Void, Never>?
    /// Tarayıcı penceresinin Ayrıntılar'ı (ana pencerede `AppModel.isInspectorVisible`).
    var isInspectorVisible = false
    /// Son başlayan listelemenin sırası (`AppModel.reloadBrowser(in:)`).
    @ObservationIgnored var listing = 0
    /// Bağlantısı kesilip bu oturumda kalan bağlantı ("Bağlantı kesildi" ve Bağlan düğmesi gösterilir).
    var disconnectedRemote: String?
    /// Açılışta geri yüklenen klasör (ana pencere ve madde 161'den beri tarayıcı pencereleri); listelenemezse başlangıç
    /// klasörüne dönülür.
    @ObservationIgnored var restoringPath: (remote: String, path: String)?
    /// Açılış anı: çıkarken pencereler bu sırayla kaydedilir (madde 161).
    @ObservationIgnored let opened = ContinuousClock.now

    // MARK: Sayfalar
    var shareLinkRequest: ShareLinkRequest?
    var versionsRequest: VersionsRequest?
    var moveRequest: MoveRequest?
    /// Aynı adlı öğeler için seçim sayfası (indirme ya da yükleme).
    var sameNameRequest: SameNameRequest?
    var newFolderPrompt = false
    var newFilePrompt = false
    /// Tarayıcı penceresinin uyarısı (ana pencerede `AppModel.alert`; `AppModel.showAlert(_:in:)`).
    var alert: AlertItem?
    /// Tarayıcı penceresinin bildirim balonu (madde 159; ana pencerede `AppModel.toast`; `AppModel.showToast(_:systemImage:in:)`).
    var toast: Toast?
    @ObservationIgnored var toastTask: Task<Void, Never>?
    /// Bu tarayıcıda süren sunucu işleri (madde 534: silme, taşıma, çoğaltma, ad değiştirme, oluşturma); ilerleme kartı
    /// bunları gösterir (`AppModel.withBrowserActivity`).
    var activities: [BrowserActivity] = []
    /// Hızlı Bakış'ta gösterilen önbellek dosyası (panel kapanınca nil olur, önbellek silinir).
    var quickLookURL: URL?
    /// Hızlı Bakış için indirilen öğe.
    var quickLookLoading: RemoteEntry.ID?
    @ObservationIgnored var quickLookFolder: URL?
    @ObservationIgnored var quickLookTask: Task<Void, Never>?
    /// Pencere kapandı (`AppModel.closeBrowserWindow`): sonradan biten işler bu oturumda bir şey açmaz.
    @ObservationIgnored var isClosed = false

    init(id: UUID = UUID(), isMain: Bool, settings: AppSettings) {
        self.id = id
        self.isMain = isMain
        self.settings = settings
    }

    // MARK: Gösterilen öğeler (madde 29)

    /// Arama sorgusu (boşluklar kırpılmış).
    var trimmedQuery: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }

    /// Alt klasörlerde arama bu klasör ve sorgu için etkin mi.
    var isSearchingSubfolders: Bool { searchesSubfolders && !trimmedQuery.isEmpty && browser != nil }

    /// Madde 530: gösterilen öğelerin girdilerinin hepsi. Liste yalnızca biri değişince yeniden süzülür; diziler aynı belleği
    /// paylaştıkça (değişmedikçe) karşılaştırma öğeleri gezmez.
    private struct DisplayedInputs: Equatable {
        var path: String
        var entries: [RemoteEntry]
        var query: String
        var searchesSubfolders: Bool
        var search: RemoteSearchState
        var showsHidden: Bool
    }

    /// Madde 530: son süzülen liste ve girdileri; son sıralanan liste, süzülen listesi ve sıralaması (seçim tıklaması ve tuş
    /// vuruşu süzme ve sıralamayı yinelemez).
    @ObservationIgnored private var displayedMemo: (inputs: DisplayedInputs, entries: [RemoteEntry])?
    @ObservationIgnored private var sortedMemo: (source: [RemoteEntry], order: [KeyPathComparator<RemoteEntry>], entries: [RemoteEntry])?

    /// Tabloda gösterilen öğeler: geçerli klasörün (ya da alt klasörlerde aramanın) gizli olmayan, aramayla eşleşen öğeleri.
    var displayedEntries: [RemoteEntry] {
        guard let state = browser else { return [] }
        let inputs = DisplayedInputs(path: state.path, entries: state.entries, query: query, searchesSubfolders: searchesSubfolders,
                                     search: search, showsHidden: settings.browserShowsHiddenFiles)
        if let memo = displayedMemo, memo.inputs == inputs { return memo.entries }
        let entries = filteredEntries(state)
        displayedMemo = (inputs, entries)
        return entries
    }

    /// Tablonun satırları: gösterilen öğeler, klasörler önce, sonra tablonun sıralamasıyla (madde 530: gösterilen öğeler ya da
    /// sıralama değişmedikçe yeniden sıralanmaz).
    func sortedDisplayedEntries(using order: [KeyPathComparator<RemoteEntry>]) -> [RemoteEntry] {
        let entries = displayedEntries
        if let memo = sortedMemo, memo.order == order, memo.source == entries { return memo.entries }
        // Klasörler önce; sonra seçilen sütuna göre.
        let folders = entries.filter(\.isDirectory).sorted(using: order)
        let files = entries.filter { !$0.isDirectory }.sorted(using: order)
        let sorted = folders + files
        sortedMemo = (entries, order, sorted)
        return sorted
    }

    private func filteredEntries(_ state: RemoteBrowserState) -> [RemoteEntry] {
        let query = trimmedQuery
        if isSearchingSubfolders, case .done(let path, let searched, let results, _) = search, path == state.path, searched == query {
            // Sonuçlar gizli öğe ayarı değiştiyse yeniden süzülür (arama listeyi bir kez okudu).
            return RemoteEntryFilter.visible(results, query: query, showsHidden: settings.browserShowsHiddenFiles, below: state.path)
        }
        // Alt klasörlerde arama sürerken geçerli klasörün eşleşen öğeleri gösterilir.
        return RemoteEntryFilter.visible(state.entries, query: query, showsHidden: settings.browserShowsHiddenFiles, below: state.path)
    }

    /// Seçim ve işlemler için bilinen öğeler: geçerli klasör ve alt klasörlerde aramanın sonuçları.
    var listedEntries: [RemoteEntry] {
        guard let state = browser else { return [] }
        if case .done(let path, _, let results, _) = search, path == state.path {
            let known = Set(state.entries.map(\.id))
            return state.entries + results.filter { !known.contains($0.id) }
        }
        return state.entries
    }

    /// Seçili öğeler (listedeki sırayla).
    var selectedEntries: [RemoteEntry] {
        listedEntries.filter { selection.contains($0.id) }
    }

    /// Alt klasörlerde aramanın sınırı aşıldı (ilk sonuçlar gösteriliyor).
    var searchTruncated: Bool {
        if isSearchingSubfolders, case .done(let path, _, _, true) = search, path == browser?.path { return true }
        return false
    }

    var emptyState: AppModel.BrowserEmptyState? {
        guard let state = browser else { return nil }
        if state.isLoading, state.entries.isEmpty { return .loading }
        if let error = state.error { return .error(error) }
        if case .failed(let path, let query, let message) = search, isSearchingSubfolders, path == state.path, query == trimmedQuery {
            return .error(message)
        }
        guard displayedEntries.isEmpty, !state.isLoading else { return nil }
        if isSearchingSubfolders, case .searching = search { return .searching }
        let query = trimmedQuery
        if !query.isEmpty, !state.entries.isEmpty || isSearchingSubfolders { return .noMatches(query) }
        return state.entries.isEmpty ? .empty : .onlyHidden
    }

    /// Tabloda gösterilen ad: alt klasörlerde aramada geçerli klasöre göre yol ("alt/dosya.txt"), yoksa ad.
    func displayedName(_ entry: RemoteEntry) -> String {
        guard isSearchingSubfolders, let base = browser?.path else { return entry.name }
        return RemoteEntryFilter.relativePath(entry, below: base)
    }

    // MARK: Geri ve İleri (madde 34)

    var canGoBack: Bool { browser?.back.isEmpty == false }
    var canGoForward: Bool { browser?.forward.isEmpty == false }
}

/// Öndeki tarayıcı penceresinin oturumu: menü komutları (Git, Hızlı Bakış, Ayrıntılar, Bağlantıyı Kes) onu kullanır; ana
/// pencere ya da başka bir pencere öndeyken nil (komutlar ana pencerenin tarayıcısında çalışır).
struct BrowserSessionFocusKey: FocusedValueKey {
    typealias Value = BrowserSession
}

extension FocusedValues {
    var browserSession: BrowserSession? {
        get { self[BrowserSessionFocusKey.self] }
        set { self[BrowserSessionFocusKey.self] = newValue }
    }
}
