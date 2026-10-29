// SPDX-License-Identifier: GPL-3.0-or-later
import AppKit
import DescarcatorShared
import QuickLookUI
import SwiftUI

/// Finder'ın Hızlı Bakış'ı .torrent, .metalink ya da .meta4 dosyasında Boşluk'a basılınca bu denetleyiciyi açar (madde 123;
/// Info.plist `NSExtensionPrincipalClass`). Dosya süreç içinde, ana iş parçacığının dışında okunur (kum havuzu alt süreç
/// başlatmayı ve ağı yasaklar); okunamayan dosya için kısa bir "önizlenemiyor" görünümü gösterilir ve Hızlı Bakış'a hata
/// dönülmez.
@objc(DescarcatorPreviewViewController)
final class PreviewViewController: NSViewController, QLPreviewingController {
    /// Metinler; testler kendi tablolarını ve dillerini verir.
    var strings = PreviewStrings()

    override func loadView() {
        view = NSView(frame: NSRect(origin: .zero, size: QuickLookPreviewView.preferredSize))
        preferredContentSize = QuickLookPreviewView.preferredSize
    }

    func preparePreviewOfFile(at url: URL) async throws {
        let accessing = url.startAccessingSecurityScopedResource()
        defer { if accessing { url.stopAccessingSecurityScopedResource() } }
        let content = await Task.detached(priority: .userInitiated) { QuickLookPreview.load(url) }.value
        present(content, fileName: url.lastPathComponent)
    }

    func present(_ content: QuickLookPreview.Content, fileName: String) {
        view.subviews.forEach { $0.removeFromSuperview() }
        let hosting = NSHostingView(rootView: QuickLookPreviewView(content: content, fileName: fileName, strings: strings))
        // Görünüm Hızlı Bakış penceresinin boyutunu kısıtlamaz; hangi boyut verilirse ona uyar (varsayılan ve tam ekran).
        hosting.sizingOptions = []
        hosting.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(hosting)
        NSLayoutConstraint.activate([
            hosting.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            hosting.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            hosting.topAnchor.constraint(equalTo: view.topAnchor),
            hosting.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])
    }
}
