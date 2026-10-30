// SPDX-License-Identifier: GPL-3.0-or-later
import AppKit
import DescarcatorCore
import UniformTypeIdentifiers

/// Uzak tarayıcıdan Finder'a sürükleme, dosya sözleriyle (`NSFilePromiseProvider`): Finder öğenin bırakıldığı klasörü
/// verince Descarcator oraya normal bir indirme başlatır (aktarım listesinde görünür, aynı adlı öğe varsa yeni ad seçilir,
/// bitince karantinaya alınır). Hiçbir şey sürüklemeden önce indirilmez.
///
/// SwiftUI `Table` satırlarını dosya sözüyle sürüklemenin bir yolunu vermez. Bu yüzden seçili bir satırda başlayan sol tık
/// yerel bir olay izleyicisiyle yakalanır: fare 4 noktadan fazla sürüklenirse sürükleme oturumu başlatılır; fare
/// sürüklenmeden bırakılırsa basma ve bırakma tabloya aynen iletilir (seçim, çift tıklama ve sağ tık değişmez).
final class RemoteDragOut: NSObject {
    static let tableIdentifier = "descarcator.browser"

    private weak var model: AppModel?
    /// Sürüklenen öğelerin tarayıcısı (madde 37; verilmezse ana pencereninki).
    private weak var session: BrowserSession?
    /// Görünümün penceresi: izleyici uygulamanın bütün pencerelerinin olaylarını görür; yalnızca bu penceredeki tablo
    /// sürüklenir (iki tarayıcı penceresi birbirinin seçimini sürüklemez).
    weak var window: NSWindow?
    private var monitor: Any?
    private weak var table: NSTableView?

    func install(model: AppModel, session: BrowserSession? = nil) {
        self.model = model
        self.session = session ?? model.mainBrowser
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .leftMouseDown) { [weak self] event in
            self?.handle(event) ?? event
        }
    }

    func uninstall() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
    }

    /// Penceredeki tarayıcı tablosu: SwiftUI `Table`'ın AppKit tablosu (macOS 26'da bir `NSOutlineView` alt sınıfı; SwiftUI
    /// erişilebilirlik kimliğini AppKit görünümüne yazmaz), sütun başlıklarından tanınır.
    static func browserTable(in view: NSView, columnTitles: [String]) -> NSTableView? {
        if let table = view as? NSTableView, table.tableColumns.map(\.title).starts(with: columnTitles) { return table }
        for subview in view.subviews {
            if let table = browserTable(in: subview, columnTitles: columnTitles) { return table }
        }
        return nil
    }

    static func columnTitles(_ settings: AppSettings) -> [String] {
        [settings.t(.browserName), settings.t(.browserSize), settings.t(.browserModified)]
    }

    private func handle(_ event: NSEvent) -> NSEvent? {
        guard event.clickCount == 1, event.modifierFlags.intersection([.command, .shift, .control, .option]).isEmpty,
              let window = event.window, window === self.window, let model, let session, session.renamingEntry == nil,
              let remote = session.browser?.remote else { return event }
        if table?.window !== window || table?.tableColumns.first?.title != model.settings.t(.browserName), let content = window.contentView {
            table = Self.browserTable(in: content, columnTitles: Self.columnTitles(model.settings))
        }
        guard let table else { return event }
        let point = table.convert(event.locationInWindow, from: nil)
        let row = table.row(at: point)
        guard row >= 0, table.bounds.contains(point), table.isRowSelected(row) else { return event }
        let entries = session.selectedEntries
        guard !entries.isEmpty else { return event }
        // Sürükleme mi tıklama mı: fare bırakılana ya da yeterince sürüklenene kadar beklenir.
        while let next = window.nextEvent(matching: [.leftMouseDragged, .leftMouseUp], until: .distantFuture, inMode: .eventTracking,
                                          dequeue: true) {
            if next.type == .leftMouseUp {
                // Tıklama: bırakma kuyruğun başına geri konur, basma tabloya iletilir.
                NSApp.postEvent(next, atStart: true)
                return event
            }
            if hypot(next.locationInWindow.x - event.locationInWindow.x, next.locationInWindow.y - event.locationInWindow.y) >= 4 {
                beginDrag(entries, from: remote, table: table, event: event)
                return nil
            }
        }
        return event
    }

    private func beginDrag(_ entries: [RemoteEntry], from remote: RemoteConnection, table: NSTableView, event: NSEvent) {
        let origin = table.convert(event.locationInWindow, from: nil)
        let items = entries.enumerated().map { index, entry in
            let type = entry.isDirectory ? UTType.folder : (UTType(filenameExtension: (entry.name as NSString).pathExtension) ?? .data)
            let provider = RemoteFilePromise(entry: entry, remote: remote, fileType: type.identifier, delegate: self)
            let item = NSDraggingItem(pasteboardWriter: provider)
            let icon = NSWorkspace.shared.icon(for: type)
            icon.size = NSSize(width: 32, height: 32)
            item.setDraggingFrame(NSRect(x: origin.x - 16 + CGFloat(index * 6), y: origin.y - 16 - CGFloat(index * 6), width: 32, height: 32),
                                  contents: icon)
            return item
        }
        table.beginDraggingSession(with: items, event: event, source: self)
    }
}

/// Sürüklenen uzak öğe: Finder'a önerilen ad ve indirilecek öğe.
nonisolated final class RemoteFilePromise: NSFilePromiseProvider {
    let entry: RemoteEntry
    let remote: RemoteConnection

    init(entry: RemoteEntry, remote: RemoteConnection, fileType: String, delegate: NSFilePromiseProviderDelegate) {
        self.entry = entry
        self.remote = remote
        super.init()
        self.fileType = fileType
        self.delegate = delegate
    }
}

extension RemoteDragOut: NSDraggingSource {
    nonisolated func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        // Yalnızca uygulamanın dışına (Finder); pencereye geri bırakmak yükleme sayılmaz.
        context == .outsideApplication ? .copy : []
    }
}

extension RemoteDragOut: NSFilePromiseProviderDelegate {
    nonisolated func filePromiseProvider(_ provider: NSFilePromiseProvider, fileNameForType fileType: String) -> String {
        guard let promise = provider as? RemoteFilePromise else { return "download" }
        return UniqueName.sanitized(promise.entry.name)
    }

    nonisolated func operationQueue(for provider: NSFilePromiseProvider) -> OperationQueue { .main }

    /// Finder bırakılan yeri verdi: indirme aktarım listesine eklenir; söz hemen tamamlanır, dosya aktarım bitince oluşur.
    nonisolated func filePromiseProvider(_ provider: NSFilePromiseProvider, writePromiseTo url: URL,
                                         completionHandler: @escaping (Error?) -> Void) {
        guard let promise = provider as? RemoteFilePromise else {
            completionHandler(CocoaError(.fileWriteUnknown))
            return
        }
        let entry = promise.entry
        let remote = promise.remote
        Task { @MainActor [weak self] in self?.model?.downloadPromised(entry, from: remote, to: url) }
        completionHandler(nil)
    }
}
