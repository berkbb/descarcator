// SPDX-License-Identifier: GPL-3.0-only
import DescarcatorCore
import SwiftUI

/// Bağlantı Ekle sayfası: her satır bir bağlantı (http, https, ftp, magnet, .torrent, .metalink). Her satırın hangi
/// motorla indirileceği eklemeden önce gösterilir. İsteğe bağlı özet (madde 69) yalnızca tek bir http, https ya da ftp
/// bağlantısı için verilir; geçersizse ya da birden çok bağlantı varsa sayfa söyler ve eklemez, boşsa hiçbir şeyi
/// engellemez. Sayfa hiçbir sunucuya bağlanmaz: bağlantılar yalnızca sınıflandırılır, Ekle'ye basılınca motorlara verilir.
/// Hizmetler menüsünden ya da tarayıcı eklentisinden gelen bağlantılar (madde 8) sayfa açıkken metnin sonuna eklenir
/// (`AddLinksDraft`); sayfa bunu ve alınmayanların sayısını söyler, Ekle sürerken gelenlerle de açık kalır.
struct AddLinksSheet: View {
    let request: AddLinksRequest
    /// Düzen testleri false verir: içerik sabit genişlik olmadan, doğal genişliğiyle ölçülür (sabit çerçeve taşan bir satırı
    /// gizlerdi).
    var fixedWidth = true
    @Environment(AppModel.self) private var model
    @Environment(AppSettings.self) private var settings
    @Environment(\.dismiss) private var dismiss
    @Environment(\.sheetScreenHeight) private var screenHeight
    @State private var directory: URL = AppSettings.systemDownloadsDirectory
    @State private var isAdding = false
    @State private var label: String?
    @State private var checksum = ""
    /// Kaynak sayfa (madde 518): isteğe bağlı `Referer` adresi; özet satırındaki düğmenin açtığı küçük pencerede yazılır
    /// (sayfanın yüksekliği değişmez: küçük ekranlarda her satır metin alanından yer alır).
    @State private var referer = ""
    @State private var showsReferer = false
    /// Klasör varsayılan klasördür: indirme klasörü kuralları (madde 71) onun yerine geçebilir.
    @State private var followsRules = false

    /// Sayfanın sabit genişliği.
    static let width: CGFloat = 600
    /// Metin alanı ve bağlantı listesi dışında kalan her şeyin (başlık, başka uygulamadan gelenlerin notu, klasör, özet,
    /// düğmeler, boşluklar) en çok yüksekliği.
    static let chromeHeight: CGFloat = 320
    /// Metin alanının yüksekliği: metin kendi içinde kayar (sınırsızken sayfa metinle büyüyordu: 30 bağlantıda 844 nk, başka
    /// bir uygulamadan gelen 1 000 bağlantıda düğmeler ekranın dışında kalırdı).
    static let editorHeight: ClosedRange<CGFloat> = 130...200
    static let listHeight: CGFloat = 110

    /// FAT32 notunun (madde 82; en çok iki satır ve boşluğu) yüksekliği: gösterildiğinde metin alanı ve liste o kadar kısalır.
    static let fatNoteHeight: CGFloat = 46
    /// Şifrelenmemiş disk notunun (madde 453; en çok iki satır ve boşluğu) yüksekliği.
    static let diskNoteHeight: CGFloat = 46
    /// Yinelenen bağlantılar satırının (madde 456; en çok iki satır, düğme ve boşluğu) yüksekliği.
    static let duplicatesNoteHeight: CGFloat = 46
    /// Numaralı kalıp satırının (madde 514; en çok iki satır, düğme ve boşluğu) yüksekliği.
    static let patternNoteHeight: CGFloat = 46
    /// Metin değiştikten sonra yinelenenler bu kadar beklenip hesaplanır (yazarken her tuşta değil).
    static let duplicatesDelay: Duration = .milliseconds(250)

    /// Küçük ekranlarda önce metin alanı, sonra liste kısalır (en az 130 ve 50 nk).
    private func heights(extraChrome: CGFloat) -> (editor: CGFloat, list: CGFloat) {
        let room = SheetHeight.limit(screenHeight: screenHeight, chrome: Self.chromeHeight + extraChrome,
                                     minimum: Self.editorHeight.lowerBound + 50)
        let list = max(50, min(Self.listHeight, room - Self.editorHeight.lowerBound))
        let editor = min(Self.editorHeight.upperBound, max(Self.editorHeight.lowerBound, room - list))
        return (editor, list)
    }

    var body: some View {
        content
            .frame(width: fixedWidth ? Self.width : nil)
            .onAppear {
                directory = request.directory
                label = request.label
                checksum = request.checksum
                followsRules = request.followsRules
                referer = request.referer
            }
    }

    /// Sayfanın içeriği, genişliği sabitlenmeden.
    private var content: some View {
        @Bindable var draft = request.draft
        let links = LinkClassifier.classify(text: draft.text)
        let supported = links.filter { $0.kind != .unsupported }
        let checksumOutcome = ChecksumInput.evaluate(checksum, links: supported)
        let refererOutcome = LinkReferer.evaluate(referer)
        let plan = model.folderRulePlan(for: supported, directory: directory, followsRules: followsRules)
        let onFat = model.destinationFileSystem(of: plan.folder) == .fat
        let diskNote = model.diskEncryptionNote(for: plan.folder.path)
        let space = model.folderSpace(for: plan.folder.path)
        let duplicates = draft.currentDuplicates
        let pattern = LinkPattern.summary(of: draft.text)
        let heights = heights(extraChrome: (onFat ? Self.fatNoteHeight : 0) + (diskNote != .none ? Self.diskNoteHeight : 0)
                              + (duplicates.isEmpty ? 0 : Self.duplicatesNoteHeight) + (pattern == nil ? 0 : Self.patternNoteHeight)
                              + (space == nil ? 0 : FolderSpaceNote.height))
        return VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                Image(systemName: "link.badge.plus")
                    .font(.title2)
                    .foregroundStyle(.tint)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(settings.t(.addLinksTitle)).font(.headline)
                    Text(settings.t(.addLinksSubtitle))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            if draft.receivedFromOtherApp {
                let note = Self.receivedNote(leftOut: draft.leftOut, settings: settings)
                Label(note, systemImage: draft.leftOut > 0 ? "exclamationmark.triangle" : "hand.raised")
                    .font(.caption)
                    .foregroundStyle(draft.leftOut > 0 ? AnyShapeStyle(.orange) : AnyShapeStyle(.secondary))
                    .lineLimit(3)
                    .help(note)
                    .accessibilityIdentifier("descarcator.addLinks.received")
            }

            TextEditor(text: $draft.text)
                .font(.body.monospaced())
                .frame(minHeight: Self.editorHeight.lowerBound, maxHeight: heights.editor)
                .scrollContentBackground(.hidden)
                .padding(6)
                .background(Color(nsColor: .textBackgroundColor), in: .rect(cornerRadius: 8))
                .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(.separator))
                .accessibilityLabel(settings.t(.addLinksTitle))
                .accessibilityIdentifier("descarcator.addLinks.text")

            if !links.isEmpty {
                ScrollView {
                    // Tembel: başka uygulamadan gelen ya da yapıştırılan 1 000 bağlantıda yalnızca görünen satırlar kurulur.
                    LazyVStack(alignment: .leading, spacing: 4) {
                        ForEach(links) { link in
                            HStack(spacing: 6) {
                                Image(systemName: link.kind.engine?.systemImage ?? "xmark.octagon")
                                    .foregroundStyle(link.kind == .unsupported ? AnyShapeStyle(.red) : AnyShapeStyle(.tint))
                                    .accessibilityHidden(true)
                                Text(settings.t(link.kind.titleKey))
                                    .foregroundStyle(.secondary)
                                // Madde 142: kullanıcı bilgisi gizlenir, gerçek ana makine satırda ve `.help`'te.
                                let realHost = LinkUserInfo.realHost(of: link.text)
                                Text(OpenSafety.visibleName(realHost == nil ? link.text : LinkUserInfo.masked(link.text)))
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                                if let realHost {
                                    CredentialsMarkTag(host: OpenSafety.visibleName(realHost), settings: settings)
                                }
                                if let mark = duplicates[link.line] {
                                    DuplicateMarkTag(mark: mark, settings: settings)
                                }
                            }
                            .font(.caption)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxHeight: heights.list)
            }

            // Madde 456: listede olan ya da daha önce indirilmiş bağlantılar yine eklenebilir; düğme onları metinden çıkarır.
            if !duplicates.isEmpty {
                let note = settings.t(.addLinksDuplicates, duplicates.count)
                HStack(spacing: 8) {
                    Label(note, systemImage: "doc.on.doc")
                        .font(.caption)
                        .foregroundStyle(.orange)
                        .lineLimit(2)
                        .help(note)
                    Spacer(minLength: 8)
                    Button(settings.t(.addLinksSkipDuplicates)) { model.skipDuplicates(request.draft) }
                        .controlSize(.small)
                        .disabled(isAdding)
                        .accessibilityIdentifier("descarcator.addLinks.skipDuplicates")
                }
                .accessibilityIdentifier("descarcator.addLinks.duplicates")
            }

            // Madde 514: numaralı kalıp yalnızca kullanıcı düğmeye basınca bağlantılara açılır (başka bir uygulamadan gelen
            // tek bir bağlantı kendiliğinden çoğalmaz).
            if let pattern {
                let note = pattern.links.map { settings.t(.addLinksPattern, $0) } ?? settings.t(.addLinksPatternTooMany, LinkClassifier.maxLinks)
                HStack(spacing: 8) {
                    Label(note, systemImage: "number")
                        .font(.caption)
                        .foregroundStyle(pattern.links == nil ? AnyShapeStyle(.orange) : AnyShapeStyle(.secondary))
                        .lineLimit(2)
                        .help(settings.t(.addLinksPatternHelp))
                    Spacer(minLength: 8)
                    Button(settings.t(.addLinksPatternExpand)) {
                        if let expanded = LinkPattern.expandedText(of: request.draft.text) { request.draft.text = expanded }
                    }
                    .controlSize(.small)
                    .disabled(isAdding || pattern.links == nil)
                    .accessibilityIdentifier("descarcator.addLinks.expandPattern")
                }
                .accessibilityIdentifier("descarcator.addLinks.pattern")
            }

            HStack {
                Text(settings.t(.addLinksDestination))
                    .foregroundStyle(.secondary)
                Text(OpenSafety.visibleName(plan.folder.path))
                    .lineLimit(1)
                    .truncationMode(.head)
                    .help(plan.folder.path)
                if let hint = Self.folderRuleHint(plan, model: model, settings: settings) {
                    FolderRuleTag(text: hint.tag, help: hint.help)
                        .accessibilityIdentifier("descarcator.addLinks.folderRule")
                }
                Spacer()
                RecentFoldersMenu(settings: settings, current: plan.folder, identifier: "descarcator.addLinks.recentFolders") { chosen in
                    directory = chosen
                    followsRules = false
                }
                Button(settings.t(.buttonChoose)) {
                    if let chosen = TorrentPanels.chooseFolder(settings: settings, current: plan.folder) {
                        // Seçilen klasör kurallardan önce gelir (madde 71).
                        directory = chosen
                        followsRules = false
                        settings.recentDownloadFolders.record(chosen)
                    }
                }
            }
            .font(.callout)
            // Madde 453: klasörün diski ana aktörün dışında okunur.
            .task(id: plan.folder.path) {
                await model.refreshDiskEncryption(for: plan.folder.path)
                // Madde 83: diskin adı ve boş alanı da ana aktörün dışında okunur.
                await model.refreshFolderSpace(for: plan.folder.path)
            }

            // Madde 83: bağlantıların boyutu eklemeden önce bilinmez; yalnızca boş alan gösterilir.
            if let space {
                FolderSpaceNote(space: space, needed: nil, settings: settings, identifier: "descarcator.addLinks.freeSpace")
            }

            // FAT32 hedefi (madde 82): bağlantının boyutu eklemeden önce bilinmez; sınır eklemeden önce söylenir.
            if onFat {
                let note = settings.t(.addLinksFatNote)
                Label(note, systemImage: "exclamationmark.triangle")
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .lineLimit(2)
                    .help(note)
                    .accessibilityIdentifier("descarcator.addLinks.fatNote")
            }
            if diskNote != .none {
                DiskEncryptionNoteView(note: diskNote, settings: settings, identifier: "descarcator.addLinks.diskEncryption")
            }

            checksumField(checksumOutcome, referer: refererOutcome)

            HStack {
                LabelPicker(labels: model.allLabels, selection: Binding(get: { label }, set: { value in
                    label = value
                    // Grubun klasörü varsa (madde 21) hedef o olur.
                    if let folder = model.downloadFolder(forLabel: value) {
                        directory = folder
                        followsRules = false
                    }
                }), settings: settings)
                .accessibilityIdentifier("descarcator.addLinks.label")
                if links.count > supported.count {
                    Label(settings.t(.addLinksUnsupported, links.count - supported.count), systemImage: "exclamationmark.triangle")
                        .font(.caption)
                        .foregroundStyle(.orange)
                }
                Spacer()
                Button(settings.t(.buttonCancel), role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button(settings.t(.addLinksAdd, supported.count)) {
                    isAdding = true
                    let current = request.draft
                    let added = current.text
                    Task {
                        await model.add(supported, directory: directory, labels: label.map { [$0] } ?? [],
                                        checksum: checksumOutcome.checksum, followsRules: followsRules, referer: refererOutcome.referer)
                        isAdding = false
                        // Eklenirken başka bir uygulamadan gelen bağlantılar (madde 8) kaybolmasın: sayfa yalnızca onlarla açık
                        // kalır, kullanıcı onları da onaylar.
                        let arrived = IncomingLinks.arrivedLines(since: added, in: current.text)
                        if arrived.isEmpty {
                            dismiss()
                        } else {
                            current.text = arrived
                            // Kaynak sayfa eklenenlere aitti: sonradan gelen bağlantılara kendiliğinden gönderilmez.
                            referer = ""
                        }
                    }
                }
                .keyboardShortcut(.defaultAction)
                .buttonStyle(.glassProminent)
                .disabled(supported.isEmpty || isAdding || checksumOutcome.blocksAdding || refererOutcome.blocksAdding)
                .accessibilityIdentifier("descarcator.addLinks.add")
            }
        }
        .padding(20)
        // Madde 456: işaretler metin değişince, kısa bir beklemeden sonra ana aktörün dışında yeniden hesaplanır.
        .task(id: draft.text) {
            try? await Task.sleep(for: Self.duplicatesDelay)
            guard !Task.isCancelled else { return }
            await model.refreshDuplicateMarks(request.draft)
        }
    }

    /// Başka bir uygulamadan gelen bağlantıların notu: hiçbir şeyin Ekle'den önce indirilmediği ve alınmayanların sayısı.
    static func receivedNote(leftOut: Int, settings: AppSettings) -> String {
        let received = settings.t(.addLinksReceived)
        guard leftOut > 0 else { return received }
        return received + " " + settings.t(.addLinksLeftOut, leftOut, LinkClassifier.maxLinks)
    }

    /// Klasör satırının kural etiketi ve açıklaması (madde 71): tek kural, bağlantıların bir kısmı ya da dosya listesi
    /// gelince seçilecek torrentler; kural yoksa nil.
    static func folderRuleHint(_ plan: FolderRulePlan, model: AppModel, settings: AppSettings) -> (tag: String, help: String)? {
        if let rule = plan.rule {
            let title = model.folderRuleTitle(rule)
            return (settings.t(.addFolderRuleTag, title), settings.t(.addFolderRuleHelpOne, title, OpenSafety.visibleName(rule.folder)))
        }
        if plan.ruled > 0 { return (settings.t(.addFolderRuleTagSome, plan.ruled, plan.known + plan.later), settings.t(.addFolderRuleHelpSome)) }
        if plan.later > 0 { return (settings.t(.addFolderRuleTagLater), settings.t(.addFolderRuleHelpLater)) }
        return nil
    }

    /// Özet alanı ve altında durumu: boşken ne işe yaradığı, geçerliyken hangi özetle denetleneceği, geçersizken neden.
    private func checksumField(_ outcome: ChecksumInput.Outcome, referer: LinkReferer.Outcome) -> some View {
        let message = Self.checksumMessage(outcome, settings: settings)
        return VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(settings.t(.addLinksChecksum))
                    .foregroundStyle(.secondary)
                // Dikey eksen: SHA256SUMS dosyasının satırları yapıştırılınca korunur (en çok üç satır görünür, kayar).
                TextField(settings.t(.addLinksChecksumPrompt), text: $checksum, axis: .vertical)
                    .lineLimit(1...3)
                    .textFieldStyle(.roundedBorder)
                    .font(.callout.monospaced())
                    .autocorrectionDisabled()
                    .accessibilityLabel(settings.t(.addLinksChecksum))
                    .accessibilityIdentifier("descarcator.addLinks.checksum")
                refererButton(referer)
            }
            Label(message.text, systemImage: message.symbol)
                .font(.caption)
                .foregroundStyle(message.isProblem ? AnyShapeStyle(.red) : AnyShapeStyle(.secondary))
                .lineLimit(3)
                .help(message.text)
                .accessibilityIdentifier("descarcator.addLinks.checksumMessage")
        }
        .font(.callout)
    }

    /// Kaynak sayfa düğmesi (madde 518): verilmişse renkli, geçersizse kırmızı; alan ve açıklaması küçük pencerededir.
    private func refererButton(_ outcome: LinkReferer.Outcome) -> some View {
        let title = settings.t(.addLinksReferer)
        return Button {
            showsReferer = true
        } label: {
            Image(systemName: outcome == .empty ? "arrow.turn.down.right" : "arrow.turn.down.right.circle.fill")
                .foregroundStyle(outcome == .invalid ? AnyShapeStyle(.red) : outcome == .empty ? AnyShapeStyle(.secondary) : AnyShapeStyle(.tint))
        }
        .buttonStyle(.borderless)
        .help(outcome == .invalid ? settings.t(.addLinksRefererInvalid) : outcome.referer.map(OpenSafety.visibleName) ?? title)
        .accessibilityLabel(title)
        .accessibilityIdentifier("descarcator.addLinks.refererButton")
        .popover(isPresented: $showsReferer, arrowEdge: .bottom) { RefererPopover(text: $referer, settings: settings) }
    }

    static func checksumMessage(_ outcome: ChecksumInput.Outcome, settings: AppSettings) -> (text: String, symbol: String, isProblem: Bool) {
        switch outcome {
        case .empty: (settings.t(.addLinksChecksumHint), "checkmark.shield", false)
        case .valid(let value): (settings.t(.addLinksChecksumValid, value.algorithm.displayName), "checkmark.shield.fill", false)
        case .invalid(let problem):
            switch problem {
            case .notAChecksum: (settings.t(.addLinksChecksumInvalid), "exclamationmark.triangle", true)
            case .weakAlgorithm(let name): (settings.t(.addLinksChecksumWeak, name), "exclamationmark.triangle", true)
            case .ambiguous: (settings.t(.addLinksChecksumAmbiguous), "exclamationmark.triangle", true)
            case .needsOneLink: (settings.t(.addLinksChecksumNeedsOneLink), "exclamationmark.triangle", true)
            }
        }
    }
}

/// Kaynak sayfa penceresi (madde 518): alan ve altında ne işe yaradığı ya da neden geçersiz olduğu.
struct RefererPopover: View {
    @Binding var text: String
    let settings: AppSettings

    static let width: CGFloat = 380

    var body: some View {
        let invalid = LinkReferer.evaluate(text) == .invalid
        let message = settings.t(invalid ? .addLinksRefererInvalid : .addLinksRefererHint)
        VStack(alignment: .leading, spacing: 8) {
            Text(settings.t(.addLinksReferer))
                .font(.headline)
            TextField(settings.t(.addLinksRefererPrompt), text: $text)
                .textFieldStyle(.roundedBorder)
                .font(.callout.monospaced())
                .autocorrectionDisabled()
                .accessibilityLabel(settings.t(.addLinksReferer))
                .accessibilityIdentifier("descarcator.addLinks.referer")
            Text(message)
                .font(.caption)
                .foregroundStyle(invalid ? AnyShapeStyle(.red) : AnyShapeStyle(.secondary))
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("descarcator.addLinks.refererMessage")
        }
        .padding(14)
        .frame(width: Self.width)
    }
}

/// Bağlantı satırındaki yinelenen işareti (madde 456): kısa bir etiket, açıklaması `.help`'te.
struct DuplicateMarkTag: View {
    let mark: DuplicateLinks.Mark
    let settings: AppSettings

    var body: some View {
        let help = settings.t(mark == .inList ? .addLinksMarkInListHelp : .addLinksMarkDownloadedHelp)
        Text(settings.t(mark == .inList ? .addLinksMarkInList : .addLinksMarkDownloaded))
            .foregroundStyle(.orange)
            .lineLimit(1)
            .layoutPriority(1)
            .help(help)
            .accessibilityLabel(help)
    }
}

/// Kullanıcı adı ya da parola taşıyan bağlantının işareti (madde 142): uyarı simgesi ve gerçek ana makine; kullanıcı
/// bilgisi hiçbir zaman gösterilmez.
struct CredentialsMarkTag: View {
    let host: String
    let settings: AppSettings

    var body: some View {
        let help = settings.t(.addLinksCredentialsHelp, host)
        Label(settings.t(.addLinksCredentialsMark, host), systemImage: "exclamationmark.triangle.fill")
            .foregroundStyle(.orange)
            .lineLimit(1)
            .truncationMode(.middle)
            .layoutPriority(1)
            .help(help)
            .accessibilityLabel(help)
    }
}

/// Klasör satırındaki kural etiketi (madde 71): tek satır, yolun yanında; ayrıntısı `.help`'te.
struct FolderRuleTag: View {
    let text: String
    let help: String

    var body: some View {
        Label(text, systemImage: "wand.and.sparkles")
            .font(.caption)
            .foregroundStyle(.tint)
            .lineLimit(1)
            .truncationMode(.tail)
            .layoutPriority(1)
            .help(help)
            .accessibilityLabel(help)
    }
}

extension LinkKind {
    var titleKey: LKey {
        switch self {
        case .magnet: .linkMagnet
        case .torrentURL: .linkTorrentURL
        case .torrentFile: .linkTorrentFile
        case .metalinkFile: .linkMetalink
        case .web: .linkWeb
        case .unsupported: .linkUnsupported
        }
    }
}
