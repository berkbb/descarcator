// SPDX-License-Identifier: GPL-3.0-only
import DescarcatorCore
import SwiftUI

/// Aynı adlı öğeler varken aktarımın ne yapacağı (Cyberduck'taki "dosya var" sorusu gibi): ikisini de tut (varsayılan),
/// atla, sürdür (klasörlerde yalnızca eksik dosyalar) ya da yerine koy. Yerine koyma ayrıca onaylanır: yerel öğeler Çöp
/// Sepeti'ne taşınır, sunucudaki öğelerin önceki sürümleri (ayar açıksa) saklanır.
///
/// Madde 110: önceden seçili seçim Ayarlar'dandır (`sameNameDefault`), ve birden çok öğede her öğe için ayrı seçilebilir
/// (Copiator'un çakışma sayfası gibi; listede bir öğe seçilip 1 ikisini de tut, 2 atla, 3 yerine koy).
struct SameNameSheet: View {
    let request: SameNameRequest
    /// Öğe başına seçimle açılır (testlerin görüntüleri için).
    var startsPerItem = false
    @Environment(AppModel.self) private var model
    @Environment(AppSettings.self) private var settings
    @Environment(\.dismiss) private var dismiss
    @State private var choice: SameNameChoice = .keepBoth
    @State private var confirmsReplace = false
    @State private var perItem = false
    @State private var itemChoices: [String: SameNameChoice] = [:]
    @State private var selectedItem: String?

    static let shownNames = 6
    static let listHeight: CGFloat = 190

    /// Öğe başına seçimin tuşları (madde 110).
    static let keyChoices: [Character: SameNameChoice] = ["1": .keepBoth, "2": .skip, "3": .replace]

    /// Ayarlar'daki önceden seçili seçim bu soruda geçerli değilse (klasör çakışması yokken Sürdür) İkisini de tut.
    static func initialChoice(_ preferred: SameNameChoice, foldersConflict: Bool) -> SameNameChoice {
        switch preferred {
        case .replace: .keepBoth
        case .resume where !foldersConflict: .keepBoth
        default: preferred
        }
    }

    private var choices: [SameNameChoice] {
        SameNameChoice.allCases.filter { $0 != .resume || request.foldersConflict }
    }

    /// Sorulan adlar, sırasıyla ve bir kez.
    private var names: [String] {
        var seen = Set<String>()
        return request.conflicts.filter { seen.insert($0).inserted }
    }

    private func itemOptions(_ name: String) -> [SameNameChoice] {
        SameNameChoice.allCases.filter { $0 != .resume || request.folderConflicts.contains(name) }
    }

    private func itemChoice(_ name: String) -> SameNameChoice { itemChoices[name] ?? .keepBoth }

    /// Yerine konacak öğelerin sayısı (onay sorusu için).
    private var replacing: Int {
        perItem ? names.filter { itemChoice($0) == .replace }.count : (choice == .replace ? request.conflicts.count : 0)
    }

    private func startPerItem() {
        for name in names where itemChoices[name] == nil {
            itemChoices[name] = itemOptions(name).contains(choice) ? choice : .keepBoth
        }
        if selectedItem == nil { selectedItem = names.first }
    }

    private func resolve(confirmed: Bool) {
        if perItem {
            // Çakışmayan (bu arada aynı adı alan) öğeler İkisini de tut ile kalır.
            model.resolveSameName(request, choice: .keepBoth, perItem: Dictionary(uniqueKeysWithValues: names.map { ($0, itemChoice($0)) }),
                                  replaceConfirmed: confirmed)
        } else {
            model.resolveSameName(request, choice: choice, replaceConfirmed: confirmed)
        }
        dismiss()
    }

    private var replaceDescription: String {
        // İndirmede ve yedek geri yüklemede (madde 104) var olan öğe Mac'tedir: Çöp Sepeti'ne taşınır.
        if request.direction != .upload { return settings.t(.sameNameReplaceLocal) }
        return settings.t(settings.keepRemoteVersions ? .sameNameReplaceRemote : .sameNameReplaceRemoteUnkept)
    }

    /// Adı sunucudakinden yalnızca büyük küçük harfle ayrılan öğede sunucudaki ad da gösterilir (madde 136).
    private func shownName(_ name: String) -> String {
        guard let server = request.serverNames[name] else { return OpenSafety.visibleName(name) }
        return settings.t(.sameNameOnServer, OpenSafety.visibleName(name), OpenSafety.visibleName(server))
    }

    private var subtitle: LKey {
        switch request.direction {
        case .download: .sameNameDownloadSubtitle
        case .upload: .sameNameUploadSubtitle
        case .restore: .syncBackupsSameNameSubtitle
        }
    }

    private func title(_ choice: SameNameChoice) -> String {
        switch choice {
        case .keepBoth: settings.t(.sameNameKeepBoth)
        case .skip: settings.t(.sameNameSkip)
        case .resume: settings.t(.sameNameResume)
        case .replace: replaceDescription
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                Image(systemName: "doc.on.doc")
                    .font(.title2)
                    .foregroundStyle(.tint)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(settings.t(.sameNameTitle)).font(.headline)
                    Text(settings.t(subtitle, request.conflicts.count))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            if perItem {
                itemList
            } else {
                VStack(alignment: .leading, spacing: 3) {
                    ForEach(Array(request.conflicts.prefix(Self.shownNames).enumerated()), id: \.offset) { _, name in
                        Text(shownName(name))
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                    if request.conflicts.count > Self.shownNames {
                        Text(settings.t(.sameNameMore, request.conflicts.count - Self.shownNames))
                            .foregroundStyle(.secondary)
                    }
                }
                .font(.callout)
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(.quaternary.opacity(0.4), in: .rect(cornerRadius: 8))
            }
            if names.count > 1 {
                Toggle(settings.t(.sameNamePerItem), isOn: $perItem)
                    .accessibilityIdentifier("descarcator.sameName.perItem")
            }
            if !request.serverNames.isEmpty {
                Text(settings.t(.sameNameCaseNote))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("descarcator.sameName.caseNote")
            }
            if perItem {
                Text(settings.t(.sameNamePerItemNote))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                Picker(settings.t(.sameNameTitle), selection: $choice) {
                    ForEach(choices) { option in
                        // Sayfanın genişliği sabittir (520): sarılan seçeneklerin yüksekliği genişliğe geri beslenemez.
                        Text(title(option))
                            .fixedSize(horizontal: false, vertical: true)
                            .tag(option)
                    }
                }
                .pickerStyle(.radioGroup)
                .labelsHidden()
                .accessibilityIdentifier("descarcator.sameName.choice")
            }
            HStack {
                Spacer()
                Button(settings.t(.buttonCancel), role: .cancel) {
                    model.cancelSameName(request)
                    dismiss()
                }
                .keyboardShortcut(.cancelAction)
                if replacing > 0 {
                    Button(settings.t(.sameNameReplaceButton), role: .destructive) { confirmsReplace = true }
                        .keyboardShortcut(.defaultAction)
                        .accessibilityIdentifier("descarcator.sameName.replace")
                } else {
                    Button(settings.t(.sameNameContinue)) { resolve(confirmed: false) }
                        .keyboardShortcut(.defaultAction)
                        .buttonStyle(.glassProminent)
                        .accessibilityIdentifier("descarcator.sameName.continue")
                }
            }
        }
        .padding(20)
        .frame(width: 520)
        .onAppear {
            choice = Self.initialChoice(settings.sameNameDefault, foldersConflict: request.foldersConflict)
            if startsPerItem, names.count > 1 { perItem = true }
        }
        .onChange(of: perItem) { _, on in if on { startPerItem() } }
        .alert(settings.t(.sameNameConfirmTitle, replacing), isPresented: $confirmsReplace) {
            Button(settings.t(.uploadReplaceButton), role: .destructive) { resolve(confirmed: true) }
            Button(settings.t(.buttonCancel), role: .cancel) {}
        } message: {
            Text(replaceDescription)
        }
    }

    /// Öğe başına seçim (madde 110): her satırda kendi seçimi; seçili satıra 1, 2, 3 tuşları.
    private var itemList: some View {
        List(selection: $selectedItem) {
            ForEach(names, id: \.self) { name in
                HStack(spacing: 8) {
                    Text(shownName(name))
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Picker(shownName(name), selection: Binding(get: { itemChoice(name) }, set: { itemChoices[name] = $0 })) {
                        ForEach(itemOptions(name)) { option in
                            Text(settings.t(option.shortTitle)).tag(option)
                        }
                    }
                    .labelsHidden()
                    .fixedSize()
                }
                .tag(name)
            }
        }
        .frame(height: Self.listHeight)
        .onKeyPress(characters: CharacterSet(charactersIn: String(Self.keyChoices.keys))) { press in
            guard let selected = selectedItem, let key = press.characters.first, let option = Self.keyChoices[key],
                  itemOptions(selected).contains(option) else { return .ignored }
            itemChoices[selected] = option
            // Sonraki öğeye geçilir: seçimler tuşlarla art arda verilir.
            if let index = names.firstIndex(of: selected), index + 1 < names.count { selectedItem = names[index + 1] }
            return .handled
        }
        .accessibilityIdentifier("descarcator.sameName.items")
    }
}
