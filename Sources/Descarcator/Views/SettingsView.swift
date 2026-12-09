// SPDX-License-Identifier: GPL-3.0-only
import AppKit
import DescarcatorCore
import SwiftUI

struct SettingsView: View {
    @Environment(AppSettings.self) private var settings
    /// Seçili bölme; uyarıların Ayarları Aç düğmeleri değiştirir (madde 130).
    @Bindable private var navigation = SettingsNavigation.shared

    var body: some View {
        TabView(selection: $navigation.pane) {
            Tab(settings.t(.settingsGeneral), systemImage: "gearshape", value: SettingsPane.general) { GeneralSettings() }
            Tab(settings.t(.settingsTransfers), systemImage: "arrow.down.circle", value: SettingsPane.transfers) { TransferSettings() }
            Tab(settings.t(.settingsTorrents), systemImage: "point.3.connected.trianglepath.dotted", value: SettingsPane.torrents) {
                TorrentSettings()
            }
            Tab(settings.t(.settingsConnections), systemImage: "server.rack", value: SettingsPane.connections) { ConnectionSettings() }
            Tab(settings.t(.settingsNetwork), systemImage: "network", value: SettingsPane.network) { NetworkSettings() }
            Tab(settings.t(.settingsVolumes), systemImage: "externaldrive.connected.to.line.below", value: SettingsPane.volumes) {
                VolumeSettings()
            }
            Tab(settings.t(.settingsShortcuts), systemImage: "command", value: SettingsPane.shortcuts) { ShortcutSettings() }
            Tab(settings.t(.settingsEngines), systemImage: "cpu", value: SettingsPane.engines) { EngineSettings() }
        }
        .frame(width: 600, height: Self.contentHeight(screenHeight: NSScreen.main?.visibleFrame.height))
        .scenePadding()
    }

    /// Uzun ekranlardaki içerik yüksekliği.
    static let preferredHeight: CGFloat = 720
    /// SwiftUI'nin Ayarlar penceresinin gruplanmış forma kendiliğinden verdiği yükseklik (macOS 27.2'de ölçüldü).
    static let minimumHeight: CGFloat = 362
    /// Başlık çubuğu, sekme çubuğu (ikisi 88 nk) ve pencerenin kenar payı.
    static let windowChrome: CGFloat = 130

    /// Ayarlar penceresinin içerik yüksekliği. Yükseklik verilmezse SwiftUI pencereyi 362 nk'de bırakır: uzun bölmeler
    /// (Genel, Aktarımlar) birkaç satır gösterip kaydırılır. Pencere uzundur; sabit yüksekliği SwiftUI ekrana göre
    /// kısaltmadığından küçük ekranlarda ekrana sığacak kadar kısalır, içerik o zaman kaydırılır.
    static func contentHeight(screenHeight: CGFloat?) -> CGFloat {
        guard let screenHeight else { return preferredHeight }
        return max(minimumHeight, min(preferredHeight, screenHeight - windowChrome))
    }
}

struct GeneralSettings: View {
    @Environment(AppModel.self) private var model
    @Environment(AppSettings.self) private var settings
    @State private var confirmReset = false
    @State private var initialLanguage: AppLanguage?
    @State private var confirmFinderRefresh = false
    @State private var finderRefreshed = false

    var body: some View {
        @Bindable var settings = settings
        Form {
            Section {
                Picker(settings.t(.settingsLanguage), selection: $settings.language) {
                    ForEach(AppLanguage.allCases) { language in
                        Text("\(language.flag)  \(language.nativeName ?? settings.t(.languageSystem))").tag(language)
                    }
                }
                if let initialLanguage, initialLanguage != settings.language {
                    Label(settings.t(.restartMenuBarNotice), systemImage: "arrow.clockwise.circle")
                        .font(.caption)
                        .foregroundStyle(.orange)
                }
                Picker(settings.t(.settingsAppearance), selection: $settings.appearance) {
                    ForEach(AppAppearance.allCases) { appearance in
                        Label(settings.t(appearance.titleKey), systemImage: appearance.systemImage).tag(appearance)
                    }
                }
            }
            Section {
                Toggle(settings.t(.settingsNotify), isOn: $settings.notifyOnFinish)
                // Eşitlenmeyen elle çalışan çiftlerin hatırlatması (madde 116).
                Picker(selection: $settings.syncReminderDays) {
                    ForEach(SyncReminder.choices, id: \.self) { days in
                        Text(days == 0 ? settings.t(.settingsSyncReminderOff) : settings.t(.settingsSyncReminderDays, days)).tag(days)
                    }
                } label: {
                    Text(settings.t(.settingsSyncReminder))
                    Text(settings.t(.settingsSyncReminderNote))
                }
                .accessibilityIdentifier("descarcator.settings.syncReminder")
                Toggle(settings.t(.settingsMenuBar), isOn: $settings.showMenuBarIcon)
                Toggle(settings.t(.settingsMenuBarSpeed), isOn: $settings.showMenuBarSpeed)
                    .disabled(!settings.showMenuBarIcon)
                Toggle(settings.t(.settingsDockProgress), isOn: $settings.showDockProgress)
                Toggle(settings.t(.settingsDockSpeed), isOn: $settings.showDockSpeed)
                    .disabled(!settings.showDockProgress)
                Toggle(settings.t(.settingsConfirmQuit), isOn: $settings.confirmQuit)
                Toggle(isOn: $settings.holdToQuit) {
                    Text(settings.t(.settingsHoldToQuit))
                    Text(settings.t(.settingsHoldToQuitNote))
                }
                .accessibilityIdentifier("descarcator.settings.holdToQuit")
            }
            // Bildirim izni (madde 450): bildirimler, bitiş sesi ve Dock ilerlemesi ona bağlıdır.
            PermissionSettingsSection(model: model, settings: settings)
            // Uyku ve güç (Copiator'dan): değişiklikler aktarımlar sürerken hemen uygulanır.
            Section(settings.t(.settingsPowerSection)) {
                Toggle(isOn: $settings.preventSleep) {
                    Text(settings.t(.settingsPreventSleep))
                    Text(settings.t(.settingsPreventSleepNote, SleepBadgeText.releaseGraceSeconds))
                }
                .accessibilityIdentifier("descarcator.settings.preventSleep")
                Toggle(isOn: $settings.keepDisplayAwake) {
                    Text(settings.t(.settingsKeepDisplayAwake))
                    Text(settings.t(.settingsKeepDisplayAwakeNote))
                }
                .disabled(!settings.preventSleep)
                .accessibilityIdentifier("descarcator.settings.keepDisplayAwake")
                // Pil kritik seviyede (madde 445): uyku engelinden bağımsızdır.
                Toggle(isOn: $settings.pauseOnCriticalBattery) {
                    Text(settings.t(.settingsPauseOnCriticalBattery))
                    Text(settings.t(.settingsPauseOnCriticalBatteryNote, settings.percent(Double(PowerAdvisor.criticalBatteryPercent) / 100)))
                }
                .accessibilityIdentifier("descarcator.settings.pauseOnCriticalBattery")
            }
            // Bitince diski çıkar ve Mac'i uyut (madde 80, 101).
            WhenDoneSettingsSection(model: model, settings: settings)
            Section {
                // Gerçek durum macOS'ten okunur (onay bekliyorsa da açık gösterilir).
                LabeledContent {
                    Toggle(settings.t(.settingsStartAtLogin), isOn: Binding(get: { model.startsAtLogin }, set: { model.setStartAtLogin($0) }))
                        .labelsHidden()
                        .toggleStyle(.switch)
                } label: {
                    Text(settings.t(.settingsStartAtLogin))
                    Text(settings.t(.settingsStartAtLoginNote))
                }
                if model.loginItemStatus == .requiresApproval {
                    LabeledContent {
                        Button(settings.t(.loginItemOpenSettings)) { model.loginItem.openSystemSettings() }
                    } label: {
                        Text(settings.t(.loginItemRequiresApproval))
                            .font(.caption)
                            .foregroundStyle(.orange)
                    }
                }
            }
            Section {
                LabeledContent(settings.t(.settingsDefaultApp)) {
                    Button(settings.t(.settingsDefaultAppButton)) { model.makeDefaultApp() }
                        .accessibilityIdentifier("descarcator.settings.defaultApp")
                }
                Text(settings.t(.settingsDefaultAppNote))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            // Finder belge simgeleri: Launch Services kaydını yeniler, Finder ve Dock'u yeniden başlatır (Arhivar 1.6.1 ile aynı).
            Section {
                LabeledContent(settings.t(.settingsFinderIcons)) {
                    Button(settings.t(.finderIconsRefresh)) { confirmFinderRefresh = true }
                        .accessibilityIdentifier("descarcator.settings.finderIcons")
                }
                if finderRefreshed {
                    Label(settings.t(.finderIconsDone), systemImage: "checkmark.circle")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Text(settings.t(.finderIconsFooter))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Text(settings.t(.finderIconsCacheNote))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                // Kök gerektiren önbellek temizliği uygulamaya gömülmez; komut seçilebilir metin olarak gösterilir.
                Text(FinderIconRefresh.cacheClearCommand)
                    .font(.caption.monospaced())
                    .textSelection(.enabled)
            }
            // Chrome ve Edge eklentisi (madde 8).
            BrowserExtensionSection(model: model, settings: settings)
            // Uygulama güncellemeleri (Verificator'dan uyarlandı).
            AppUpdateSection(model: model, settings: settings)
            // Ayarları başka bir Mac'e taşıma (madde 84).
            SettingsTransferSection(model: model, settings: settings)
            Section {
                Button(settings.t(.settingsReset), role: .destructive) { confirmReset = true }
            }
        }
        .formStyle(.grouped)
        .sheet(item: Binding(get: { model.settingsImport }, set: { model.settingsImport = $0 })) { preview in
            SettingsImportSheet(preview: preview).environment(model).environment(settings)
        }
        .onAppear {
            if initialLanguage == nil { initialLanguage = settings.language }
            model.refreshLoginItemStatus()
        }
        .onChange(of: settings.language) { old, new in
            guard old != new, new != initialLanguage else { return }
            model.alert = AlertItem(title: settings.t(.restartWarningTitle), message: settings.t(.restartMenuBarNotice))
        }
        .onChange(of: settings.showMenuBarIcon) { model.onActivityChange?() }
        .onChange(of: settings.showDockProgress) { model.onActivityChange?() }
        .onChange(of: settings.showDockSpeed) { model.onActivityChange?() }
        .onChange(of: settings.preventSleep) { model.sleepSettingsChanged() }
        .onChange(of: settings.keepDisplayAwake) { model.sleepSettingsChanged() }
        .onChange(of: settings.pauseOnCriticalBattery) { model.updateBatteryHold() }
        .confirmationDialog(settings.t(.settingsResetConfirm), isPresented: $confirmReset) {
            Button(settings.t(.settingsReset), role: .destructive) { model.resetAllSettings() }
            Button(settings.t(.buttonCancel), role: .cancel) {}
        }
        .confirmationDialog(settings.t(.finderIconsConfirm), isPresented: $confirmFinderRefresh, titleVisibility: .visible) {
            Button(settings.t(.finderIconsRefresh)) {
                FinderIconRefresh.refresh()
                finderRefreshed = true
            }
            Button(settings.t(.buttonCancel), role: .cancel) {}
        }
    }
}

struct TransferSettings: View {
    @Environment(AppModel.self) private var model
    @Environment(AppSettings.self) private var settings

    var body: some View {
        @Bindable var settings = settings
        Form {
            Section {
                LabeledContent(settings.t(.settingsDownloadFolder)) {
                    HStack {
                        Text(OpenSafety.visibleName(settings.downloadDirectory.path))
                            .lineLimit(1)
                            .truncationMode(.head)
                            .help(settings.downloadDirectory.path)
                        Button(settings.t(.buttonChoose)) {
                            if let url = TorrentPanels.chooseFolder(settings: settings, current: settings.downloadDirectory) {
                                settings.downloadDirectory = url
                                model.applyEngineSettings()
                            }
                        }
                    }
                }
                // Madde 453: disk ana aktörün dışında okunur.
                .task(id: settings.downloadDirectory.path) { await model.refreshDiskEncryption(for: settings.downloadDirectory.path) }
                let diskNote = model.diskEncryptionNote(for: settings.downloadDirectory.path)
                if diskNote != .none {
                    DiskEncryptionNoteView(note: diskNote, settings: settings, identifier: "descarcator.settings.diskEncryption")
                }
            }
            FolderRulesSection(model: model, settings: settings)
            Section {
                Stepper(value: $settings.maxActiveDownloads, in: AppSettings.activeDownloadRange) {
                    LabeledContent(settings.t(.settingsMaxActive), value: String(settings.maxActiveDownloads))
                }
                Stepper(value: $settings.connectionsPerServer, in: AppSettings.connectionsRange) {
                    LabeledContent(settings.t(.settingsConnectionsPerServer), value: String(settings.connectionsPerServer))
                }
                Text(settings.t(.settingsConnectionsNote))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                // Madde 108: yarıda kalan rclone aktarımları açılışta sıraya geri girer (varsayılan kapalı).
                Toggle(isOn: $settings.resumeInterruptedAtLaunch) {
                    Text(settings.t(.settingsResumeInterrupted))
                    Text(settings.t(.settingsResumeInterruptedNote))
                }
                .accessibilityIdentifier("descarcator.settings.resumeInterruptedAtLaunch")
            }
            Section(settings.t(.settingsSpeedLimits)) {
                LimitField(title: settings.t(.settingsDownloadLimit), value: $settings.downloadLimitKB, settings: settings)
                LimitField(title: settings.t(.settingsUploadLimit), value: $settings.uploadLimitKB, settings: settings)
                Text(settings.t(.settingsSpeedLimitNote))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            FinishActionsSection(settings: settings, gatekeeperOff: model.gatekeeperOff)
            AlternativeSpeedSection(model: model, settings: settings)
            LabelGroupsSection(model: model, settings: settings)
            ExclusionsSection(settings: settings)
        }
        .formStyle(.grouped)
        // Madde 446: Gatekeeper'ın durumu ana aktörün dışında okunur (birkaç dakika saklanır).
        .task { await model.refreshGatekeeperStatus() }
        .onChange(of: settings.maxActiveDownloads) { model.applyEngineSettings() }
        .onChange(of: settings.downloadLimitKB) { model.applySpeedLimits() }
        .onChange(of: settings.uploadLimitKB) { model.applySpeedLimits() }
        .onChange(of: settings.connectionsPerServer) {
            // Sunucu başına bağlantı aria2'de yalnızca açılışta ayarlanır.
            model.restartEngine(.aria2)
        }
    }
}

/// Atlanan dosyalar (madde 40): klasör aktarımlarında ve eşitlemelerinde atlanan adlar, her satırda bir desen. Alanın
/// yüksekliği sabittir (uzun listeler kendi içinde kaydırılır); geçersiz satırlar adıyla gösterilir ve kullanılmaz.
struct ExclusionsSection: View {
    @Bindable var settings: AppSettings
    /// Düzen testleri: alan bu metinle açılır (geçersiz satırlar da gösterilir).
    var previewText: String?
    @State private var text = ""
    @State private var invalid: [String] = []
    @State private var loaded = false

    var body: some View {
        Section(settings.t(.settingsSkippedFiles)) {
            Toggle(settings.t(.settingsSkipEnabled), isOn: $settings.transferExclusionsEnabled)
            TextEditor(text: $text)
                .font(.body.monospaced())
                .frame(height: 120)
                .disabled(!settings.transferExclusionsEnabled)
                .accessibilityLabel(settings.t(.settingsSkippedFiles))
                .accessibilityIdentifier("descarcator.settings.exclusions")
                .onChange(of: text) { _, newText in
                    guard loaded else { return }
                    let parsed = TransferExclusions.parse(newText)
                    invalid = parsed.invalid
                    if parsed.patterns != settings.transferExclusionPatterns { settings.transferExclusionPatterns = parsed.patterns }
                }
            if !invalid.isEmpty {
                Label(settings.t(.settingsSkipInvalid, invalid.map(OpenSafety.visibleName).joined(separator: ", ")),
                      systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.orange)
                    .lineLimit(2)
                    .help(invalid.joined(separator: "\n"))
            }
            Text(settings.t(.settingsSkipNote))
                .font(.caption)
                .foregroundStyle(.secondary)
            Button(settings.t(.settingsSkipReset)) {
                settings.resetTransferExclusions()
                text = settings.transferExclusionPatterns.joined(separator: "\n")
                invalid = []
            }
            .disabled(settings.transferExclusionPatterns == TransferExclusions.defaultPatterns && invalid.isEmpty)
            // Madde 81: hazır listeler, ekledikleriyle; eksik desenler düzenlenebilir listenin sonuna eklenir.
            Text(settings.t(.settingsSkipPresets))
            ForEach(ExclusionPreset.allCases) { preset in
                let added = preset.isIncluded(in: settings.transferExclusionPatterns)
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(settings.t(preset.titleKey))
                        Text(preset.patterns.joined(separator: "  "))
                            .font(.caption.monospaced())
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                            .help(preset.patterns.joined(separator: "\n"))
                    }
                    Spacer(minLength: 4)
                    Button(settings.t(added ? .settingsSkipPresetAdded : .settingsSkipPresetAdd)) { add(preset) }
                        .fixedSize()
                        .disabled(added || !settings.transferExclusionsEnabled)
                        .accessibilityIdentifier("descarcator.settings.exclusionPreset.\(preset.rawValue)")
                }
            }
            // Madde 103: klasör yüklemelerinde sembolik bağlar (eşitlemede çiftin kendi seçeneği vardır).
            Picker(settings.t(.settingsUploadSymlinks), selection: $settings.uploadSymlinks) {
                ForEach(SymlinkMode.allCases) { mode in
                    Text(settings.t(mode.titleKey)).tag(mode)
                }
            }
            .accessibilityIdentifier("descarcator.settings.uploadSymlinks")
            Text(settings.t(.settingsSymlinksNote))
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .onAppear {
            text = previewText ?? settings.transferExclusionPatterns.joined(separator: "\n")
            invalid = TransferExclusions.parse(text).invalid
            loaded = true
        }
    }

    /// Listede olmayan desenler metnin sonuna eklenir (geçersiz satırlar olduğu gibi kalır; `onChange` ayarı yazar).
    private func add(_ preset: ExclusionPreset) {
        let missing = preset.patterns.filter { !settings.transferExclusionPatterns.contains($0) }
        guard !missing.isEmpty else { return }
        text = (text.isEmpty || text.hasSuffix("\n") ? text : text + "\n") + missing.joined(separator: "\n")
    }
}

extension ExclusionPreset {
    var titleKey: LKey {
        switch self {
        case .developer: .excludePresetDeveloper
        case .versionControl: .excludePresetVersionControl
        case .caches: .excludePresetCaches
        case .macOSSystem: .excludePresetMacOS
        }
    }
}

extension SymlinkMode {
    var titleKey: LKey {
        switch self {
        case .skip: .symlinkSkip
        case .links: .symlinkLinks
        case .follow: .symlinkFollow
        }
    }
}

/// KB/sn sınırı; 0 sınırsız (aralık 0'dan başlıyorsa).
private struct LimitField: View {
    let title: String
    @Binding var value: Int
    let settings: AppSettings
    var range: ClosedRange<Int> = AppSettings.speedLimitRange
    var identifier: String?

    var body: some View {
        LabeledContent(title) {
            HStack(spacing: 6) {
                TextField(title, value: $value, format: .number)
                    .labelsHidden()
                    .multilineTextAlignment(.trailing)
                    .frame(width: 90)
                    .onChange(of: value) { _, new in
                        let clamped = min(max(new, range.lowerBound), range.upperBound)
                        if clamped != new { value = clamped }
                    }
                    .accessibilityIdentifier(identifier ?? "")
                Text(settings.t(.unitKBps)).foregroundStyle(.secondary)
                Text(value == 0 ? settings.t(.settingsUnlimited) : "")
                    .foregroundStyle(.secondary)
                    .frame(width: 80, alignment: .leading)
            }
        }
    }
}

/// Alternatif hız sınırları (madde 14): kip, kendi sınırları ve isteğe bağlı zamanlama (günler, başlangıç ve bitiş saati).
struct AlternativeSpeedSection: View {
    let model: AppModel
    @Bindable var settings: AppSettings

    var body: some View {
        Section(settings.t(.settingsAltSpeed)) {
            Toggle(isOn: Binding(get: { settings.altSpeedEnabled }, set: { model.setAlternativeSpeed($0) })) {
                Label(settings.t(.settingsAltSpeedOn), systemImage: settings.altSpeedEnabled ? "tortoise.fill" : "tortoise")
            }
            .accessibilityIdentifier("descarcator.settings.altSpeed")
            LimitField(title: settings.t(.settingsDownloadLimit), value: $settings.altDownloadLimitKB, settings: settings,
                       range: AlternativeSpeed.limitRange, identifier: "descarcator.settings.altDownload")
            LimitField(title: settings.t(.settingsUploadLimit), value: $settings.altUploadLimitKB, settings: settings,
                       range: AlternativeSpeed.limitRange, identifier: "descarcator.settings.altUpload")
            Text(settings.t(.settingsAltSpeedNote))
                .font(.caption)
                .foregroundStyle(.secondary)
            Toggle(settings.t(.settingsAltSchedule), isOn: $settings.altSpeedScheduled)
                .accessibilityIdentifier("descarcator.settings.altSchedule")
            if settings.altSpeedScheduled {
                LabeledContent(settings.t(.settingsAltScheduleFrom)) {
                    MinuteOfDayPicker(minutes: $settings.altSpeedStart, settings: settings)
                }
                LabeledContent(settings.t(.settingsAltScheduleTo)) {
                    MinuteOfDayPicker(minutes: $settings.altSpeedEnd, settings: settings)
                }
                LabeledContent(settings.t(.settingsAltScheduleDays)) {
                    WeekdayPicker(days: $settings.altSpeedDays, settings: settings)
                }
                if settings.altSpeedDays == 0 {
                    Label(settings.t(.settingsAltScheduleNoDays), systemImage: "exclamationmark.triangle")
                        .foregroundStyle(.orange)
                }
                Text(settings.t(.settingsAltScheduleNote))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .onChange(of: settings.altDownloadLimitKB) { model.applySpeedLimits() }
        .onChange(of: settings.altUploadLimitKB) { model.applySpeedLimits() }
        .onChange(of: settings.altSpeedSchedule) { model.speedScheduleChanged() }
        .onChange(of: settings.altSpeedScheduled) { model.speedScheduleChanged() }
    }
}

/// Günün bir saati (gece yarısından dakika), dilin saat biçimiyle.
private struct MinuteOfDayPicker: View {
    @Binding var minutes: Int
    let settings: AppSettings

    var body: some View {
        DatePicker(selection: Binding(get: { Self.date(for: minutes) }, set: { minutes = Self.minutes(of: $0) }),
                   displayedComponents: .hourAndMinute) { EmptyView() }
            .labelsHidden()
            .datePickerStyle(.field)
            .environment(\.locale, settings.locale)
            .fixedSize()
    }

    static func date(for minutes: Int) -> Date {
        Calendar.current.date(bySettingHour: minutes / 60, minute: minutes % 60, second: 0, of: Date(timeIntervalSinceReferenceDate: 0))
            ?? Date(timeIntervalSinceReferenceDate: 0)
    }

    static func minutes(of date: Date) -> Int {
        let parts = Calendar.current.dateComponents([.hour, .minute], from: date)
        return min(max((parts.hour ?? 0) * 60 + (parts.minute ?? 0), SpeedSchedule.minuteRange.lowerBound), SpeedSchedule.minuteRange.upperBound)
    }
}

/// Haftanın günleri (dilin kısa adları ve haftanın ilk günüyle); bit maskesi Transmission'ınkiyle aynıdır.
struct WeekdayPicker: View {
    @Binding var days: Int
    let settings: AppSettings

    var body: some View {
        var calendar = Calendar(identifier: .gregorian)
        calendar.locale = settings.locale
        let short = calendar.veryShortStandaloneWeekdaySymbols
        let full = calendar.standaloneWeekdaySymbols
        let order = (0..<7).map { (calendar.firstWeekday - 1 + $0) % 7 + 1 }
        return HStack(spacing: 2) {
            ForEach(order, id: \.self) { weekday in
                Toggle(isOn: Binding(get: { days & SpeedSchedule.bit(weekday: weekday) != 0 },
                                     set: { on in
                                         let bit = SpeedSchedule.bit(weekday: weekday)
                                         days = on ? days | bit : days & ~bit
                                     })) {
                    Text(short[weekday - 1])
                        .frame(minWidth: 14)
                }
                .toggleStyle(.button)
                .controlSize(.small)
                .help(full[weekday - 1])
                .accessibilityLabel(full[weekday - 1])
            }
        }
        .accessibilityIdentifier("descarcator.settings.altDays")
    }
}

/// Dakika alanı (sınırlara oturtulur); yanında süre dilin biçimiyle yazılır ("45 dk", "1 sa 30 dk").
private struct MinutesField: View {
    let title: String
    @Binding var value: Int
    let range: ClosedRange<Int>
    let settings: AppSettings

    var body: some View {
        LabeledContent(title) {
            HStack(spacing: 6) {
                TextField(title, value: $value, format: .number.grouping(.never))
                    .labelsHidden()
                    .multilineTextAlignment(.trailing)
                    .frame(width: 70)
                    .onChange(of: value) { _, new in
                        let clamped = min(max(new, range.lowerBound), range.upperBound)
                        if clamped != new { value = clamped }
                    }
                Text(settings.duration(seconds: value * 60))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .frame(minWidth: 90, alignment: .leading)
            }
        }
    }
}

/// Sınırlara oturtulan sayı alanı.
private struct NumberField: View {
    let title: String
    @Binding var value: Int
    let range: ClosedRange<Int>

    var body: some View {
        LabeledContent(title) {
            TextField(title, value: $value, format: .number.grouping(.never))
                .labelsHidden()
                .multilineTextAlignment(.trailing)
                .frame(width: 70)
                .onChange(of: value) { _, new in
                    let clamped = min(max(new, range.lowerBound), range.upperBound)
                    if clamped != new { value = clamped }
                }
        }
    }
}

/// Eş kapısı sınaması (madde 17): yalnızca düğmeye basınca, Transmission'ın dış sınama hizmetine sorulur; satır bunu söyler.
struct PortCheckRow: View {
    let model: AppModel
    let settings: AppSettings

    var body: some View {
        LabeledContent {
            HStack(spacing: 8) {
                status
                Button(settings.t(.settingsPortCheckButton)) { Task { await model.checkPeerPort() } }
                    .disabled(model.portCheck == .checking || model.engineStates[.transmission]?.isRunning != true)
                    .accessibilityIdentifier("descarcator.settings.portCheck")
            }
        } label: {
            Text(settings.t(.settingsPortCheck))
            Text(settings.t(.settingsPortCheckNote))
        }
        if case .closed = model.portCheck, let cause = model.portFirewallCause, cause != .none {
            FirewallCauseRow(model: model, settings: settings, cause: cause)
        }
    }

    @ViewBuilder
    private var status: some View {
        switch model.portCheck {
        case .idle:
            EmptyView()
        case .checking:
            ProgressView().controlSize(.small)
        case .open(let port):
            Label(settings.t(.settingsPortOpen, port), systemImage: "checkmark.circle.fill")
                .foregroundStyle(.green)
                .lineLimit(1)
        case .closed(let port):
            Label(settings.t(.settingsPortClosed, port), systemImage: "xmark.circle.fill")
                .foregroundStyle(.orange)
                .lineLimit(1)
        case .failed(let message):
            Label(settings.t(.settingsPortCheckFailed), systemImage: "exclamationmark.triangle.fill")
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .help(message)
        }
    }
}

/// Şifrelenmemiş çıkarılabilir disk notu (madde 453): klasör satırının altında gri, kısa; yalnızca bilgi verir. Disk,
/// satırın `.task(id:)`'si ile okunur (`AppModel.refreshDiskEncryption`).
struct DiskEncryptionNoteView: View {
    let note: AppModel.DiskEncryptionNote
    let settings: AppSettings
    let identifier: String

    var body: some View {
        let text = note == .notMacFormatted ? settings.t(.diskUnencryptedNoteNotMac) : settings.t(.diskUnencryptedNote)
        Label(text, systemImage: "lock.open")
            .font(.caption)
            .foregroundStyle(.secondary)
            .lineLimit(3)
            .fixedSize(horizontal: false, vertical: true)
            .help(text)
            .accessibilityIdentifier(identifier)
    }
}

/// Kapalı kapının macOS güvenlik duvarıyla ilgili nedeni (madde 452). "Komutu Kopyala" engeli kaldıran tek satırlık
/// `sudo … --unblockapp` komutunu panoya yazar; uygulama yetki istemez, hiçbir ayarı değiştirmez. "Tüm gelen bağlantıları
/// engelle" açıkken uygulama izni işe yaramaz: komut gösterilmez, yalnızca Sistem Ayarları'ndaki yer söylenir.
struct FirewallCauseRow: View {
    let model: AppModel
    let settings: AppSettings
    let cause: ApplicationFirewall.Cause

    var body: some View {
        let text = switch cause {
        case .blocksApp: settings.t(.settingsFirewallBlocksApp)
        case .blocksAll: settings.t(.settingsFirewallBlocksAll)
        case .none, .unknown: settings.t(.settingsFirewallUnknown)
        }
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Label(text, systemImage: "shield.lefthalf.filled")
                .font(.caption)
                .foregroundStyle(cause == .unknown ? AnyShapeStyle(.secondary) : AnyShapeStyle(.orange))
                .lineLimit(3)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityIdentifier("descarcator.settings.firewallCause")
            if cause != .blocksAll, let command = model.firewallUnblockCommand {
                Button(settings.t(.settingsFirewallCopyCommand)) { model.copyFirewallCommand() }
                    .controlSize(.small)
                    .help(settings.t(.settingsFirewallCopyHelp, command))
                    .accessibilityIdentifier("descarcator.settings.firewallCopy")
            }
        }
    }
}

/// Ek izleyiciler (madde 513): her satırda bir adres; geçerli olanlar her açık torrente eklenir. Alanın yüksekliği
/// sabittir; kullanılmayan satırlar adıyla gösterilir.
struct ExtraTrackersSection: View {
    let model: AppModel
    @Bindable var settings: AppSettings
    /// Düzen testleri: alan bu metinle açılır (geçersiz satırlar da gösterilir).
    var previewText: String?
    @State private var text = ""
    @State private var rejected: [String] = []
    @State private var loaded = false
    /// Alan elle değiştirildi ve henüz uygulanmadı: yalnızca o zaman ayara yazılır (Tüm Ayarları Sıfırla'dan sonra alandaki
    /// eski liste geri yazılmaz).
    @State private var edited = false

    static let applyDelay: Duration = .seconds(1)

    /// Ayar başka yerden değişti (Tüm Ayarları Sıfırla): bekleyen bir düzenleme yoksa alan onu gösterir. Alandaki metin
    /// ayarla aynı listeyi veriyorsa (geçersiz satırlar, boşluklar) dokunulmaz.
    private func reloadIfStale() {
        guard loaded, !edited, previewText == nil, ExtraTrackers.parse(text).addresses != settings.extraTrackers else { return }
        text = settings.extraTrackers.joined(separator: "\n")
    }

    private func apply() {
        guard loaded, edited else { return }
        edited = false
        model.pendingExtraTrackerText = nil
        let addresses = ExtraTrackers.parse(text).addresses
        guard addresses != settings.extraTrackers else { return }
        settings.extraTrackers = addresses
        model.applyEngineSettings()
    }

    var body: some View {
        Section(settings.t(.settingsExtraTrackers)) {
            TextEditor(text: $text)
                .font(.body.monospaced())
                .frame(height: 96)
                .autocorrectionDisabled()
                .accessibilityLabel(settings.t(.settingsExtraTrackers))
                .accessibilityIdentifier("descarcator.settings.extraTrackers")
                .onChange(of: text) { _, newText in
                    guard loaded else { return }
                    rejected = ExtraTrackers.parse(newText).rejected
                    if previewText == nil, ExtraTrackers.parse(newText).addresses != settings.extraTrackers { edited = true }
                    // Bekleyen düzenleme çıkışta ayara yazılır (alan eski listeye döndüyse de son metin tutulur).
                    if previewText == nil, edited { model.pendingExtraTrackerText = newText }
                }
                // Yazarken her karakter geçerli bir adrestir ("udp://tracker.o", "udp://tracker.op", …): liste motora yazma
                // durunca bir kez gider. Yoksa Transmission herkese açık torrentleri yarım yazılmış adların çözüldüğü yabancı
                // sunuculara duyururdu.
                .task(id: text) {
                    try? await Task.sleep(for: Self.applyDelay)
                    guard !Task.isCancelled else { return }
                    apply()
                }
                .onDisappear { apply() }
            if !rejected.isEmpty {
                Label(settings.t(.settingsExtraTrackersInvalid, rejected.map(OpenSafety.visibleName).joined(separator: ", ")),
                      systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.orange)
                    .lineLimit(2)
                    .help(rejected.map(OpenSafety.visibleName).joined(separator: "\n"))
            }
            Text(settings.t(.settingsExtraTrackersNote))
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .onAppear {
            guard !loaded else { return reloadIfStale() }
            text = previewText ?? settings.extraTrackers.joined(separator: "\n")
            rejected = ExtraTrackers.parse(text).rejected
            loaded = true
        }
        .onChange(of: settings.extraTrackers) { reloadIfStale() }
    }
}

/// Eş engelleme listesi (madde 20): adres yalnızca https; liste Transmission tarafından indirilir, yalnızca açıkken.
private struct BlocklistSection: View {
    let model: AppModel
    @Bindable var settings: AppSettings

    var body: some View {
        Section(settings.t(.settingsBlocklist)) {
            Toggle(settings.t(.settingsBlocklistEnabled), isOn: $settings.blocklistEnabled)
                .onChange(of: settings.blocklistEnabled) { model.applyEngineSettings() }
            if settings.blocklistEnabled {
                LabeledContent(settings.t(.settingsBlocklistURL)) {
                    TextField(settings.t(.settingsBlocklistURL), text: $settings.blocklistURL, prompt: Text(verbatim: "https://"))
                        .labelsHidden()
                        .autocorrectionDisabled()
                        .frame(maxWidth: 320)
                        .onSubmit { model.applyEngineSettings() }
                        .accessibilityIdentifier("descarcator.settings.blocklistURL")
                }
                if !settings.blocklistURL.isEmpty, Blocklist.validatedURL(settings.blocklistURL) == nil {
                    Text(settings.t(.settingsBlocklistInvalid))
                        .font(.caption)
                        .foregroundStyle(.orange)
                }
                Toggle(settings.t(.settingsBlocklistWeekly), isOn: $settings.blocklistWeekly)
                LabeledContent {
                    HStack(spacing: 8) {
                        if model.blocklistState == .updating { ProgressView().controlSize(.small) }
                        Button(settings.t(.settingsBlocklistUpdate)) {
                            model.applyEngineSettings()
                            Task { await model.updateBlocklist() }
                        }
                        .disabled(model.blocklistState == .updating || Blocklist.validatedURL(settings.blocklistURL) == nil
                                  || model.engineStates[.transmission]?.isRunning != true)
                        .accessibilityIdentifier("descarcator.settings.blocklistUpdate")
                    }
                } label: {
                    Text(statusText)
                        .lineLimit(2)
                        .foregroundStyle(isFailure ? AnyShapeStyle(.orange) : AnyShapeStyle(.secondary))
                        .help(statusText)
                }
            }
            Text(settings.t(.settingsBlocklistNote))
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private var isFailure: Bool { if case .failed = model.blocklistState { true } else { false } }

    private var statusText: String {
        if case .failed(let message) = model.blocklistState { return settings.t(.settingsBlocklistFailed, message) }
        guard let date = settings.blocklistLastUpdate else { return settings.t(.settingsBlocklistNever) }
        return settings.t(.settingsBlocklistRules, model.blocklistRules ?? 0, settings.date(date))
    }
}

/// Ayarlar › Torrentler: ekleme, gönderim (oran, boşta kalma, bitince kaldırma), sıralar ve ağ.
struct TorrentSettings: View {
    @Environment(AppModel.self) private var model
    @Environment(AppSettings.self) private var settings

    var body: some View {
        @Bindable var settings = settings
        Form {
            Section(settings.t(.settingsAddingTorrents)) {
                Toggle(settings.t(.settingsStartAdded), isOn: $settings.startAddedTorrents)
                Toggle(isOn: $settings.showAddTorrentWindow) {
                    Text(settings.t(.settingsShowAddWindow))
                    Text(settings.t(.settingsShowAddWindowNote))
                }
                // Yarım indirmeler için ayrı klasör (madde 22): yalnızca kullanıcı bir klasör seçince açılır.
                Toggle(isOn: Binding(get: { settings.incompleteDirectory != nil }, set: { on in
                    if !on {
                        model.setIncompleteFolder(nil)
                    } else if let url = TorrentPanels.chooseFolder(settings: settings, current: settings.downloadDirectory) {
                        model.setIncompleteFolder(url)
                    }
                })) {
                    Text(settings.t(.settingsIncompleteFolder))
                    Text(settings.t(.settingsIncompleteFolderNote))
                }
                if let incomplete = settings.incompleteDirectory {
                    LabeledContent(settings.t(.settingsIncompleteFolderPath)) {
                        HStack {
                            Text(OpenSafety.visibleName(incomplete.path))
                                .lineLimit(1)
                                .truncationMode(.head)
                                .help(incomplete.path)
                            Button(settings.t(.buttonChoose)) {
                                if let url = TorrentPanels.chooseFolder(settings: settings, current: incomplete) { model.setIncompleteFolder(url) }
                            }
                        }
                    }
                }
            }
            TorrentFilesSection(model: model, settings: settings)
            Section(settings.t(.settingsSeeding)) {
                Toggle(settings.t(.settingsSeedRatio), isOn: $settings.seedRatioEnabled)
                if settings.seedRatioEnabled {
                    Stepper(value: $settings.seedRatioLimit, in: 0.1...100, step: 0.1) {
                        LabeledContent(settings.t(.settingsSeedRatioValue), value: settings.ratio(settings.seedRatioLimit))
                    }
                }
                Toggle(settings.t(.settingsIdleSeeding), isOn: $settings.idleSeedingEnabled)
                if settings.idleSeedingEnabled {
                    MinutesField(title: settings.t(.settingsIdleSeedingMinutes), value: $settings.idleSeedingMinutes,
                                 range: TransmissionConfiguration.Settings.idleRange, settings: settings)
                }
                Toggle(isOn: $settings.removeFinishedSeeding) {
                    Text(settings.t(.settingsRemoveFinishedSeeding))
                    Text(settings.t(.settingsRemoveFinishedSeedingNote))
                }
            }
            Section(settings.t(.settingsQueue)) {
                Toggle(settings.t(.settingsSeedQueue), isOn: $settings.seedQueueEnabled)
                if settings.seedQueueEnabled {
                    Stepper(value: $settings.seedQueueSize, in: TransmissionConfiguration.Settings.queueRange) {
                        LabeledContent(settings.t(.settingsSeedQueueSize), value: String(settings.seedQueueSize))
                    }
                }
                Toggle(settings.t(.settingsStalledQueue), isOn: $settings.stalledQueueEnabled)
                if settings.stalledQueueEnabled {
                    MinutesField(title: settings.t(.settingsStalledMinutes), value: $settings.stalledMinutes,
                                 range: TransmissionConfiguration.Settings.stalledRange, settings: settings)
                }
                Text(settings.t(.settingsQueueNote))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Section(settings.t(.settingsNetwork)) {
                LabeledContent(settings.t(.settingsPeerPort)) {
                    if settings.peerPortRandomOnStart {
                        Text(model.activePeerPort.map { String($0) } ?? "–")
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                            .help(settings.t(.settingsPeerPortThisSession))
                    } else {
                        TextField(settings.t(.settingsPeerPort), value: $settings.peerPort, format: .number.grouping(.never))
                            .labelsHidden()
                            .multilineTextAlignment(.trailing)
                            .frame(width: 90)
                    }
                }
                Toggle(isOn: $settings.peerPortRandomOnStart) {
                    Text(settings.t(.settingsRandomPort))
                    Text(settings.t(.settingsRandomPortNote))
                }
                PortCheckRow(model: model, settings: settings)
                Toggle(settings.t(.settingsPortForwarding), isOn: $settings.portForwarding)
                Toggle(isOn: $settings.utpEnabled) {
                    Text(settings.t(.settingsUTP))
                    Text(settings.t(.settingsUTPNote))
                }
                NumberField(title: settings.t(.settingsPeerLimitGlobal), value: $settings.peerLimitGlobal,
                            range: TransmissionConfiguration.Settings.peerLimitGlobalRange)
                NumberField(title: settings.t(.settingsPeerLimitPerTorrent), value: $settings.peerLimitPerTorrent,
                            range: TransmissionConfiguration.Settings.peerLimitPerTorrentRange)
                Toggle(settings.t(.settingsDHT), isOn: $settings.dht)
                Toggle(settings.t(.settingsPEX), isOn: $settings.pex)
                Toggle(settings.t(.settingsLPD), isOn: $settings.lpd)
                Picker(settings.t(.settingsEncryption), selection: $settings.encryption) {
                    ForEach(TransmissionConfiguration.Encryption.allCases, id: \.self) { mode in
                        Text(settings.t(mode.titleKey)).tag(mode)
                    }
                }
            }
            BlocklistSection(model: model, settings: settings)
            ExtraTrackersSection(model: model, settings: settings)
            Section {
                Text(settings.t(.settingsTorrentNote))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .onChange(of: settings.seedRatioEnabled) { model.applyEngineSettings() }
        .onChange(of: settings.startAddedTorrents) { model.applyEngineSettings() }
        .onChange(of: settings.seedRatioLimit) { model.applyEngineSettings() }
        .onChange(of: settings.idleSeedingEnabled) { model.applyEngineSettings() }
        .onChange(of: settings.idleSeedingMinutes) { model.applyEngineSettings() }
        .onChange(of: settings.seedQueueEnabled) { model.applyEngineSettings() }
        .onChange(of: settings.seedQueueSize) { model.applyEngineSettings() }
        .onChange(of: settings.stalledQueueEnabled) { model.applyEngineSettings() }
        .onChange(of: settings.stalledMinutes) { model.applyEngineSettings() }
        .onChange(of: settings.peerPort) { _, port in
            let clamped = min(max(port, AppSettings.peerPortRange.lowerBound), AppSettings.peerPortRange.upperBound)
            if clamped != port { settings.peerPort = clamped } else { model.applyEngineSettings() }
        }
        .onChange(of: settings.portForwarding) { model.applyEngineSettings() }
        .onChange(of: settings.peerPortRandomOnStart) {
            model.portCheck = .idle
            model.applyEngineSettings()
        }
        .onChange(of: settings.utpEnabled) { model.applyEngineSettings() }
        .onChange(of: settings.peerLimitGlobal) { model.applyEngineSettings() }
        .onChange(of: settings.peerLimitPerTorrent) { model.applyEngineSettings() }
        .onChange(of: settings.dht) { model.applyEngineSettings() }
        .onChange(of: settings.pex) { model.applyEngineSettings() }
        .onChange(of: settings.lpd) { model.applyEngineSettings() }
        .onChange(of: settings.encryption) { model.applyEngineSettings() }
    }
}

private struct ConnectionSettings: View {
    @Environment(AppModel.self) private var model
    @Environment(AppSettings.self) private var settings
    /// Onay bekleyen şifreleme değişikliği (true: şifrele, false: şifreyi kaldır).
    @State private var pendingEncryption: Bool?
    @State private var isApplying = false
    @State private var entersPassword = false
    @State private var password = ""
    @State private var failure: String?
    /// Madde 114: "Yüklenen dosyaları doğrulanınca Çöp Sepeti'ne taşı" yalnızca onaydan sonra açılır.
    @State private var confirmsTrashUploads = false

    var body: some View {
        form
            .alert(settings.t(.trashUploadedConfirmTitle), isPresented: $confirmsTrashUploads) {
                Button(settings.t(.trashUploadedConfirmButton)) { settings.trashUploadedAfterVerify = true }
                Button(settings.t(.buttonCancel), role: .cancel) {}
            } message: {
                Text(settings.t(.trashUploadedConfirmMessage))
            }
            .confirmationDialog(settings.t(pendingEncryption == false ? .decryptTitle : .encryptTitle),
                                isPresented: Binding(get: { pendingEncryption != nil }, set: { if !$0 { pendingEncryption = nil } }),
                                presenting: pendingEncryption) { enabled in
                Button(settings.t(enabled ? .encryptButton : .decryptButton), role: enabled ? nil : .destructive) { apply(enabled) }
                Button(settings.t(.buttonCancel), role: .cancel) {}
            } message: { enabled in
                Text(settings.t(enabled ? .encryptMessage : .decryptMessage, OpenSafety.visibleName(settings.rcloneConfigURL.path)))
            }
            .alert(settings.t(.settingsRclonePasswordTitle), isPresented: $entersPassword) {
                SecureField(settings.t(.fieldPassword), text: $password)
                Button(settings.t(.settingsRclonePasswordSave)) { storePassword() }
                Button(settings.t(.buttonCancel), role: .cancel) { password = "" }
            } message: {
                Text(settings.t(.settingsRclonePasswordMessage))
            }
            .alert(settings.t(.errorTitle), isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } })) {
                Button(settings.t(.buttonOK)) {}
            } message: {
                Text(failure ?? "")
            }
    }

    private func apply(_ enabled: Bool) {
        isApplying = true
        Task {
            failure = await model.applyRcloneEncryption(enabled)
            isApplying = false
        }
    }

    private func storePassword() {
        let entered = password
        password = ""
        guard !entered.isEmpty else { return }
        isApplying = true
        Task {
            failure = await model.storeRcloneConfigPassword(entered)
            isApplying = false
        }
    }

    @ViewBuilder
    private var encryptionRows: some View {
        let encrypted = model.rcloneConfigState == .encrypted
        LabeledContent {
            HStack {
                if isApplying { ProgressView().controlSize(.small) }
                Toggle(settings.t(.settingsRcloneEncrypt), isOn: Binding(get: { encrypted }, set: { pendingEncryption = $0 }))
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .disabled(isApplying || model.engineStates[.rclone] == .starting)
            }
        } label: {
            Text(settings.t(.settingsRcloneEncrypt))
            Text(settings.t(encrypted ? .settingsRcloneEncrypted : .settingsRcloneNotEncrypted))
        }
        if encrypted {
            Button(settings.t(.settingsRcloneEnterPassword)) { entersPassword = true }
                .disabled(isApplying)
        }
        if let backup = model.rcloneConfigBackup {
            LabeledContent {
                Button(settings.t(.buttonShowInFinder)) { NSWorkspace.shared.activateFileViewerSelecting([backup]) }
            } label: {
                Text(settings.t(.settingsRcloneBackup, OpenSafety.visibleName(backup.path)))
                    .font(.caption)
                    .foregroundStyle(.orange)
            }
        }
        Text(settings.t(.settingsRcloneEncryptNote))
            .font(.caption)
            .foregroundStyle(.secondary)
    }

    @ViewBuilder
    private var terminalRows: some View {
        let lines = model.rcloneTerminalSetup
        Text(lines)
            .font(.system(.caption, design: .monospaced))
            .textSelection(.enabled)
            .lineLimit(nil)
        LabeledContent {
            Button(settings.t(.settingsRcloneCopy)) {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(lines + "\n", forType: .string)
            }
        } label: {
            Text(settings.t(.settingsRcloneTerminalNote))
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    @ViewBuilder
    private var form: some View {
        @Bindable var settings = settings
        Form {
            Section {
                LabeledContent(settings.t(.settingsRcloneConfig)) {
                    HStack {
                        Text(OpenSafety.visibleName(settings.rcloneConfigURL.path))
                            .lineLimit(1)
                            .truncationMode(.head)
                            .help(settings.rcloneConfigURL.path)
                        Button(settings.t(.buttonChoose)) {
                            let panel = NSOpenPanel()
                            panel.canChooseFiles = true
                            panel.canChooseDirectories = false
                            panel.showsHiddenFiles = true
                            panel.directoryURL = settings.rcloneConfigURL.deletingLastPathComponent()
                            if panel.runModal() == .OK, let url = panel.url {
                                settings.rcloneConfigPath = url.path
                                model.restartEngine(.rclone)
                            }
                        }
                    }
                }
                if settings.rcloneConfigPath != nil {
                    Button(settings.t(.settingsRcloneConfigDefault)) {
                        settings.rcloneConfigPath = nil
                        model.restartEngine(.rclone)
                    }
                }
                Text(settings.t(.settingsRcloneConfigNote))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Section(settings.t(.settingsRcloneSecurity)) {
                encryptionRows
            }
            if model.rcloneConfigState == .encrypted {
                Section(settings.t(.settingsRcloneTerminal)) {
                    terminalRows
                }
            }
            Section(settings.t(.settingsConnectionList)) {
                if model.remotes.isEmpty {
                    Text(settings.t(.settingsNoConnections)).foregroundStyle(.secondary)
                }
                ForEach(model.remotes) { remote in
                    LabeledContent {
                        Button(settings.t(.connectionRemove), role: .destructive) { model.requestRemoveConnection(remote.name) }
                    } label: {
                        Label(OpenSafety.visibleName(remote.name), systemImage: RemoteIcon.systemImage(for: remote.type))
                        Text(remote.type)
                    }
                }
                Button(settings.t(.menuNewConnection)) { model.beginNewConnection() }
                    .disabled(model.engineStates[.rclone]?.isRunning != true)
                Toggle(settings.t(.settingsConfirmDisconnect), isOn: $settings.confirmDisconnect)
                // Madde 128: bırakılan öğeler yüklenmeden önce sorulur.
                Toggle(settings.t(.settingsConfirmDropUploads), isOn: $settings.confirmDropUploads)
                    .accessibilityIdentifier("descarcator.settings.confirmDropUploads")
                // Madde 110: aynı adlı öğeler sayfasında önceden seçili olan (sayfa yine sorar).
                Picker(selection: $settings.sameNameDefault) {
                    ForEach(SameNameChoice.defaultChoices) { option in
                        Text(settings.t(option.shortTitle)).tag(option)
                    }
                } label: {
                    Text(settings.t(.settingsSameNameDefault))
                    Text(settings.t(.settingsSameNameDefaultNote))
                }
                .accessibilityIdentifier("descarcator.settings.sameNameDefault")
                // Madde 114: açılırken onaylanır; kapatmak onaysızdır.
                LabeledContent {
                    Toggle(settings.t(.settingsTrashUploaded), isOn: Binding(get: { settings.trashUploadedAfterVerify }, set: { on in
                        if on { confirmsTrashUploads = true } else { settings.trashUploadedAfterVerify = false }
                    }))
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .accessibilityIdentifier("descarcator.settings.trashUploaded")
                } label: {
                    Text(settings.t(.settingsTrashUploaded))
                    Text(settings.t(.settingsTrashUploadedNote))
                }
                Toggle(settings.t(.settingsReopenLastConnection), isOn: $settings.reopenLastConnection)
                Button(settings.t(.historyClear)) { model.clearHistory() }
                    .disabled(settings.connectionHistory.entries.isEmpty)
                LabeledContent {
                    Toggle(settings.t(.settingsDiscoverNearby), isOn: $settings.discoverNearbyServers)
                        .labelsHidden()
                        .toggleStyle(.switch)
                } label: {
                    Text(settings.t(.settingsDiscoverNearby))
                    Text(settings.t(.settingsDiscoverNearbyNote))
                }
                .onChange(of: settings.discoverNearbyServers) { _, enabled in
                    if enabled { model.startNearbyDiscovery() } else { model.stopNearbyDiscovery() }
                }
                LabeledContent {
                    Toggle(settings.t(.settingsKeepVersions), isOn: $settings.keepRemoteVersions)
                        .labelsHidden()
                        .toggleStyle(.switch)
                } label: {
                    Text(settings.t(.settingsKeepVersions))
                    Text(settings.t(.settingsKeepVersionsNote))
                }
            }
            RetentionSection()
        }
        .formStyle(.grouped)
    }
}

/// Eski sürümler ve yedekler (madde 100): tutma kuralı ve bağlantı başına sunucuda kalıcı kaldırma onayı. Onay yalnızca
/// kalıcı kaldırmayı söyleyen uyarıdan sonra verilir; kapatmak hemen geçerlidir.
struct RetentionSection: View {
    @Environment(AppModel.self) private var model
    @Environment(AppSettings.self) private var settings
    /// Kalıcı kaldırma onayı bekleyen bağlantının adı.
    @State private var pendingConsent: String?

    /// Madde 231: alanların düzenlediği çift (yoksa nil: bütün çiftlerin ve sürümlerin kuralı).
    private var targetPair: SyncPair? { model.retentionTargetPair.flatMap { model.syncPair($0) } }

    /// Çiftin gösterilen kendi kuralı: bekleyen değişiklik ya da kayıtlı kural; nil: Ayarlar'daki kurala uyar.
    private func ownRule(of pair: SyncPair) -> RetentionRule? {
        if let pending = model.pendingPairRetention, pending.pairID == pair.id { return pending.rule }
        return pair.retentionRule
    }

    /// Alanlar bekleyen (düşürülen) kuralı gösterir; değişiklik `proposeRetentionRule`'dan (çiftte
    /// `proposePairRetentionRule`'dan) geçer (madde 231).
    private func rule(_ keyPath: WritableKeyPath<RetentionRule, Int>) -> Binding<Int> {
        let pair = targetPair
        let shown = pair.map { ownRule(of: $0) ?? settings.retentionRule } ?? (model.pendingRetentionRule ?? settings.retentionRule)
        return Binding(get: { shown[keyPath: keyPath] }, set: { value in
            var rule = shown
            rule[keyPath: keyPath] = value
            let clamped = RetentionRule(keepLast: rule.keepLast, keepDaily: rule.keepDaily, keepWeekly: rule.keepWeekly,
                                        keepMonthly: rule.keepMonthly)
            if let pair { model.proposePairRetentionRule(clamped, for: pair.id) } else { model.proposeRetentionRule(clamped) }
        })
    }

    var body: some View {
        Section(settings.t(.settingsRetention)) {
            // Madde 231: bir çift genel kuralın yerine kendi kuralını kullanabilir (yalnızca Çöp Sepeti'ne taşır).
            if !model.syncPairs.isEmpty {
                Picker(settings.t(.settingsRetentionTarget), selection: Binding(get: { targetPair?.id }, set: { id in
                    model.cancelPendingRetentionRule()
                    model.retentionTargetPair = id
                })) {
                    Text(settings.t(.settingsRetentionTargetAll)).tag(UUID?.none)
                    ForEach(model.syncPairs) { pair in
                        Text(OpenSafety.visibleName(model.syncRunName(pair))).tag(UUID?.some(pair.id))
                    }
                }
                .accessibilityIdentifier("descarcator.settings.retentionTarget")
                if let pair = targetPair {
                    LabeledContent {
                        Toggle(settings.t(.settingsRetentionPairOwn), isOn: Binding(get: { ownRule(of: pair) != nil }, set: { on in
                            model.proposePairRetentionRule(on ? settings.retentionRule : nil, for: pair.id)
                        }))
                        .labelsHidden()
                        .toggleStyle(.switch)
                        .accessibilityIdentifier("descarcator.settings.retentionPairOwn")
                    } label: {
                        Text(settings.t(.settingsRetentionPairOwn))
                        Text(settings.t(.settingsRetentionPairNote))
                    }
                }
            }
            let editable = targetPair.map { ownRule(of: $0) != nil } ?? true
            Group {
                NumberField(title: settings.t(.settingsRetentionLast), value: rule(\.keepLast), range: RetentionRule.range)
                NumberField(title: settings.t(.settingsRetentionDaily), value: rule(\.keepDaily), range: RetentionRule.range)
                NumberField(title: settings.t(.settingsRetentionWeekly), value: rule(\.keepWeekly), range: RetentionRule.range)
                NumberField(title: settings.t(.settingsRetentionMonthly), value: rule(\.keepMonthly), range: RetentionRule.range)
            }
            .disabled(!editable)
            if model.pendingRetentionRule != nil || model.pendingPairRetention != nil {
                // Düşürülen kural: önce ne kaldırılacağı söylenir, onaylanana dek eski kural geçerlidir.
                VStack(alignment: .leading, spacing: 6) {
                    if let preview = model.retentionPreview {
                        Text(settings.t(.retentionPreviewResult, preview.backups, preview.versions))
                    } else {
                        Text(settings.t(.retentionPreviewCounting))
                    }
                    Text(settings.t(.retentionPreviewNote))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    HStack {
                        Spacer()
                        Button(settings.t(.buttonCancel)) { model.cancelPendingRetentionRule() }
                            .accessibilityIdentifier("descarcator.settings.retentionCancel")
                        Button(settings.t(.retentionPreviewApply)) { model.confirmPendingRetentionRule() }
                            .disabled(model.retentionPreview == nil)
                            .accessibilityIdentifier("descarcator.settings.retentionApply")
                    }
                }
            }
            Text(settings.t(.settingsRetentionNote))
                .font(.caption)
                .foregroundStyle(.secondary)
            // Mac'teki eşitleme yedekleri Time Machine dışında (madde 458; uygulamanın kendi klasörü).
            Toggle(isOn: Binding(get: { settings.syncBackupsOutOfTimeMachine }, set: { _ = model.setSyncBackupsOutOfTimeMachine($0) })) {
                Text(settings.t(.settingsSyncBackupsTimeMachine))
                Text(settings.t(.settingsSyncBackupsTimeMachineNote))
            }
            // Dosyaları bu Mac'te duran bağlantılara (local, alias, onları saranlar) anahtar sunulmaz: Mac'teki veri kalıcı
            // olarak silinmez.
            let servers = model.remotes.filter { !model.remoteIsOnThisMac($0.name) }
            if !servers.isEmpty {
                VStack(alignment: .leading, spacing: 2) {
                    Text(settings.t(.settingsRetentionServers))
                    Text(settings.t(.settingsRetentionServersNote))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            if servers.count < model.remotes.count {
                Text(settings.t(.settingsRetentionLocalNote))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            if !servers.isEmpty {
                ForEach(servers) { remote in
                    Toggle(isOn: Binding(
                        get: { settings.serverRetentionConsent.contains(remote.name) },
                        set: { enabled in
                            if enabled { pendingConsent = remote.name } else { model.setServerRetentionConsent(false, for: remote.name) }
                        }
                    )) {
                        Label(OpenSafety.visibleName(remote.name), systemImage: RemoteIcon.systemImage(for: remote.type))
                    }
                }
            }
        }
        .alert(settings.t(.retentionConsentTitle, OpenSafety.visibleName(pendingConsent ?? "")),
               isPresented: Binding(get: { pendingConsent != nil }, set: { if !$0 { pendingConsent = nil } }),
               presenting: pendingConsent) { name in
            Button(settings.t(.retentionConsentButton), role: .destructive) { model.setServerRetentionConsent(true, for: name) }
            Button(settings.t(.buttonCancel), role: .cancel) {}
        } message: { _ in
            Text(settings.t(.retentionConsentMessage))
        }
    }
}

/// Motorlar: durum, yol, kum havuzu (madde 1) ve özel motor dosyası.
struct EngineSettings: View {
    @Environment(AppModel.self) private var model
    @Environment(AppSettings.self) private var settings

    var body: some View {
        Form {
            ForEach(EngineKind.allCases) { kind in
                Section {
                    Toggle(settings.t(.settingsEngineSandbox), isOn: Binding(
                        get: { settings.isSandboxed(kind) }, set: { model.setSandboxed($0, for: kind) }
                    ))
                    if !settings.isSandboxed(kind) {
                        Label {
                            Text(settings.t(.settingsEngineSandboxOff))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        } icon: {
                            Image(systemName: "exclamationmark.shield")
                                .foregroundStyle(.orange)
                        }
                    }
                    LabeledContent(settings.t(.settingsEngineStatus)) {
                        EngineDot(kind: kind, state: model.engineStates[kind] ?? .stopped, settings: settings, showsName: false)
                        Text(statusText(kind)).foregroundStyle(.secondary)
                    }
                    if let info = model.engineInfos[kind] {
                        LabeledContent(settings.t(.settingsEnginePath)) {
                            Text(OpenSafety.visibleName(info.url.path))
                                .lineLimit(1)
                                .truncationMode(.head)
                                .help(info.url.path)
                                .textSelection(.enabled)
                        }
                        LabeledContent(settings.t(.settingsEngineSource), value: sourceText(kind, info: info))
                    }
                    if case .installing(kind, let version) = model.engineInstallState {
                        HStack {
                            ProgressView().controlSize(.small)
                            // rclone hazır ikilisiyle kurulur; aria2 ve Transmission dakikalarca derlenir ve durdurulabilir.
                            if kind == .rclone {
                                Text(settings.t(.engineInstalling, kind.displayName, version)).foregroundStyle(.secondary)
                            } else {
                                Text(settings.t(.engineBuilding, kind.displayName, version)).foregroundStyle(.secondary)
                                Spacer()
                                Button(settings.t(.buttonCancel)) { model.cancelEngineInstall() }
                            }
                        }
                    }
                    if case .failed(let message) = model.engineStates[kind] {
                        Text(message)
                            .font(.caption)
                            .foregroundStyle(.red)
                            .textSelection(.enabled)
                    }
                    engineUpdateStatus(kind)
                    // İki düğme dar pencerede ya da uzun çevirilerde tek satıra sığmazsa alt alta dizilir.
                    ViewThatFits(in: .horizontal) {
                        HStack { engineUpdateActions(kind) }
                        VStack(alignment: .leading) { engineUpdateActions(kind) }
                    }
                    HStack {
                        Button(settings.t(.engineRestart)) { model.restartEngine(kind) }
                        Button(settings.t(.settingsEngineChoose)) { chooseCustom(kind) }
                        // Uygulama içi güncellemenin yedek yere kurduğu kopya da bırakılabilir (paketin içine kurulan
                        // güncelleme paketteki motorun kendisidir: düğmesi yoktur).
                        if settings.customEnginePath(kind) != nil || model.usesManagedEngine(kind) {
                            Button(settings.t(.settingsEngineUseBundled)) { model.usePackagedEngine(kind) }
                        }
                    }
                } header: {
                    Label {
                        Text(kind.displayName)
                        Text(settings.t(kind.roleKey))
                    } icon: {
                        Image(systemName: kind.systemImage)
                    }
                }
            }
            // Madde 119: arka plan önceliği motorların bir sonraki başlatılışında geçerlidir (çalışan motor yeniden başlatılmaz).
            Section {
                Toggle(isOn: Binding(get: { settings.engineBackgroundPriority }, set: { settings.engineBackgroundPriority = $0 })) {
                    Text(settings.t(.settingsEngineBackgroundPriority))
                    Text(settings.t(.settingsEngineBackgroundPriorityNote))
                }
                .accessibilityIdentifier("descarcator.settings.engineBackgroundPriority")
            }
            LogSettingsSection(model: model, settings: settings)
            Section {
                Label {
                    Text(settings.t(.settingsEngineSandboxNote))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } icon: {
                    Image(systemName: "lock.shield")
                        .foregroundStyle(.secondary)
                }
                Text(settings.t(.settingsEnginesNote))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }

    private func sourceText(_ kind: EngineKind, info: EngineInfo) -> String {
        if info.isBundled { return settings.t(.settingsEngineBundled) }
        if model.usesManagedEngine(kind), info.url.deletingLastPathComponent().path == model.managedEngineDirectory.path {
            return settings.t(.settingsEngineManaged, info.version)
        }
        return settings.t(.settingsEngineCustom)
    }

    /// Motorun son güncelleme denetiminin sonucu (açılıştaki sessiz denetim, menü öğesi ya da aşağıdaki düğme).
    @ViewBuilder private func engineUpdateStatus(_ kind: EngineKind) -> some View {
        if model.engineUpdateChecks.contains(kind) {
            Label { Text(settings.t(.updateChecking)) } icon: { ProgressView().controlSize(.small) }
        } else if let outcome = model.engineUpdateOutcomes[kind] {
            switch outcome {
            case .upToDate(let installed):
                Label(settings.t(.engineUpdateUpToDate, kind.displayName, installed), systemImage: "checkmark.circle.fill")
                    .foregroundStyle(.green)
            case .available(let release, let installed):
                Label(settings.t(.engineUpdateAvailable, kind.displayName, release.version, installed),
                      systemImage: "arrow.down.circle.fill")
                    .foregroundStyle(.tint)
                Text(model.engineUpdateNotes(kind).joined(separator: "\n"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            case .latestOnly(let release):
                Label(settings.t(.engineUpdateLatest, kind.displayName, release.version), systemImage: "info.circle")
                    .foregroundStyle(.secondary)
            case .failed(let message):
                Label(settings.t(.engineUpdateFailed, kind.displayName, message), systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
            }
        }
    }

    /// Denetleme düğmesi ve, yeni sürüm bulunduysa, kurma düğmesi (seçilen bir dosyayı uygulama güncellemez).
    @ViewBuilder private func engineUpdateActions(_ kind: EngineKind) -> some View {
        Button(settings.t(.updateCheck)) {
            Task { await model.checkForEngineUpdate(kind, interactive: false) }
        }
        .disabled(model.engineUpdateChecks.contains(kind) || model.isInstallingEngineUpdate)
        .accessibilityIdentifier("descarcator.settings.engine.update.check.\(kind.rawValue)")
        if case .available(let release, _) = model.engineUpdateOutcomes[kind], settings.customEnginePath(kind) == nil {
            Button(settings.t(.engineInstallButton, kind.displayName, release.version)) { model.startEngineInstall(release) }
                .buttonStyle(.borderedProminent)
                .disabled(model.isInstallingEngineUpdate)
        }
    }

    private func statusText(_ kind: EngineKind) -> String {
        switch model.engineStates[kind] ?? .stopped {
        case .running(let version): settings.t(.engineRunning, kind.displayName, version)
        case .starting: settings.t(.engineStarting, kind.displayName)
        case .stopped: settings.t(.engineStopped, kind.displayName)
        case .failed: settings.t(.engineFailed, kind.displayName)
        }
    }

    private func chooseCustom(_ kind: EngineKind) {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.treatsFilePackagesAsDirectories = true
        panel.showsHiddenFiles = true
        panel.message = settings.t(.settingsEngineChooseMessage, kind.executableName)
        guard panel.runModal() == .OK, let url = panel.url else { return }
        settings.setCustomEnginePath(url.path, for: kind)
        model.restartEngine(kind)
    }
}

/// Finder'da bağlanan birimler (madde 44, 45): bağlama klasörü, salt okunur, açılışta yeniden bağlama, önbellek ve
/// güvenlik notu. Değişiklikler bir sonraki bağlamada geçerli olur.
struct VolumeSettings: View {
    @Environment(AppModel.self) private var model
    @Environment(AppSettings.self) private var settings

    var body: some View {
        @Bindable var settings = settings
        Form {
            Section {
                folderRow(title: settings.t(.settingsMountFolder), url: model.mountRoot, isCustom: settings.mountFolderPath != nil,
                          choose: { settings.mountFolderPath = $0?.path })
                Text(settings.t(.settingsMountFolderNote))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Toggle(settings.t(.settingsMountReadOnly), isOn: $settings.mountReadOnly)
                Toggle(settings.t(.settingsRemountAtLaunch), isOn: $settings.remountAtLaunch)
                Toggle(settings.t(.settingsNotifyVolumes), isOn: $settings.notifyVolumes)
            }
            Section {
                Text(settings.t(.settingsMountMetadataNote))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Toggle(settings.t(.settingsMountSkipDotFiles), isOn: $settings.mountSkipDotFiles)
                    .onChange(of: settings.mountSkipDotFiles) { Task { await model.applyVolumeUploadFilter() } }
                if settings.mountSkipDotFiles {
                    Text(settings.t(.settingsMountSkipDotFilesNote))
                        .font(.caption)
                        .foregroundStyle(.orange)
                }
            }
            Section(settings.t(.settingsMountCache)) {
                folderRow(title: settings.t(.settingsMountCacheFolder), url: model.mountCacheDirectory, isCustom: settings.mountCachePath != nil,
                          choose: { settings.mountCachePath = $0?.path })
                Stepper(value: $settings.mountCacheMaxAgeDays, in: MountOptions.cacheMaxAgeRange) {
                    LabeledContent(settings.t(.settingsMountCacheAge), value: settings.t(.settingsMountCacheAgeValue, settings.mountCacheMaxAgeDays))
                }
                LabeledContent(settings.t(.settingsMountCacheSize)) {
                    HStack(spacing: 6) {
                        TextField(settings.t(.settingsMountCacheSize), value: $settings.mountCacheMaxSizeGB, format: .number.grouping(.never))
                            .labelsHidden()
                            .multilineTextAlignment(.trailing)
                            .frame(width: 70)
                            .onChange(of: settings.mountCacheMaxSizeGB) { _, new in
                                let range = MountOptions.cacheMaxSizeRange
                                let clamped = min(max(new, range.lowerBound), range.upperBound)
                                if clamped != new { settings.mountCacheMaxSizeGB = clamped }
                            }
                        Text(settings.mountCacheMaxSizeGB == 0 ? settings.t(.settingsUnlimited)
                             : settings.t(.settingsMountCacheSizeValue, settings.mountCacheMaxSizeGB))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
                Text(settings.t(.settingsMountCacheNote))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Section {
                Label {
                    Text(settings.t(.settingsMountSecurityNote))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } icon: {
                    Image(systemName: "lock.shield")
                        .foregroundStyle(.orange)
                }
            }
        }
        .formStyle(.grouped)
    }

    @ViewBuilder
    private func folderRow(title: String, url: URL, isCustom: Bool, choose: @escaping (URL?) -> Void) -> some View {
        LabeledContent(title) {
            HStack {
                Text(OpenSafety.visibleName(url.path))
                    .lineLimit(1)
                    .truncationMode(.head)
                    .help(url.path)
                Button(settings.t(.buttonChoose)) {
                    if let chosen = TorrentPanels.chooseFolder(settings: settings, current: url) { choose(chosen) }
                }
            }
        }
        if isCustom {
            Button(settings.t(.settingsUseDefault)) { choose(nil) }
        }
    }
}
