// SPDX-License-Identifier: GPL-3.0-or-later
import DescarcatorCore
import Foundation

/// Tarayıcıda gösterilen öğeler (madde 29): ada göre arama, gizli öğeler ve alt klasörlerde arama. Araç çubuğundaki arama
/// alanı tarayıcı gösterilirken `browserQuery`'ye, aktarım listesi gösterilirken `searchText`'e yazar; ikisi birbirini
/// etkilemez.
extension AppModel {
    /// Tarayıcının boş hâli (liste yerine gösterilir); nil: liste gösterilir.
    enum BrowserEmptyState: Equatable {
        case loading
        case error(String)
        /// Klasör boş.
        case empty
        /// Klasörde yalnızca gizli öğeler var ve gizliler gösterilmiyor.
        case onlyHidden
        /// Klasörde öğe var ama arama hiçbiriyle eşleşmedi.
        case noMatches(String)
        /// Alt klasörlerde aranıyor, henüz sonuç yok.
        case searching
    }

    /// Arama sorgusu (boşluklar kırpılmış).
    var trimmedBrowserQuery: String { browserQuery.trimmingCharacters(in: .whitespacesAndNewlines) }

    /// Alt klasörlerde arama bu klasör ve sorgu için etkin mi.
    var isSearchingSubfolders: Bool { browserSearchesSubfolders && !trimmedBrowserQuery.isEmpty && browser != nil }

    /// Tabloda gösterilen öğeler: geçerli klasörün (ya da alt klasörlerde aramanın) gizli olmayan, aramayla eşleşen öğeleri.
    var displayedBrowserEntries: [RemoteEntry] {
        guard let state = browser else { return [] }
        let query = trimmedBrowserQuery
        if isSearchingSubfolders, case .done(let path, let searched, let results, _) = browserSearch, path == state.path, searched == query {
            // Sonuçlar gizli öğe ayarı değiştiyse yeniden süzülür (arama listeyi bir kez okudu).
            return RemoteEntryFilter.visible(results, query: query, showsHidden: settings.browserShowsHiddenFiles, below: state.path)
        }
        // Alt klasörlerde arama sürerken geçerli klasörün eşleşen öğeleri gösterilir.
        return RemoteEntryFilter.visible(state.entries, query: query, showsHidden: settings.browserShowsHiddenFiles, below: state.path)
    }

    /// Seçim ve işlemler için bilinen öğeler: geçerli klasör ve alt klasörlerde aramanın sonuçları.
    var listedBrowserEntries: [RemoteEntry] {
        guard let state = browser else { return [] }
        if case .done(let path, _, let results, _) = browserSearch, path == state.path {
            let known = Set(state.entries.map(\.id))
            return state.entries + results.filter { !known.contains($0.id) }
        }
        return state.entries
    }

    /// Alt klasörlerde aramanın sınırı aşıldı (ilk sonuçlar gösteriliyor).
    var browserSearchTruncated: Bool {
        if isSearchingSubfolders, case .done(let path, _, _, true) = browserSearch, path == browser?.path { return true }
        return false
    }

    var browserEmptyState: BrowserEmptyState? {
        guard let state = browser else { return nil }
        if state.isLoading, state.entries.isEmpty { return .loading }
        if let error = state.error { return .error(error) }
        if case .failed(let path, let query, let message) = browserSearch, isSearchingSubfolders, path == state.path, query == trimmedBrowserQuery {
            return .error(message)
        }
        guard displayedBrowserEntries.isEmpty, !state.isLoading else { return nil }
        if isSearchingSubfolders, case .searching = browserSearch { return .searching }
        let query = trimmedBrowserQuery
        if !query.isEmpty, !state.entries.isEmpty || isSearchingSubfolders { return .noMatches(query) }
        return state.entries.isEmpty ? .empty : .onlyHidden
    }

    /// Arama alanına yazıldı: alt klasörlerde arama açıksa kısa bir beklemeden sonra (yazarken her harfte değil) aranır.
    func setBrowserQuery(_ query: String) {
        guard query != browserQuery else { return }
        browserQuery = query
        restartSubfolderSearch()
    }

    func setSearchesSubfolders(_ enabled: Bool) {
        guard enabled != browserSearchesSubfolders else { return }
        browserSearchesSubfolders = enabled
        restartSubfolderSearch(delay: .zero)
    }

    /// Gizli öğeleri göster/gizle (⌘⇧.); gizlenen seçili öğeler seçimden çıkar.
    func toggleHiddenFiles() {
        settings.browserShowsHiddenFiles.toggle()
        if isSearchingSubfolders {
            browserSearch = .idle
            restartSubfolderSearch(delay: .zero)
        }
        let visible = Set(displayedBrowserEntries.map(\.id))
        browserSelection = browserSelection.filter(visible.contains)
    }

    /// Başka bir klasöre ya da bağlantıya geçilince arama temizlenir.
    func resetBrowserSearch() {
        browserSearchTask?.cancel()
        browserSearchTask = nil
        browserQuery = ""
        browserSearch = .idle
    }

    /// Alt klasörlerde aramayı yeniden başlatır (sorgu, kapsam ya da klasör değişti).
    func restartSubfolderSearch(delay: Duration = .milliseconds(400)) {
        browserSearchTask?.cancel()
        browserSearchTask = nil
        guard isSearchingSubfolders, let state = browser else {
            browserSearch = .idle
            return
        }
        let query = trimmedBrowserQuery
        if case .done(let path, let searched, _, _) = browserSearch, path == state.path, searched == query { return }
        browserSearch = .searching(path: state.path, query: query)
        browserSearchTask = Task { [weak self] in
            if delay > .zero { try? await Task.sleep(for: delay) }
            guard !Task.isCancelled, let self else { return }
            await self.searchSubfolders(of: state, query: query)
        }
    }

    private func searchSubfolders(of state: RemoteBrowserState, query: String) async {
        func isCurrent() -> Bool {
            browser?.remote.name == state.remote.name && browser?.path == state.path && trimmedBrowserQuery == query && isSearchingSubfolders
        }
        do {
            guard let client = await rclone.client else { throw EngineError.notFound(.rclone) }
            let all = try await client.listRecursively(state.remote, path: state.path)
            touchSession(state.remote.name)
            guard !Task.isCancelled, isCurrent() else { return }
            // Gizli öğeler (ör. ".git" klasörlerinin içi) sonuç sınırını doldurmasın; ayar değişince yeniden aranır.
            let found = RemoteEntryFilter.searchResults(all, query: query, showsHidden: settings.browserShowsHiddenFiles, below: state.path)
            browserSearch = .done(path: state.path, query: query, results: found.entries, truncated: found.truncated)
        } catch is CancellationError {
            return
        } catch {
            guard !Task.isCancelled, isCurrent() else { return }
            browserSearch = .failed(path: state.path, query: query, message: settings.engineError(error))
        }
    }

    /// Tabloda gösterilen ad: alt klasörlerde aramada geçerli klasöre göre yol ("alt/dosya.txt"), yoksa ad.
    func displayedName(_ entry: RemoteEntry) -> String {
        guard isSearchingSubfolders, let base = browser?.path else { return entry.name }
        return RemoteEntryFilter.relativePath(entry, below: base)
    }
}
