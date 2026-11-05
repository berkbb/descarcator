// SPDX-License-Identifier: GPL-3.0-only
import AppKit
import DescarcatorCore
import DescarcatorShared
import SwiftUI

/// Ayarlar › Genel: ayarları bir dosyaya yazma ve dosyadan alma (madde 84).
struct SettingsTransferSection: View {
    let model: AppModel
    let settings: AppSettings

    var body: some View {
        Section {
            LabeledContent {
                HStack {
                    Button(settings.t(.settingsExportButton)) { model.exportSettings() }
                        .accessibilityIdentifier("descarcator.settings.export")
                    Button(settings.t(.settingsImportEllipsis)) { model.importSettings() }
                        .accessibilityIdentifier("descarcator.settings.import")
                }
            } label: {
                Text(settings.t(.settingsTransferTitle))
                Text(settings.t(.settingsTransferNote))
            }
        }
    }
}

/// İçe aktarma önizlemesi: değişecek ayarların sayısı, eklenecek ve kaldırılacak etiketler ve kurallar, yöntem
/// (Birleştir varsayılan), bu Mac'te bulunmayan klasörler (yeniden seçilebilir) ve alınmayan girişler nedenleriyle.
struct SettingsImportSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(AppSettings.self) private var settings
    let preview: SettingsImportPreview
    static let width: CGFloat = 560

    var body: some View {
        let plan = model.settingsImportPlan(preview)
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                Image(systemName: "square.and.arrow.down").font(.largeTitle).foregroundStyle(.tint).accessibilityHidden(true)
                Text(settings.t(.settingsImportTitle)).font(.headline)
            }
            Text(settings.t(.settingsImportSummary, plan.changedSettings.count, plan.addedLabels, plan.addedRules))
                .fixedSize(horizontal: false, vertical: true)
            if plan.removedLabels + plan.removedRules > 0 {
                Text(settings.t(.settingsImportRemoved, plan.removedLabels, plan.removedRules))
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Picker(settings.t(.settingsImportModeLabel), selection: Binding(get: { preview.mode }, set: { model.settingsImport?.mode = $0 })) {
                ForEach(SettingsTransfer.Mode.allCases) { mode in
                    Text(settings.t(mode == .merge ? .settingsImportModeMerge : .settingsImportModeReplace)).tag(mode)
                }
            }
            .pickerStyle(.segmented)
            .accessibilityIdentifier("descarcator.settingsImport.mode")
            Text(settings.t(preview.mode == .merge ? .settingsImportModeMergeNote : .settingsImportModeReplaceNote))
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if !preview.missing.isEmpty || !preview.contents.rejected.isEmpty || preview.refusedChoice {
                ScrollView {
                    details
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(minHeight: 80, maxHeight: 240)
            }
            HStack {
                Spacer()
                Button(settings.t(.buttonCancel)) { model.settingsImport = nil }
                    .keyboardShortcut(.cancelAction)
                Button(settings.t(.settingsImportButton)) { model.applySettingsImport() }
                    .keyboardShortcut(.defaultAction)
                    .accessibilityIdentifier("descarcator.settingsImport.apply")
            }
        }
        .padding(20)
        .frame(width: Self.width)
    }

    @ViewBuilder private var details: some View {
        VStack(alignment: .leading, spacing: 8) {
            if preview.refusedChoice {
                Label(settings.t(.settingsRejectProtected), systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
            }
            if !preview.missing.isEmpty {
                Text(settings.t(.settingsImportMissingTitle)).font(.subheadline.bold())
                Text(settings.t(.settingsImportMissingNote))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                ForEach(preview.missing, id: \.self) { place in
                    HStack {
                        Text(OpenSafety.visibleName(preview.contents.folder(at: place) ?? ""))
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Spacer()
                        Button(settings.t(.buttonChoose)) { model.chooseImportFolder(place) }
                    }
                }
            }
            if !preview.contents.rejected.isEmpty {
                Text(settings.t(.settingsImportRejectedTitle)).font(.subheadline.bold())
                ForEach(preview.contents.rejected) { rejection in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(OpenSafety.visibleName(rejection.entry)).lineLimit(1).truncationMode(.middle)
                        Text(settings.t(Self.reasonKey(rejection.reason)))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
    }

    static func reasonKey(_ reason: SettingsTransfer.Rejection.Reason) -> LKey {
        switch reason {
        case .unknownSetting: .settingsRejectUnknown
        case .neverImported: .settingsRejectNever
        case .invalidValue: .settingsRejectInvalidValue
        case .invalidEntry: .settingsRejectInvalidEntry
        case .notAbsolute: .settingsRejectNotAbsolute
        case .protectedFolder: .settingsRejectProtected
        }
    }
}

/// Tanılama raporu penceresi (madde 118): tam metin okunabilir ve seçilebilir; Kaydet… bir metin dosyasına yazar.
/// Uygulama raporu hiçbir yere göndermez.
struct DiagnosticReportView: View {
    @Environment(AppModel.self) private var model
    @Environment(AppSettings.self) private var settings
    @Environment(\.dismiss) private var dismiss
    static let defaultSize = CGSize(width: 720, height: 560)
    static let minWidth: CGFloat = 560
    static let minHeight: CGFloat = 420

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                Image(systemName: "stethoscope").font(.largeTitle).foregroundStyle(.tint).accessibilityHidden(true)
                Text(settings.t(.diagnosticsTitle)).font(.headline)
            }
            Text(settings.t(.diagnosticsNote))
                .font(.footnote)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            ScrollView {
                Text(model.diagnosticReport?.text ?? "")
                    .font(.caption.monospaced())
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(8)
            }
            .background(Color(nsColor: .textBackgroundColor))
            .clipShape(RoundedRectangle(cornerRadius: 6))
            .accessibilityIdentifier("descarcator.diagnostics.text")
            HStack {
                Spacer()
                Button(settings.t(.buttonClose)) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button(settings.t(.diagnosticsSave)) { model.saveDiagnosticReport() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(model.diagnosticReport == nil)
                    .accessibilityIdentifier("descarcator.diagnostics.save")
            }
        }
        .padding(20)
        .frame(minWidth: Self.minWidth, minHeight: Self.minHeight)
        .onAppear { if model.diagnosticReport == nil { model.prepareDiagnosticReport() } }
    }
}
