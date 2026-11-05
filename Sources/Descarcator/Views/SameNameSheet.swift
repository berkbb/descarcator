// SPDX-License-Identifier: GPL-3.0-only
import DescarcatorCore
import SwiftUI

/// Aynı adlı öğeler varken aktarımın ne yapacağı (Cyberduck'taki "dosya var" sorusu gibi): ikisini de tut (varsayılan),
/// atla, sürdür (klasörlerde yalnızca eksik dosyalar) ya da yerine koy. Yerine koyma ayrıca onaylanır: yerel öğeler Çöp
/// Sepeti'ne taşınır, sunucudaki öğelerin önceki sürümleri (ayar açıksa) saklanır.
struct SameNameSheet: View {
    let request: SameNameRequest
    @Environment(AppModel.self) private var model
    @Environment(AppSettings.self) private var settings
    @Environment(\.dismiss) private var dismiss
    @State private var choice: SameNameChoice = .keepBoth
    @State private var confirmsReplace = false

    static let shownNames = 6

    private var choices: [SameNameChoice] {
        SameNameChoice.allCases.filter { $0 != .resume || request.foldersConflict }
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
            if !request.serverNames.isEmpty {
                Text(settings.t(.sameNameCaseNote))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("descarcator.sameName.caseNote")
            }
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
            HStack {
                Spacer()
                Button(settings.t(.buttonCancel), role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                if choice == .replace {
                    Button(settings.t(.sameNameReplaceButton), role: .destructive) { confirmsReplace = true }
                        .keyboardShortcut(.defaultAction)
                        .accessibilityIdentifier("descarcator.sameName.replace")
                } else {
                    Button(settings.t(.sameNameContinue)) {
                        model.resolveSameName(request, choice: choice)
                        dismiss()
                    }
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(.glassProminent)
                    .accessibilityIdentifier("descarcator.sameName.continue")
                }
            }
        }
        .padding(20)
        .frame(width: 520)
        .alert(settings.t(.sameNameConfirmTitle, request.conflicts.count), isPresented: $confirmsReplace) {
            Button(settings.t(.uploadReplaceButton), role: .destructive) {
                model.resolveSameName(request, choice: .replace, replaceConfirmed: true)
                dismiss()
            }
            Button(settings.t(.buttonCancel), role: .cancel) {}
        } message: {
            Text(replaceDescription)
        }
    }
}
