// SPDX-License-Identifier: GPL-3.0-or-later
import DescarcatorShared
import SwiftUI

/// Finder'da Boşluk'a basınca gösterilen önizleme (madde 123): .torrent ve Metalink dosyalarının bilgisi ve dosya listesi.
/// Bütün içerik tek bir kaydırma alanındadır (Finder'ın varsayılan önizleme boyutunda da tam ekranda da), satırlar tek
/// satırlıktır ve kısaltılır; renkler sistemin anlamsal renkleridir (açık ve koyu görünüm).
struct QuickLookPreviewView: View {
    let content: QuickLookPreview.Content
    /// Önizlenen dosyanın adı (okunamayan dosyada gösterilir).
    let fileName: String
    let strings: PreviewStrings

    /// Finder'ın önizleme penceresine önerilen boyut.
    static let preferredSize = CGSize(width: 720, height: 540)
    /// Dosya listesinde girintinin en çok düzeyi (çok derin klasörler dar pencerede adı itmesin).
    static let maxIndentLevels = 10

    var body: some View {
        Group {
            switch content {
            case .torrent, .metalink:
                ScrollView(.vertical) { column }
            case .failure(let failure):
                PreviewFailureView(failure: failure, fileName: fileName, strings: strings)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Color(nsColor: .textBackgroundColor))
        .environment(\.locale, strings.locale)
    }

    /// Okunur satır uzunluğu için sütunun en çok genişliği (tam ekranda sütun ortalanır).
    static let maxColumnWidth: CGFloat = 1_000

    /// Kaydırma alanının içindeki sütun; satırlar tembel çizilir.
    var column: some View {
        LazyVStack(alignment: .leading, spacing: Self.rowSpacing) { sections }
            .padding(.horizontal, Self.horizontalPadding)
            .padding(.vertical, 18)
            .frame(maxWidth: Self.maxColumnWidth, alignment: .leading)
            .frame(maxWidth: .infinity)
    }

    /// Satırlar arası boşluk: dosya satırları tembel yığının doğrudan öğeleridir; bölümler kendi üst boşluklarını taşır.
    static let rowSpacing: CGFloat = 3
    static let horizontalPadding: CGFloat = 20

    @ViewBuilder var sections: some View {
        switch content {
        case .torrent(let torrent): TorrentPreviewSections(torrent: torrent, strings: strings)
        case .metalink(let metalink): MetalinkPreviewSections(metalink: metalink, strings: strings)
        case .failure: EmptyView()
        }
    }

    /// Düzen testlerinin genişliğini ölçtüğü içerik: aynı bölümler, çerçevesiz bir `VStack`'te. `LazyVStack`, kaydırma alanı
    /// ve esnek çerçeveler kendilerine önerilen genişliği bildirir ve fazla geniş bir satırı gizlerdi (ölçüldü: 2 000
    /// noktalık bir satır 420 noktalık önerinin içinde 420 bildirildi; `VStack` 2 048 bildirdi).
    @ViewBuilder var measuredContent: some View {
        switch content {
        case .failure(let failure):
            PreviewFailureView(failure: failure, fileName: fileName, strings: strings).stack
        case .torrent, .metalink:
            VStack(alignment: .leading, spacing: Self.rowSpacing) { sections }
                .padding(.horizontal, Self.horizontalPadding)
        }
    }
}

// MARK: - Torrent

struct TorrentPreviewSections: View {
    let torrent: TorrentPreview
    let strings: PreviewStrings

    var body: some View {
        PreviewHeader(symbol: "point.3.filled.connected.trianglepath.dotted", title: torrent.name, strings: strings,
                      subtitle: [strings.t(.qlKindTorrent), strings.bytes(torrent.totalSize), strings.t(.qlFileCount, torrent.fileCount)],
                      badge: torrent.isPrivate ? strings.t(.qlPrivate) : nil)
        if torrent.hasDeceptiveNames { PreviewWarning(text: strings.t(.qlDeceptiveNames)) }
        PreviewDetails(rows: detailRows)
        PreviewAddresses(title: strings.t(.qlTrackers), list: torrent.trackers, emptyText: strings.t(.trackersNone), strings: strings)
        if !torrent.webSeeds.isEmpty {
            PreviewAddresses(title: strings.t(.qlWebSeeds), list: torrent.webSeeds, emptyText: nil, strings: strings)
        }
        if torrent.trackers.hidesSomething || torrent.webSeeds.hidesSomething {
            PreviewNote(text: strings.t(.qlAddressesHidden))
        }
        PreviewFiles(files: torrent.files, strings: strings)
    }

    private var detailRows: [PreviewDetails.Row] {
        var rows: [PreviewDetails.Row] = []
        if let count = torrent.pieceCount, let length = torrent.pieceLength {
            rows.append(.init(label: strings.t(.qlPieces), value: strings.t(.qlPiecesValue, strings.number(count), strings.bytes(length))))
        }
        if let date = torrent.createdAt { rows.append(.init(label: strings.t(.qlCreated), value: strings.date(date))) }
        if let creator = torrent.creator { rows.append(.init(label: strings.t(.qlCreatedBy), value: creator)) }
        if let hash = torrent.infoHash { rows.append(.init(label: strings.t(.qlInfoHash), value: hash, monospaced: true)) }
        if let comment = torrent.comment { rows.append(.init(label: strings.t(.qlComment), value: comment, multiline: true)) }
        return rows
    }
}

// MARK: - Metalink

struct MetalinkPreviewSections: View {
    let metalink: MetalinkPreview
    let strings: PreviewStrings

    var body: some View {
        PreviewHeader(symbol: "link", title: metalink.title, strings: strings, subtitle: subtitle, badge: nil)
        if metalink.hasDeceptiveNames { PreviewWarning(text: strings.t(.qlDeceptiveNames)) }
        PreviewDetails(rows: detailRows)
        if metalink.origin?.hidesSomething == true { PreviewNote(text: strings.t(.qlAddressesHidden)) }
        PreviewFiles(files: metalink.files, strings: strings)
    }

    private var subtitle: [String] {
        var parts = [metalink.version.map { strings.t(.qlKindMetalinkVersion, $0) } ?? strings.t(.qlKindMetalink)]
        if let size = metalink.totalSize { parts.append(strings.bytes(size)) }
        parts.append(strings.t(.qlFileCount, metalink.fileCount))
        if metalink.unknownSizes > 0 { parts.append(strings.t(.qlUnknownSizes, metalink.unknownSizes)) }
        return parts
    }

    private var detailRows: [PreviewDetails.Row] {
        var rows: [PreviewDetails.Row] = []
        if !metalink.hashTypes.isEmpty {
            rows.append(.init(label: strings.t(.qlChecksums), value: metalink.hashTypes.map { $0.uppercased() }.joined(separator: ", ")))
        }
        if let published = metalink.published { rows.append(.init(label: strings.t(.qlPublished), value: text(published))) }
        if let updated = metalink.updated { rows.append(.init(label: strings.t(.qlUpdated), value: text(updated))) }
        if let origin = metalink.origin { rows.append(.init(label: strings.t(.qlOrigin), value: origin.text)) }
        if let generator = metalink.generator { rows.append(.init(label: strings.t(.qlGenerator), value: generator)) }
        if let publisher = metalink.publisher { rows.append(.init(label: strings.t(.qlPublisher), value: publisher)) }
        return rows
    }

    private func text(_ date: PreviewDate) -> String {
        switch date {
        case .date(let value): strings.date(value)
        case .text(let value): value
        }
    }
}

// MARK: - Okunamayan dosya

struct PreviewFailureView: View {
    let failure: QuickLookPreview.Failure
    let fileName: String
    let strings: PreviewStrings

    var body: some View {
        stack
            .frame(maxWidth: 520)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    var stack: some View {
        VStack(spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 40))
                .foregroundStyle(.orange)
                .accessibilityHidden(true)
            Text(strings.t(.qlCannotPreview))
                .font(.title3.weight(.semibold))
                .multilineTextAlignment(.center)
            Text(message)
                .font(.callout)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            Text(QuickLookPreviewName.visible(fileName))
                .font(.caption)
                .foregroundStyle(.tertiary)
                .lineLimit(2)
                .truncationMode(.middle)
                .multilineTextAlignment(.center)
        }
        .padding(32)
    }

    private var message: String {
        switch failure {
        case .tooLarge: strings.t(.qlTooLarge, strings.bytes(Int64(TorrentMetainfo.maxFileBytes)))
        case .unreadable: strings.t(.qlUnreadable)
        case .damaged(.torrent): strings.t(.qlDamagedTorrent)
        case .damaged(.metalink): strings.t(.qlDamagedMetalink)
        }
    }
}

/// Okunamayan dosyanın adı da motorlardan gelen adlar gibi gösterilir.
enum QuickLookPreviewName {
    static func visible(_ name: String) -> String {
        OpenSafety.visibleName(String(name.prefix(QuickLookPreview.maxNameLength)))
    }
}

// MARK: - Parçalar

struct PreviewHeader: View {
    let symbol: String
    let title: String
    let strings: PreviewStrings
    let subtitle: [String]
    let badge: String?

    var body: some View {
        HStack(alignment: .top, spacing: 14) {
            Image(systemName: symbol)
                .font(.system(size: 30, weight: .regular))
                .foregroundStyle(Color.accentColor)
                .frame(width: 40, height: 40)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text(title.isEmpty ? strings.t(.unknown) : title)
                    .font(.title3.weight(.semibold))
                    .lineLimit(3)
                    .truncationMode(.middle)
                    .textSelection(.enabled)
                Text(subtitle.joined(separator: " · "))
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                if let badge {
                    Label(badge, systemImage: "lock.fill")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.orange)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(Color.orange.opacity(0.14), in: Capsule())
                        .lineLimit(1)
                }
            }
        }
    }
}

struct PreviewWarning: View {
    let text: String

    var body: some View {
        Label {
            Text(text).lineLimit(3)
        } icon: {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
        }
        .font(.callout)
        .padding(.top, 8)
    }
}

struct PreviewNote: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.caption)
            .foregroundStyle(.secondary)
            .lineLimit(3)
            .padding(.top, 4)
    }
}

/// Etiket–değer satırları (iki sütunlu ızgara).
struct PreviewDetails: View {
    struct Row: Identifiable {
        let label: String
        let value: String
        var monospaced = false
        var multiline = false
        var id: String { label }
    }

    let rows: [Row]

    var body: some View {
        if !rows.isEmpty {
            Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 12, verticalSpacing: 6) {
                ForEach(rows) { row in
                    GridRow {
                        Text(row.label)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .gridColumnAlignment(.trailing)
                        Text(row.value)
                            .font(row.monospaced ? .callout.monospaced() : .callout)
                            .lineLimit(row.multiline ? QuickLookPreview.maxCommentLines + 1 : 2)
                            .truncationMode(.middle)
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            }
            .font(.callout)
            .padding(.top, 12)
        }
    }
}

/// İzleyiciler ya da web tohumları: gizlenmiş adresler, gösterilmeyenlerin sayısı.
struct PreviewAddresses: View {
    let title: String
    let list: AddressList
    let emptyText: String?
    let strings: PreviewStrings

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.headline)
                .lineLimit(1)
            if list.isEmpty, let emptyText {
                Text(emptyText)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .lineLimit(3)
            }
            ForEach(Array(list.shown.enumerated()), id: \.offset) { _, address in
                Text(address)
                    .font(.callout.monospaced())
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .textSelection(.enabled)
            }
            if list.more > 0 {
                Text(strings.t(.qlMore, list.more))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
        .padding(.top, 12)
    }
}

/// Dosya listesi: klasörler girintili ağaç, boyutlar sağda; en çok `QuickLookPreview.maxRows` satır.
struct PreviewFiles: View {
    let files: PreviewFileList
    let strings: PreviewStrings

    var body: some View {
        Text(strings.t(.qlFiles))
            .font(.headline)
            .lineLimit(1)
            .padding(.top, 14)
            .padding(.bottom, 3)
        if files.rows.isEmpty {
            Text(strings.t(.qlNoFiles))
                .font(.callout)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        ForEach(files.rows) { row in
            PreviewFileRow(row: row, strings: strings)
        }
        if files.more > 0 {
            Text(strings.t(.qlMore, files.more))
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .padding(.top, 6)
        }
    }
}

struct PreviewFileRow: View {
    let row: PreviewFileList.Row
    let strings: PreviewStrings

    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            HStack(spacing: 6) {
                Image(systemName: row.isFolder ? "folder.fill" : "doc")
                    .foregroundStyle(row.isFolder ? Color.accentColor : Color.secondary)
                    .frame(width: 16)
                    .accessibilityHidden(true)
                Text(row.name.isEmpty ? strings.t(.unknown) : row.name)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 8)
                Text(row.size.map(strings.bytes) ?? strings.t(.unknown))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .layoutPriority(1)
            }
            if let details {
                Text(details)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .padding(.leading, 22)
            }
        }
        .font(.callout)
        .padding(.leading, CGFloat(min(row.depth, QuickLookPreviewView.maxIndentLevels)) * 14)
        .accessibilityElement(children: .combine)
    }

    /// Yalnızca Metalink dosyalarında: "SHA-256 · parçalar: SHA-1 · Yansı: 3 · ftp.example.org, mirror.example.net".
    private var details: String? {
        guard let mirrors = row.mirrorCount else { return nil }
        var parts: [String] = []
        if !row.hashTypes.isEmpty { parts.append(row.hashTypes.map { $0.uppercased() }.joined(separator: ", ")) }
        if let piece = row.pieceHashType { parts.append(strings.t(.qlPieceChecksums, piece.uppercased())) }
        parts.append(strings.t(.qlMirrors, mirrors))
        if !row.mirrorHosts.isEmpty { parts.append(row.mirrorHosts.joined(separator: ", ")) }
        return parts.joined(separator: " · ")
    }
}
