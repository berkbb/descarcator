// SPDX-License-Identifier: GPL-3.0-only
import DescarcatorCore
import SwiftUI

/// Ayarlar › Genel'deki "Aktarımlar bitince" bölümü (madde 80, 101): takılı her çıkarılabilir disk için "bitince çıkar"
/// (varsayılan kapalı; seçilmiş ama takılı olmayan diskler de listelenir) ve uyutma seçiminin gönderen torrentleri
/// beklemeyip beklemeyeceği. Uzun disk adları tek satırda kısalır, tam adı ipucundadır.
struct WhenDoneSettingsSection: View {
    let model: AppModel
    @Bindable var settings: AppSettings

    var body: some View {
        Section(settings.t(.settingsWhenDoneSection)) {
            // Madde 493: takılan ya da çıkarılan disk, Ayarlar açıkken de listeye yansır.
            let _ = model.diskListRevision
            let choices = model.ejectChoices()
            if choices.isEmpty {
                Text(settings.t(.settingsEjectNoDisk))
                    .foregroundStyle(.secondary)
            }
            ForEach(choices) { choice in
                let title = settings.t(.settingsEjectDisk, OpenSafety.visibleName(choice.name))
                Toggle(isOn: Binding(get: { model.ejectsWhenDone(choice) }, set: { model.setEjectWhenDone(choice, $0) })) {
                    Text(title)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .help(title)
                }
                .accessibilityIdentifier("descarcator.settings.ejectWhenDone.\(choice.id)")
            }
            Toggle(settings.t(.settingsEjectStopsSeeding), isOn: $settings.ejectStopsSeeding)
                .accessibilityIdentifier("descarcator.settings.ejectStopsSeeding")
            Text(settings.t(.settingsEjectNote))
                .font(.caption)
                .foregroundStyle(.secondary)
            Toggle(settings.t(.settingsSleepWhileSeeding), isOn: $settings.sleepWhileSeeding)
                .accessibilityIdentifier("descarcator.settings.sleepWhileSeeding")
        }
    }
}

/// Listenin üstündeki "bitince uyut" bandı (madde 101): seçim açıkken "Aktarımlar bitince Mac uyutulacak", geri sayımda
/// kalan saniye ve Şimdi Uyut. Tek satır: yüksekliği genişliğe bağlı değildir (tam metin ipucunda), en dar içerik
/// genişliğine sığar.
struct SleepWhenDoneBanner: View {
    let model: AppModel
    let settings: AppSettings

    var body: some View {
        if let seconds = model.sleepCountdown {
            bar(settings.t(.sleepCountdownNotice, seconds), showsSleepNow: true)
        } else if model.sleepWhenDone {
            bar(settings.t(.sleepArmedNotice), showsSleepNow: false)
        }
    }

    private func bar(_ text: String, showsSleepNow: Bool) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Label(text, systemImage: "moon.zzz.fill")
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .help(text)
                    .layoutPriority(-1)
                Spacer(minLength: 4)
                if showsSleepNow {
                    Button(settings.t(.sleepNowButton)) { Task { await model.sleepNow() } }
                        .accessibilityIdentifier("descarcator.sleep.now")
                }
                Button(settings.t(.buttonCancel)) { model.sleepWhenDone = false }
                    .accessibilityIdentifier("descarcator.sleep.cancel")
            }
            .font(.callout)
            .controlSize(.small)
            .lineLimit(1)
            .foregroundStyle(.indigo)
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.indigo.opacity(0.08))
            Divider()
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("descarcator.sleep.bar")
    }
}
