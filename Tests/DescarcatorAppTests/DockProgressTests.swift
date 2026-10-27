// SPDX-License-Identifier: GPL-3.0-or-later
import AppKit
import SwiftUI
import Testing
import UserNotifications
@testable import Descarcator

/// Dock simgesinin yerine geçen sahte yüzey: kaç kez çizildiğini sayar.
private final class FakeDockTile: DockTileSurface {
    let size = NSSize(width: 128, height: 128)
    var badgeLabel: String?
    var contentView: NSView?
    var displays = 0
    func display() { displays += 1 }
}

@MainActor
struct DockProgressTests {
    @Test func showsBarAndSpeedsWhileActiveAndClearsThemWhenIdle() throws {
        let tile = FakeDockTile()
        let dock = DockProgress(tile: tile)
        dock.update(fraction: nil, active: false, enabled: true)
        #expect(tile.badgeLabel == nil && tile.contentView == nil)
        dock.update(fraction: 0.006, active: true, enabled: true, downloadSpeed: "↓ 7,4 MB/sn", uploadSpeed: "↑ 200 kB/sn")
        #expect(tile.badgeLabel == nil, "sayı rozeti yok")
        let view = try #require(tile.contentView as? DockTileView)
        #expect(view.state == DockTileState(showsBar: true, percent: 1, downloadSpeed: "↓ 7,4 MB/sn", uploadSpeed: "↑ 200 kB/sn"))
        dock.update(fraction: 0.006, active: false, enabled: true)
        #expect(tile.badgeLabel == nil && tile.contentView == nil)
    }

    /// Gönderim sürerken (etkin aktarım yok) yalnızca yükleme hızı gösterilir; çubuk ve rozet yoktur.
    @Test func seedingShowsOnlyTheUploadSpeed() throws {
        let tile = FakeDockTile()
        DockProgress(tile: tile).update(fraction: nil, active: false, enabled: true, uploadSpeed: "↑ 1,2 MB/sn")
        #expect(tile.badgeLabel == nil)
        let view = try #require(tile.contentView as? DockTileView)
        #expect(!view.state.showsBar && view.state.downloadSpeed == nil && view.state.uploadSpeed == "↑ 1,2 MB/sn")
    }

    @Test func turnedOffShowsNothing() {
        let tile = FakeDockTile()
        DockProgress(tile: tile).update(fraction: 0.5, active: true, enabled: false, downloadSpeed: "↓ 1 MB/sn")
        #expect(tile.badgeLabel == nil && tile.contentView == nil)
    }

    @Test func redrawsOnlyWhenSomethingVisibleChanges() {
        let tile = FakeDockTile()
        let dock = DockProgress(tile: tile)
        for _ in 0..<5 { dock.update(fraction: 0.006, active: true, enabled: true, downloadSpeed: "↓ 7,4 MB/sn") }
        #expect(tile.displays == 1)
        dock.update(fraction: 0.006, active: true, enabled: true, downloadSpeed: "↓ 7,5 MB/sn")
        #expect(tile.displays == 2)
    }

    /// Bildirimlere kaydolmuş uygulamanın Dock rozeti ve simge içeriği yalnızca simge göstergesi izniyle görünür
    /// (2026-10-27 elle denemesi): izin isteği rozeti de içermelidir.
    @Test func notificationPermissionIncludesTheBadge() {
        #expect(AppModel.notificationOptions.contains(.badge))
        #expect(AppModel.notificationOptions.contains(.alert) && AppModel.notificationOptions.contains(.sound))
    }

    /// Çubuk ve kutucuklar gerçekten çizilir: parlak yeşil dolgu altta, %0'da bile yuvarlak uç; hız kutucuğu üstte.
    @Test func drawsABrightBarAndSpeedPills() throws {
        func render(_ state: DockTileState) throws -> NSBitmapImageRep {
            let view = DockTileView(frame: NSRect(x: 0, y: 0, width: 128, height: 128))
            view.state = state
            let rep = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
            view.cacheDisplay(in: view.bounds, to: rep)
            return rep
        }
        func isBrightGreen(_ color: NSColor?) -> Bool {
            guard let color = color?.usingColorSpace(.sRGB) else { return false }
            return color.greenComponent > 0.8 && color.redComponent < 0.8 && color.blueComponent < 0.6
        }
        let scale = { (rep: NSBitmapImageRep) in CGFloat(rep.pixelsWide) / 128 }
        // Bitmap y ekseni yukarıdan aşağıdır: çubuk 8–30 pt'de (aşağıdan), ortası yukarıdan 109 pt.
        let empty = try render(DockTileState(showsBar: true, percent: 0))
        let barY = Int(109 * scale(empty))
        #expect(isBrightGreen(empty.colorAt(x: Int(18 * scale(empty)), y: barY)), "%0'da yuvarlak dolgu ucu")
        #expect(!isBrightGreen(empty.colorAt(x: Int(100 * scale(empty)), y: barY)))
        let half = try render(DockTileState(showsBar: true, percent: 50, downloadSpeed: "↓ 7,4 MB/sn"))
        #expect(isBrightGreen(half.colorAt(x: Int(50 * scale(half)), y: barY)))
        #expect(!isBrightGreen(half.colorAt(x: Int(100 * scale(half)), y: barY)))
        // İndirme kutucuğu çubuğun üstünde (34–58 pt aşağıdan): kenarı yeşil, içi koyu.
        let pillCenterY = Int((128 - 46) * scale(half))
        let inside = try #require(half.colorAt(x: Int(10 * scale(half)), y: pillCenterY)?.usingColorSpace(.sRGB))
        #expect(inside.brightnessComponent < 0.35)
        // İki kutucukla bile simgenin üst kısmı (yukarıdan 40 pt) açık kalır: orada simge kendisidir.
        let both = try render(DockTileState(showsBar: true, percent: 50, downloadSpeed: "↓ 16,8 MB/sn", uploadSpeed: "↑ 270 kB/sn"))
        let plain = try render(DockTileState(showsBar: false, percent: nil, downloadSpeed: nil, uploadSpeed: "↑"))
        for y in stride(from: 0, to: Int(40 * scale(both)), by: 4) {
            #expect(both.colorAt(x: Int(110 * scale(both)), y: y) == plain.colorAt(x: Int(110 * scale(plain)), y: y))
        }
    }

    /// Menü çubuğu etiketi simgeyi ve hızları tek bir şablon resimde çizer (simge metne gömülünce menü çubuğunda düşüyordu).
    @Test func menuBarLabelDrawsTheSymbolAndTheSpeedsAsOneTemplateImage() throws {
        let symbolOnly = try #require(MenuBarLabel.render(symbol: Image(systemName: "arrow.down.circle.fill"), text: ""))
        let image = try #require(MenuBarLabel.render(symbol: Image(systemName: "arrow.down.circle.fill"), text: "↓ 11,5 MB/sn  ↑ 270 kB/sn"))
        #expect(image.isTemplate)
        #expect(image.size.width > symbolOnly.size.width + 60)
        #expect(image.size.height <= 24)
    }
}
