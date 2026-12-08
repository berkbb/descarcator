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

/// "Aktarımlar bitince" işlemlerinin metinleri ve simgeleri (madde 101 ve 516).
extension WhenDoneAction {
    var symbol: String {
        switch self {
        case .sleep: "moon.zzz.fill"
        case .shutDown: "power"
        case .quit: "xmark.circle.fill"
        }
    }

    var menuKey: LKey {
        switch self {
        case .sleep: .menuSleepWhenDone
        case .shutDown: .menuShutDownWhenDone
        case .quit: .menuQuitWhenDone
        }
    }

    var armedKey: LKey {
        switch self {
        case .sleep: .sleepArmedNotice
        case .shutDown: .shutDownArmedNotice
        case .quit: .quitArmedNotice
        }
    }

    var countdownKey: LKey {
        switch self {
        case .sleep: .sleepCountdownNotice
        case .shutDown: .shutDownCountdownNotice
        case .quit: .quitCountdownNotice
        }
    }

    var nowKey: LKey {
        switch self {
        case .sleep: .sleepNowButton
        case .shutDown: .shutDownNowButton
        case .quit: .quitNowButton
        }
    }

    var notifyTitleKey: LKey {
        switch self {
        case .sleep: .notifySleepTitle
        case .shutDown: .notifyShutDownTitle
        case .quit: .notifyQuitTitle
        }
    }

    var notifyBodyKey: LKey {
        switch self {
        case .sleep: .notifySleepBody
        case .shutDown: .notifyShutDownBody
        case .quit: .notifyQuitBody
        }
    }
}

/// Listenin üstündeki "bitince uyut, kapat ya da çık" bandı (madde 101 ve 516): seçim açıkken "Aktarımlar bitince Mac uyutulacak", geri sayımda
/// kalan saniye ve Şimdi Uyut. Tek satır: yüksekliği genişliğe bağlı değildir (tam metin ipucunda), en dar içerik
/// genişliğine sığar.
struct SleepWhenDoneBanner: View {
    let model: AppModel
    let settings: AppSettings

    var body: some View {
        if let action = model.whenDoneAction {
            if let seconds = model.sleepCountdown {
                bar(settings.t(action.countdownKey, seconds), action: action, showsSleepNow: true)
            } else {
                bar(settings.t(action.armedKey), action: action, showsSleepNow: false)
            }
        }
    }

    private func bar(_ text: String, action: WhenDoneAction, showsSleepNow: Bool) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Label(text, systemImage: action.symbol)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .help(text)
                    .layoutPriority(-1)
                Spacer(minLength: 4)
                if showsSleepNow {
                    Button(settings.t(action.nowKey)) { Task { await model.sleepNow() } }
                        .accessibilityIdentifier("descarcator.sleep.now")
                }
                Button(settings.t(.buttonCancel)) { model.whenDoneAction = nil }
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
