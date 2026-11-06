// SPDX-License-Identifier: GPL-3.0-only
import DescarcatorCore
import SwiftUI

/// Ana pencerenin üstündeki turuncu bant (madde 450, Copiator ve Curatare'den): uyarılara izin yokken ve bildirime bağlı
/// bir ayar açıkken neyin çalışmadığı (uyarılara izin var ama rozetler kapalıyken Dock ilerlemesi, madde 484), Sistem
/// Ayarları (ya da Uygulamalar dışındayken Finder'da Göster) ve "Sonra".
/// Ayrıntılar sütununun `safeAreaInset`'indedir: yüksekliği genişliğe bağlı değildir (başlık tek satır, açıklama her
/// zaman iki satırlık yer, düğmeler tek satır; tam metin ipucunda), en dar içerik genişliğine (290 nk) sığar.
struct NotificationPermissionBanner: View {
    let model: AppModel
    let settings: AppSettings

    var body: some View {
        if model.showsNotificationPermissionBanner {
            let detail = model.notificationBannerDetail
            VStack(spacing: 0) {
                HStack(alignment: .top, spacing: 10) {
                    Image(systemName: "bell.slash.fill")
                        .font(.title3)
                        .foregroundStyle(.orange)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 6) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(settings.t(model.notificationBannerTitle))
                                .font(.headline)
                                .lineLimit(1)
                            Text(detail)
                                .font(.callout)
                                .foregroundStyle(.secondary)
                                .lineLimit(2, reservesSpace: true)
                        }
                        .help(detail)
                        HStack(spacing: 8) {
                            Button(settings.t(NotificationPermissionButton.title(model.notificationPermissionAction))) {
                                model.performNotificationPermissionAction()
                            }
                            .buttonStyle(.glassProminent)
                            .accessibilityIdentifier("descarcator.permission.notifications.open")
                            Button(settings.t(.permissionLater)) { model.dismissNotificationPermissionBanner() }
                                .buttonStyle(.glass)
                                .accessibilityIdentifier("descarcator.permission.notifications.later")
                        }
                        .controlSize(.small)
                        .lineLimit(1)
                    }
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.orange.opacity(0.12))
                Divider()
            }
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("descarcator.permission.notifications")
        }
    }
}

/// Bant ve Ayarlar'daki düğmenin adı.
enum NotificationPermissionButton {
    static func title(_ action: NotificationPermissionAction) -> LKey {
        action == .showInFinder ? .buttonShowInFinder : .permissionOpenSettings
    }
}

/// Ayarlar › Genel › İzinler (madde 450): bildirim izninin durumu ve Sistem Ayarları düğmesi; açılınca durum yeniden
/// okunur.
struct PermissionSettingsSection: View {
    let model: AppModel
    let settings: AppSettings

    var body: some View {
        Section(settings.t(.settingsPermissionsSection)) {
            LabeledContent(settings.t(.settingsPermissionNotifications)) {
                HStack(spacing: 8) {
                    Label(settings.t(status.key), systemImage: status.symbol)
                        .foregroundStyle(status.color)
                        .lineLimit(1)
                        .accessibilityIdentifier("descarcator.settings.permission.notifications.status")
                    Button(settings.t(NotificationPermissionButton.title(model.notificationPermissionAction))) {
                        model.performNotificationPermissionAction()
                    }
                    .help(settings.t(model.notificationPermissionAction == .showInFinder
                                     ? .permissionNotificationsMoveApp : .permissionNotificationsAllow))
                    .accessibilityIdentifier("descarcator.settings.permission.notifications")
                }
            }
            // Madde 484: rozetler kapalıyken Dock ilerlemesi görünmez (Dock ilerlemesi kapalı olsa da söylenir).
            if model.badgesHideDockProgress {
                Label(settings.t(.permissionDockHiddenByBadges), systemImage: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("descarcator.settings.permission.dockBadges")
            }
            Text(settings.t(.settingsPermissionsNote))
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .task { await model.refreshNotificationPermission() }
    }

    private var status: (key: LKey, symbol: String, color: Color) {
        switch model.notificationPermissionState {
        case .allowed: (.permissionStatusAllowed, "checkmark.circle.fill", .green)
        case .notAllowed: (.permissionStatusNotAllowed, "exclamationmark.triangle.fill", .orange)
        case .notAsked: (.permissionStatusNotAsked, "questionmark.circle", .secondary)
        case .unknown: (.unknown, "questionmark.circle", .secondary)
        }
    }
}
