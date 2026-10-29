// SPDX-License-Identifier: GPL-3.0-or-later
import DescarcatorCore
import SwiftUI

/// Bağlantı Ekle sayfası: her satır bir bağlantı (http, https, ftp, magnet, .torrent, .metalink). Her satırın hangi
/// motorla indirileceği eklemeden önce gösterilir. İsteğe bağlı özet (madde 69) yalnızca tek bir http, https ya da ftp
/// bağlantısı için verilir; geçersizse ya da birden çok bağlantı varsa sayfa söyler ve eklemez, boşsa hiçbir şeyi
/// engellemez.
struct AddLinksSheet: View {
    let request: AddLinksRequest
    @Environment(AppModel.self) private var model
    @Environment(AppSettings.self) private var settings
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""
    @State private var directory: URL = AppSettings.systemDownloadsDirectory
    @State private var isAdding = false
    @State private var label: String?
    @State private var checksum = ""
    /// Klasör varsayılan klasördür: indirme klasörü kuralları (madde 71) onun yerine geçebilir.
    @State private var followsRules = false

    var body: some View {
        let links = LinkClassifier.classify(text: text)
        let supported = links.filter { $0.kind != .unsupported }
        let checksumOutcome = ChecksumInput.evaluate(checksum, links: supported)
        let plan = model.folderRulePlan(for: supported, directory: directory, followsRules: followsRules)
        VStack(alignment: .leading, spacing: 14) {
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

            TextEditor(text: $text)
                .font(.body.monospaced())
                .frame(minHeight: 130)
                .scrollContentBackground(.hidden)
                .padding(6)
                .background(Color(nsColor: .textBackgroundColor), in: .rect(cornerRadius: 8))
                .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(.separator))
                .accessibilityLabel(settings.t(.addLinksTitle))
                .accessibilityIdentifier("descarcator.addLinks.text")

            if !links.isEmpty {
                ScrollView {
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(links) { link in
                            HStack(spacing: 6) {
                                Image(systemName: link.kind.engine?.systemImage ?? "xmark.octagon")
                                    .foregroundStyle(link.kind == .unsupported ? AnyShapeStyle(.red) : AnyShapeStyle(.tint))
                                    .accessibilityHidden(true)
                                Text(settings.t(link.kind.titleKey))
                                    .foregroundStyle(.secondary)
                                Text(OpenSafety.visibleName(link.text))
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                            }
                            .font(.caption)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxHeight: 110)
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
                Button(settings.t(.buttonChoose)) {
                    if let chosen = TorrentPanels.chooseFolder(settings: settings, current: plan.folder) {
                        // Seçilen klasör kurallardan önce gelir (madde 71).
                        directory = chosen
                        followsRules = false
                    }
                }
            }
            .font(.callout)

            checksumField(checksumOutcome)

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
                    Task {
                        await model.add(supported, directory: directory, labels: label.map { [$0] } ?? [],
                                        checksum: checksumOutcome.checksum, followsRules: followsRules)
                        isAdding = false
                        dismiss()
                    }
                }
                .keyboardShortcut(.defaultAction)
                .buttonStyle(.glassProminent)
                .disabled(supported.isEmpty || isAdding || checksumOutcome.blocksAdding)
                .accessibilityIdentifier("descarcator.addLinks.add")
            }
        }
        .padding(20)
        .frame(width: 600)
        .onAppear {
            text = request.text
            directory = request.directory
            label = request.label
            checksum = request.checksum
            followsRules = request.followsRules
        }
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
    private func checksumField(_ outcome: ChecksumInput.Outcome) -> some View {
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
