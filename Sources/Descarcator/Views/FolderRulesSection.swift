// SPDX-License-Identifier: GPL-3.0-only
import DescarcatorCore
import SwiftUI

/// Ayarlar › Aktarımlar › Klasör kuralları (madde 71): sıralı kurallar (tür ya da uzantılar → klasör), aç/kapat, sırala,
/// kaldır. Uyan ilk açık kural kazanır; ayar varsayılan olarak kapalıdır ve kural yoktur. Yeni kuralın klasörü eklenirken
/// açma paneliyle seçilir (klasörsüz kural olmaz).
struct FolderRulesSection: View {
    let model: AppModel
    @Bindable var settings: AppSettings

    var body: some View {
        Section(settings.t(.settingsFolderRules)) {
            Toggle(settings.t(.settingsFolderRulesEnabled), isOn: $settings.folderRulesEnabled)
                .accessibilityIdentifier("descarcator.settings.folderRules")
            if settings.folderRules.isEmpty {
                Text(settings.t(.settingsFolderRulesEmpty))
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .lineLimit(3)
                    .accessibilityIdentifier("descarcator.settings.folderRules.empty")
            }
            let rules = settings.folderRules
            ForEach(Array(rules.enumerated()), id: \.element.id) { index, rule in
                FolderRuleRow(model: model, settings: settings, rule: rule, isFirst: index == 0, isLast: index == rules.count - 1)
            }
            Menu(settings.t(.settingsFolderRulesAdd), systemImage: "plus") {
                addRuleItems
            }
            // Madde 143: Form içindeki bu Menu'nün başlığı erişilebilirlik ağacında boş kalıyordu (`.accessibilityLabel`'lı,
            // etiketsiz, simgesiz ve `.labelStyle(.iconOnly)`'li Label biçimlerinde de; `.accessibilityElement(children:
            // .combine)` da adlandırmadı). Aynı öğeleri taşıyan başlıklı bir Menu temsili adlı bir `AXPopUpButton` verir;
            // `Button(başlık) {}` temsili de adlanıyordu ama VoiceOver'la basılınca hiçbir şey açmazdı.
            .accessibilityRepresentation {
                Menu(settings.t(.settingsFolderRulesAdd)) {
                    addRuleItems
                }
            }
            // Temsilden sonra: menü de temsil de en çok kural sayısında kapanır.
            .disabled(rules.count >= DownloadFolderRules.maxRules)
            .accessibilityIdentifier("descarcator.settings.addFolderRule")
            Text(settings.t(.settingsFolderRulesNote))
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    /// Kural Ekle'nin öğeleri (menü ve erişilebilirlik temsili aynı öğeleri gösterir).
    @ViewBuilder private var addRuleItems: some View {
        ForEach(FileKind.allCases) { kind in
            Button {
                add(kind)
            } label: {
                Label(settings.t(kind.titleKey), systemImage: kind.systemImage)
            }
        }
        Divider()
        Button {
            add(nil)
        } label: {
            Label(settings.t(.folderRuleKindExtensions), systemImage: "textformat.abc")
        }
    }

    private func add(_ kind: FileKind?) {
        guard let url = TorrentPanels.chooseFolder(settings: settings, current: settings.downloadDirectory) else { return }
        model.addFolderRule(kind: kind, folder: url)
    }
}

/// Bir kural: açık mı, tür ya da uzantılar, klasör ve sıralama düğmeleri. Satırın gövdesi ucuzdur (madde 70 dersi):
/// menü ya da arama yoktur.
struct FolderRuleRow: View {
    let model: AppModel
    let settings: AppSettings
    let rule: DownloadFolderRule
    let isFirst: Bool
    let isLast: Bool
    @State private var text = ""
    @State private var invalid: [String] = []

    var body: some View {
        HStack(alignment: .center, spacing: 8) {
            Toggle(settings.t(.folderRuleEnabled), isOn: Binding(
                get: { rule.isEnabled },
                set: { value in model.updateFolderRule(rule.id) { $0.isEnabled = value } }
            ))
            .toggleStyle(.checkbox)
            .labelsHidden()
            .help(settings.t(.folderRuleEnabled))
            .accessibilityIdentifier("descarcator.settings.folderRule.enabled")
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    Picker(settings.t(.folderRuleKind), selection: Binding(
                        get: { rule.kindName },
                        set: { value in model.updateFolderRule(rule.id) { $0.kindName = value } }
                    )) {
                        ForEach(FileKind.allCases) { kind in
                            Text(settings.t(kind.titleKey)).tag(Optional(kind.rawValue))
                        }
                        Text(settings.t(.folderRuleKindExtensions)).tag(String?.none)
                        if rule.hasUnknownKind {
                            Text(settings.t(.folderRuleKindUnknown)).tag(rule.kindName)
                        }
                    }
                    .labelsHidden()
                    .frame(maxWidth: 240, alignment: .leading)
                    .accessibilityLabel(settings.t(.folderRuleKind))
                    .accessibilityIdentifier("descarcator.settings.folderRule.kind")
                    if rule.usesExtensions {
                        TextField(settings.t(.folderRuleKindExtensions), text: $text, prompt: Text(settings.t(.folderRuleExtensionsPrompt)))
                            .labelsHidden()
                            .textFieldStyle(.roundedBorder)
                            .autocorrectionDisabled()
                            .lineLimit(1)
                            .help(rule.extensions.map { "." + $0 }.joined(separator: ", "))
                            .accessibilityIdentifier("descarcator.settings.folderRule.extensions")
                            .onChange(of: text) { _, newText in
                                let parsed = DownloadFolderRules.parseExtensions(newText)
                                invalid = parsed.invalid
                                model.updateFolderRule(rule.id) { $0.extensions = parsed.extensions }
                            }
                    }
                }
                HStack(spacing: 6) {
                    Image(systemName: "folder")
                        .foregroundStyle(.secondary)
                        .accessibilityHidden(true)
                    Text(OpenSafety.visibleName(rule.folder))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.head)
                        .help(settings.t(.folderRuleFolderHelp, OpenSafety.visibleName(rule.folder)))
                    Spacer(minLength: 4)
                    Button(settings.t(.buttonChoose)) {
                        if let url = TorrentPanels.chooseFolder(settings: settings, current: rule.folderURL) {
                            model.updateFolderRule(rule.id) { $0.folder = url.standardizedFileURL.path }
                        }
                    }
                    .help(settings.t(.folderRuleChooseFolder))
                    .accessibilityLabel(settings.t(.folderRuleChooseFolder))
                    .accessibilityIdentifier("descarcator.settings.folderRule.folder")
                }
                .font(.callout)
                // Madde 117: kuralın klasörünün altında {year}/{month} (Copiator `Placement.folderTemplate`).
                Toggle(settings.t(.folderRuleDateSubfolders, DownloadFolderRule.dateSubfolderTemplate), isOn: Binding(
                    get: { rule.dateSubfolders },
                    set: { value in model.updateFolderRule(rule.id) { $0.dateSubfolders = value } }
                ))
                .toggleStyle(.checkbox)
                .font(.callout)
                .lineLimit(2)
                .help(settings.t(.folderRuleDateSubfoldersHelp, OpenSafety.visibleName(datedExample)))
                .accessibilityIdentifier("descarcator.settings.folderRule.dateSubfolders")
                if rule.usesExtensions, !invalid.isEmpty {
                    Label(settings.t(.folderRuleExtensionsInvalid, invalid.map(OpenSafety.visibleName).joined(separator: ", ")),
                          systemImage: "exclamationmark.triangle")
                        .font(.caption)
                        .foregroundStyle(.orange)
                        .lineLimit(2)
                        .help(invalid.joined(separator: " "))
                }
            }
            .opacity(rule.isEnabled ? 1 : 0.6)
            iconButton(.folderRuleMoveUp, "chevron.up", disabled: isFirst) { model.moveFolderRule(rule.id, by: -1) }
            iconButton(.folderRuleMoveDown, "chevron.down", disabled: isLast) { model.moveFolderRule(rule.id, by: 1) }
            iconButton(.folderRuleRemove, "minus.circle", disabled: false) { model.removeFolderRule(rule.id) }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("descarcator.settings.folderRule")
        .onAppear {
            text = rule.extensions.joined(separator: ", ")
            invalid = []
        }
    }

    /// Alt klasörlerin bu ayki örneği ("…/Videolar/2026/11").
    private var datedExample: String {
        var dated = rule
        dated.dateSubfolders = true
        return dated.targetURL(at: model.clock()).path
    }

    private func iconButton(_ key: LKey, _ symbol: String, disabled: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
        }
        .buttonStyle(.borderless)
        .disabled(disabled)
        .help(settings.t(key))
        .accessibilityLabel(settings.t(key))
    }
}
