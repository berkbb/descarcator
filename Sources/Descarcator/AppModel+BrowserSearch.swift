// SPDX-License-Identifier: GPL-3.0-only
import DescarcatorCore
import Foundation

/// Tarayıcıda gösterilen öğeler (madde 29): ada göre arama, gizli öğeler ve alt klasörlerde arama. Araç çubuğundaki arama
/// alanı tarayıcı gösterilirken oturumun sorgusuna (`BrowserSession.query`), aktarım listesi gösterilirken `searchText`'e
/// yazar; ikisi birbirini etkilemez. Her tarayıcı penceresinin araması kendinedir (madde 37).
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

    /// Arama alanına yazıldı: alt klasörlerde arama açıksa kısa bir beklemeden sonra (yazarken her harfte değil) aranır.
    func setBrowserQuery(_ query: String, in session: BrowserSession? = nil) {
        let session = session ?? mainBrowser
        guard query != session.query else { return }
        session.query = query
        restartSubfolderSearch(in: session)
    }

    func setSearchesSubfolders(_ enabled: Bool, in session: BrowserSession? = nil) {
        let session = session ?? mainBrowser
        guard enabled != session.searchesSubfolders else { return }
        session.searchesSubfolders = enabled
        restartSubfolderSearch(in: session, delay: .zero)
    }

    /// Gizli öğeleri göster/gizle (⌘⇧.; ayar bütün tarayıcılarındır); gizlenen seçili öğeler her oturumda seçimden çıkar.
    func toggleHiddenFiles() {
        settings.browserShowsHiddenFiles.toggle()
        for session in browserSessions {
            if session.isSearchingSubfolders {
                session.search = .idle
                restartSubfolderSearch(in: session, delay: .zero)
            }
            let visible = Set(session.displayedEntries.map(\.id))
            session.selection = session.selection.filter(visible.contains)
        }
    }

    /// Başka bir klasöre ya da bağlantıya geçilince arama temizlenir.
    func resetBrowserSearch(in session: BrowserSession? = nil) {
        let session = session ?? mainBrowser
        session.searchTask?.cancel()
        session.searchTask = nil
        session.query = ""
        session.search = .idle
    }

    /// Alt klasörlerde aramayı yeniden başlatır (sorgu, kapsam ya da klasör değişti).
    func restartSubfolderSearch(in session: BrowserSession? = nil, delay: Duration = .milliseconds(400)) {
        let session = session ?? mainBrowser
        session.searchTask?.cancel()
        session.searchTask = nil
        guard session.isSearchingSubfolders, let state = session.browser else {
            session.search = .idle
            return
        }
        let query = session.trimmedQuery
        if case .done(let path, let searched, _, _) = session.search, path == state.path, searched == query { return }
        session.search = .searching(path: state.path, query: query)
        session.searchTask = Task { [weak self] in
            if delay > .zero { try? await Task.sleep(for: delay) }
            guard !Task.isCancelled, let self else { return }
            await self.searchSubfolders(of: state, query: query, in: session)
        }
    }

    private func searchSubfolders(of state: RemoteBrowserState, query: String, in session: BrowserSession) async {
        func isCurrent() -> Bool {
            session.browser?.remote.name == state.remote.name && session.browser?.path == state.path && session.trimmedQuery == query
                && session.isSearchingSubfolders
        }
        do {
            guard let client = await rclone.client else { throw EngineError.notFound(.rclone) }
            let all = try await client.listRecursively(state.remote, path: state.path)
            touchSession(state.remote.name)
            guard !Task.isCancelled, isCurrent() else { return }
            // Gizli öğeler (ör. ".git" klasörlerinin içi) sonuç sınırını doldurmasın; ayar değişince yeniden aranır.
            // Süzme ve sıralama ana aktörün dışında: büyük bir ağaçta (yüz binlerce öğe) pencere saniyelerce donardı.
            let showsHidden = settings.browserShowsHiddenFiles
            let base = state.path
            let found = await Task.detached {
                RemoteEntryFilter.searchResults(all, query: query, showsHidden: showsHidden, below: base)
            }.value
            guard !Task.isCancelled, isCurrent() else { return }
            session.search = .done(path: state.path, query: query, results: found.entries, truncated: found.truncated)
        } catch is CancellationError {
            return
        } catch {
            guard !Task.isCancelled, isCurrent() else { return }
            session.search = .failed(path: state.path, query: query, message: settings.engineError(error))
        }
    }
}
