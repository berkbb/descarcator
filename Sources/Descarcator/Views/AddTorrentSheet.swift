// SPDX-License-Identifier: GPL-3.0-only
import DescarcatorCore
import SwiftUI

/// Torrent ekleme penceresi (madde 23): sıradaki her .torrent dosyası ve magnet bağlantısı için hedef klasör, dosya seçimi
/// ve öncelikleri (yalnızca .torrent dosyalarında; magnetin dosya listesi eklendikten sonra gelir) ve "Hemen başlat".
/// Sabit genişlikli bir sayfadır; dosya listesi ekran yüksekliğine göre sınırlanır ve kendi içinde kaydırılır.
/// Torrentin adı klasörde kullanılıyorsa (.torrent dosyası) çakışma ve seçenekleri satır içinde gösterilir: ikisini de tut
/// (varsayılan, yeni adıyla), atla, var olan veriyi kullan, yerine koy (ikinci onayla, var olan öğe Çöp Sepeti'ne). Magnette
/// dosya listesi sonra geldiğinden seçim önceden yapılır.
struct AddTorrentSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(AppSettings.self) private var settings
    @Environment(\.sheetScreenHeight) private var screenHeight
    @State private var isAdding = false
    @State private var confirmsReplace = false
    /// Madde 139: torrentin ayrıntıları (kapalı başlar; açılınca dosya listesi o kadar kısalır).
    @State private var showsDetails = false

    static let width: CGFloat = 620
    /// Açık ayrıntılar bölümünün en çok yüksekliği (başlığı ve kendi içinde kayan satırları).
    static let detailsHeight: CGFloat = 170
    /// Kapalı ayrıntılar satırı ve boşluğu (.torrent dosyalarında).
    static let detailsRowHeight: CGFloat = 34
    /// Sayfada dosya listesinin dışında kalan bölümler için ayrılan yükseklik (başlık, klasör, seçenekler, düğmeler,
    /// boşluklar, pencere çerçevesi).
    static let chromeHeight: CGFloat = 330
    static let listHeight: CGFloat = 300
    /// Ad çakışması bölümü için ayrılan ek yükseklik; o varken dosya listesi daha kısa olabilir.
    static let conflictHeight: CGFloat = 150
    /// Şifrelenmemiş disk notu (madde 453) için ayrılan ek yükseklik.
    static let diskNoteHeight: CGFloat = 40

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if let item = model.currentPendingTorrent {
                header(item)
                if case .file(_, _, let info) = item.source {
                    AddTorrentDetails(info: info, isExpanded: $showsDetails, settings: settings)
                }
                destination(item)
                if item.isMagnet {
                    Text(settings.t(.addTorrentMagnetNote))
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .lineLimit(6)
                    magnetNameChoice(item)
                } else {
                    if let conflict = item.conflict { conflictSection(item, conflict) }
                    files(item)
                }
                // Etiket (madde 21) "Hemen başlat"la aynı satırdadır: pencerenin yüksekliği değişmez.
                HStack {
                    Toggle(settings.t(.addTorrentStartNow), isOn: Binding(
                        get: { item.startNow },
                        set: { value in model.updateCurrentPendingTorrent { $0.startNow = value } }
                    ))
                    .accessibilityIdentifier("descarcator.addTorrent.startNow")
                    Spacer(minLength: 12)
                    LabelPicker(labels: model.allLabels, selection: Binding(get: { item.label }, set: { model.choosePendingLabel($0) }),
                                settings: settings)
                        .accessibilityIdentifier("descarcator.addTorrent.label")
                }
                buttons(item)
            }
        }
        .padding(20)
        .frame(width: Self.width)
        .alert(settings.t(.sameNameConfirmTitle, 1), isPresented: $confirmsReplace) {
            Button(settings.t(.uploadReplaceButton), role: .destructive) { add(replaceConfirmed: true) }
            Button(settings.t(.buttonCancel), role: .cancel) {}
        } message: {
            Text(settings.t(.sameNameReplaceLocal))
        }
    }

    private func add(replaceConfirmed: Bool = false) {
        isAdding = true
        Task {
            await model.addCurrentPendingTorrent(replaceConfirmed: replaceConfirmed)
            isAdding = false
        }
    }

    private func nameChoiceBinding(_ item: PendingTorrent) -> Binding<TorrentNameChoice> {
        Binding(get: { item.nameChoice }, set: { value in model.updateCurrentPendingTorrent { $0.nameChoice = value } })
    }

    private func choiceTitle(_ choice: TorrentNameChoice, item: PendingTorrent) -> String {
        switch choice {
        case .keepBoth: settings.t(.addTorrentKeepBoth, OpenSafety.visibleName(item.keptBothName ?? item.displayName))
        case .skip: settings.t(.addTorrentNameSkip)
        case .useExisting: settings.t(.addTorrentUseExisting)
        case .replace: settings.t(.sameNameReplaceLocal)
        }
    }

    /// Ad klasörde kullanılıyor: ne olduğu ve seçenekler (sayfanın genişliği sabittir, metinler sarılabilir).
    private func conflictSection(_ item: PendingTorrent, _ conflict: TorrentNameConflict) -> some View {
        let name = OpenSafety.visibleName(conflict.name)
        return VStack(alignment: .leading, spacing: 8) {
            Label(conflict.isFile ? settings.t(.addTorrentNameInUse, name)
                  : settings.t(.addTorrentNameInUseFiles, name, conflict.existingFiles, conflict.totalFiles),
                  systemImage: "exclamationmark.triangle")
                .foregroundStyle(.orange)
                .lineLimit(3)
                .fixedSize(horizontal: false, vertical: true)
            Picker(settings.t(.sameNameTitle), selection: nameChoiceBinding(item)) {
                ForEach(item.nameChoices, id: \.self) { choice in
                    Text(choiceTitle(choice, item: item))
                        .lineLimit(2)
                        .truncationMode(.middle)
                        .fixedSize(horizontal: false, vertical: true)
                        .tag(choice)
                }
            }
            .pickerStyle(.radioGroup)
            .labelsHidden()
            .accessibilityIdentifier("descarcator.addTorrent.nameChoice")
        }
        .font(.callout)
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.quaternary.opacity(0.4), in: .rect(cornerRadius: 8))
    }

    /// Magnet: dosya listesi eklendikten sonra gelir; ad kullanılıyorsa ne yapılacağı önceden seçilir.
    private func magnetNameChoice(_ item: PendingTorrent) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(settings.t(.addTorrentMagnetNameLabel))
                .foregroundStyle(.secondary)
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
            Picker(settings.t(.addTorrentMagnetNameLabel), selection: nameChoiceBinding(item)) {
                Text(settings.t(.torrentNameKeepBothShort)).tag(TorrentNameChoice.keepBoth)
                Text(settings.t(.torrentNameSkipShort)).tag(TorrentNameChoice.skip)
                Text(settings.t(.torrentNameUseExistingShort)).tag(TorrentNameChoice.useExisting)
            }
            .labelsHidden()
            .fixedSize()
            .accessibilityIdentifier("descarcator.addTorrent.nameChoice")
        }
        .font(.callout)
    }

    private func header(_ item: PendingTorrent) -> some View {
        HStack(spacing: 10) {
            Image(systemName: item.isMagnet ? "link" : "doc.badge.plus")
                .font(.title2)
                .foregroundStyle(.tint)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                HStack(alignment: .firstTextBaseline) {
                    Text(settings.t(.addTorrentTitle)).font(.headline)
                    Spacer()
                    if let count = model.addTorrentRequest?.items.count, count > 1 {
                        Text(settings.t(.addTorrentQueue, 1, count))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                Text(OpenSafety.visibleName(item.displayName))
                    .font(.callout)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .help(OpenSafety.visibleName(item.displayName))
                if case .file(_, _, let info) = item.source {
                    Text(settings.t(.addTorrentFilesSummary, info.files.count, settings.bytes(info.totalSize))
                         + (info.isPrivate ? "  " + settings.t(.addTorrentPrivate) : ""))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
            }
        }
    }

    private func destination(_ item: PendingTorrent) -> some View {
        let diskNote = model.diskEncryptionNote(for: item.destination.path)
        return VStack(alignment: .leading, spacing: 6) {
            destinationRow(item)
                // Madde 453: klasörün diski ana aktörün dışında okunur (madde 83: adı ve boş alanı da).
                .task(id: item.destination.path) {
                    await model.refreshDiskEncryption(for: item.destination.path)
                    await model.refreshFolderSpace(for: item.destination.path)
                }
            // Madde 83: seçili dosyalar (magnette boyut bilinmez) madde 67'nin payıyla sığmıyorsa uyarı.
            if let space = model.folderSpace(for: item.destination.path) {
                FolderSpaceNote(space: space, needed: item.isMagnet ? nil : item.selectedSize, settings: settings,
                                identifier: "descarcator.addTorrent.freeSpace")
            }
            if diskNote != .none {
                DiskEncryptionNoteView(note: diskNote, settings: settings, identifier: "descarcator.addTorrent.diskEncryption")
            }
        }
    }

    private func destinationRow(_ item: PendingTorrent) -> some View {
        HStack {
            Text(settings.t(.addLinksDestination))
                .foregroundStyle(.secondary)
            Text(OpenSafety.visibleName(item.destination.path))
                .lineLimit(1)
                .truncationMode(.head)
                .help(item.destination.path)
            if let hint = folderRuleHint(item) {
                FolderRuleTag(text: hint.tag, help: hint.help)
                    .accessibilityIdentifier("descarcator.addTorrent.folderRule")
            }
            Spacer()
            RecentFoldersMenu(settings: settings, current: item.destination, identifier: "descarcator.addTorrent.recentFolders") { chosen in
                model.updateCurrentPendingTorrent {
                    $0.automaticFolder = nil
                    $0.destination = chosen
                }
            }
            Button(settings.t(.buttonChoose)) {
                if let chosen = TorrentPanels.chooseFolder(settings: settings, current: item.destination) {
                    model.updateCurrentPendingTorrent {
                        // Seçilen klasör kurallardan önce gelir (madde 71).
                        $0.automaticFolder = nil
                        $0.destination = chosen
                    }
                    settings.recentDownloadFolders.record(chosen)
                }
            }
            .accessibilityIdentifier("descarcator.addTorrent.chooseFolder")
        }
        .font(.callout)
    }

    /// Klasörü seçen kural (.torrent dosyası) ya da magnette kuralların dosya listesi gelince seçeceği (madde 71).
    private func folderRuleHint(_ item: PendingTorrent) -> (tag: String, help: String)? {
        if let rule = item.folderRule {
            let title = model.folderRuleTitle(rule)
            return (settings.t(.addFolderRuleTag, title), settings.t(.addFolderRuleHelpOne, title, OpenSafety.visibleName(rule.folder)))
        }
        guard item.isMagnet, item.automaticFolder != nil, !settings.activeFolderRules.isEmpty else { return nil }
        return (settings.t(.addFolderRuleTagLater), settings.t(.addFolderRuleHelpLater))
    }

    private func files(_ item: PendingTorrent) -> some View {
        let conflict = item.conflict != nil
        let height = min(Self.listHeight, SheetHeight.limit(screenHeight: screenHeight,
                                                            chrome: Self.chromeHeight + (conflict ? Self.conflictHeight : 0)
                                                                + (model.diskEncryptionNote(for: item.destination.path) != .none ? Self.diskNoteHeight : 0)
                                                                + (model.folderSpace(for: item.destination.path) == nil ? 0 : FolderSpaceNote.height)
                                                                + (item.isMagnet ? 0 : Self.detailsRowHeight) + (showsDetails ? Self.detailsHeight : 0),
                                                            minimum: conflict ? 60 : 120))
        let chosen = item.wanted.filter { $0 }.count
        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(settings.t(.addTorrentSelected, chosen, settings.bytes(item.selectedSize)))
                    .font(.caption)
                    .foregroundStyle(chosen == 0 ? AnyShapeStyle(.orange) : AnyShapeStyle(.secondary))
                    .lineLimit(1)
                Spacer()
                Button(settings.t(.filesSelectAll)) { model.updateCurrentPendingTorrent { $0.wanted = $0.wanted.map { _ in true } } }
                    .disabled(chosen == item.wanted.count)
                    .accessibilityIdentifier("descarcator.addTorrent.selectAll")
                Button(settings.t(.addTorrentDeselectAll)) { model.updateCurrentPendingTorrent { $0.wanted = $0.wanted.map { _ in false } } }
                    .disabled(chosen == 0)
                    .accessibilityIdentifier("descarcator.addTorrent.deselectAll")
            }
            .controlSize(.small)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 6) {
                    ForEach(Array(item.files.enumerated()), id: \.offset) { index, file in
                        fileRow(file, index: index, item: item)
                    }
                }
                .padding(.vertical, 6)
                .padding(.horizontal, 8)
            }
            .frame(height: height)
            .background(Color(nsColor: .textBackgroundColor), in: .rect(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(.separator))
        }
    }

    private func fileRow(_ file: TorrentMetainfo.File, index: Int, item: PendingTorrent) -> some View {
        let wanted = item.wanted[safe: index] ?? true
        let priority = item.priorities[safe: index] ?? .normal
        return HStack(spacing: 8) {
            Toggle(settings.t(.fileDownloadToggle), isOn: Binding(
                get: { wanted },
                set: { value in model.updateCurrentPendingTorrent { if $0.wanted.indices.contains(index) { $0.wanted[index] = value } } }
            ))
            .toggleStyle(.checkbox)
            .labelsHidden()
            .accessibilityIdentifier("descarcator.addTorrent.file")
            Text(OpenSafety.visibleName(file.path))
                .lineLimit(1)
                .truncationMode(.middle)
                .foregroundStyle(wanted ? .primary : .tertiary)
                .help(OpenSafety.visibleName(file.path))
                .frame(maxWidth: .infinity, alignment: .leading)
            Text(settings.bytes(file.length))
                .font(.caption)
                .foregroundStyle(.secondary)
                .monospacedDigit()
                .lineLimit(1)
            Picker(settings.t(.filePriority), selection: Binding(
                get: { priority },
                set: { value in model.updateCurrentPendingTorrent { if $0.priorities.indices.contains(index) { $0.priorities[index] = value } } }
            )) {
                ForEach(TorrentPriority.menuOrder, id: \.self) { Text(settings.t($0.titleKey)).tag($0) }
            }
            .labelsHidden()
            .frame(width: 110)
            .help(settings.t(.filePriorityHelp, settings.t(priority.titleKey)))
        }
        .font(.callout)
    }

    private func buttons(_ item: PendingTorrent) -> some View {
        HStack {
            // FAT32 hedefi (madde 82): 4 GiB'tan büyük dosyalar indirilmez; tek dosyalık torrent hiç eklenmez.
            let tooLarge = item.tooLargeFiles.count
            if tooLarge > 0 {
                let note = item.files.count == 1 ? settings.t(.addTorrentTooLargeOne) : settings.t(.addTorrentTooLargeSome, tooLarge)
                Label(note, systemImage: "exclamationmark.triangle")
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .lineLimit(2)
                    .help(note)
                    .accessibilityIdentifier("descarcator.addTorrent.tooLarge")
            } else if !item.canAdd {
                Label(settings.t(.addTorrentNoFiles), systemImage: "exclamationmark.triangle")
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .lineLimit(2)
            }
            if isAdding { ProgressView().controlSize(.small) }
            Spacer()
            Button(settings.t(.buttonCancel), role: .cancel) { model.cancelAddTorrents() }
                .keyboardShortcut(.cancelAction)
                .accessibilityIdentifier("descarcator.addTorrent.cancel")
            if (model.addTorrentRequest?.items.count ?? 0) > 1 {
                Button(settings.t(.addTorrentSkip)) { model.skipCurrentPendingTorrent() }
                    .accessibilityIdentifier("descarcator.addTorrent.skip")
            }
            if item.conflict != nil, item.nameChoice == .replace {
                Button(settings.t(.sameNameReplaceButton), role: .destructive) { confirmsReplace = true }
                    .keyboardShortcut(.defaultAction)
                    .disabled(!item.canAdd || isAdding || model.engineStates[.transmission]?.isRunning != true)
                    .accessibilityIdentifier("descarcator.addTorrent.replace")
            } else {
                Button(settings.t(.addTorrentAdd)) { add() }
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(.glassProminent)
                    .disabled(!item.canAdd || isAdding || model.engineStates[.transmission]?.isRunning != true)
                    .accessibilityIdentifier("descarcator.addTorrent.add")
            }
        }
    }
}

/// .torrent dosyasının ayrıntıları (madde 139): parçalar, oluşturulma, oluşturan, bilgi özeti, yorum, izleyiciler ve web
/// kaynakları, Hızlı Bakış önizlemesi gibi (`TorrentPreview`: adresler `AddressMask`'ten, adlar ve yorum
/// `OpenSafety.visibleName`'den geçmiştir). Kapalı başlar; açılınca satırlar sayfanın sabit genişliğinde, kendi içinde kayar.
struct AddTorrentDetails: View {
    let info: TorrentMetainfo
    @Binding var isExpanded: Bool
    let settings: AppSettings

    var body: some View {
        DisclosureGroup(isExpanded: $isExpanded) {
            if isExpanded {
                ScrollView {
                    rows(TorrentPreview(info))
                        .padding(.vertical, 4)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxHeight: AddTorrentSheet.detailsHeight - 30)
            }
        } label: {
            Text(settings.t(.addTorrentDetails))
                .font(.callout)
        }
        .accessibilityIdentifier("descarcator.addTorrent.details")
    }

    private func rows(_ torrent: TorrentPreview) -> some View {
        Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 10, verticalSpacing: 6) {
            if let count = torrent.pieceCount, let length = torrent.pieceLength {
                row(.qlPieces, settings.t(.qlPiecesValue, count.formatted(.number.locale(settings.locale)), settings.bytes(length)))
            }
            if let date = torrent.createdAt { row(.qlCreated, settings.date(date)) }
            if let creator = torrent.creator { row(.qlCreatedBy, creator) }
            if let hash = torrent.infoHash { row(.qlInfoHash, hash, monospaced: true) }
            if let comment = torrent.comment { row(.qlComment, comment, lineLimit: 6) }
            row(.qlTrackers, addresses(torrent.trackers) ?? settings.t(.trackersNone), lineLimit: nil)
            if let seeds = addresses(torrent.webSeeds) { row(.qlWebSeeds, seeds, lineLimit: nil) }
            if torrent.trackers.hidesSomething || torrent.webSeeds.hidesSomething {
                GridRow {
                    Color.clear.frame(width: 1, height: 1)
                    Text(settings.t(.qlAddressesHidden))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .font(.callout)
    }

    /// Adresler satır satır; gösterilmeyenlerin sayısı sonda.
    private func addresses(_ list: AddressList) -> String? {
        guard !list.isEmpty else { return nil }
        return (list.shown + (list.more > 0 ? [settings.t(.qlMore, list.more)] : [])).joined(separator: "\n")
    }

    private func row(_ key: LKey, _ value: String, lineLimit: Int? = 2, monospaced: Bool = false) -> some View {
        GridRow {
            Text(settings.t(key))
                .foregroundStyle(.secondary)
                .gridColumnAlignment(.trailing)
            Text(value)
                .font(monospaced ? .caption.monospaced() : .callout)
                .textSelection(.enabled)
                .lineLimit(lineLimit)
                .truncationMode(.middle)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}
