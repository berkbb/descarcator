// SPDX-License-Identifier: GPL-3.0-only
import DescarcatorCore
import SwiftUI

/// Listenin üstündeki kuyruk bantları: kuyruk bekletiliyor (madde 105; Kuyruğu Başlat) ve zamanlanmış duraklatma (madde
/// 106; İptal). Her bant tek satırdır: yüksekliği genişliğe bağlı değildir (tam metin ipucunda), en dar içerik genişliğine
/// sığar (`SleepWhenDoneBanner` gibi).
struct QueueControlBanner: View {
    let model: AppModel
    let settings: AppSettings

    var body: some View {
        VStack(spacing: 0) {
            if settings.queueHeld {
                bar(settings.t(.queueHeldNotice), systemImage: "pause.circle.fill", tint: .orange,
                    button: settings.t(.queueReleaseButton), identifier: "descarcator.queue.release") {
                    model.setQueueHeld(false)
                }
                .accessibilityIdentifier("descarcator.queue.heldBar")
            }
            if let pending = model.scheduledPause {
                let time = Self.timeText(pending.date, settings: settings)
                let text = pending.targets == nil ? settings.t(.scheduledPauseAllNotice, time) : settings.t(.scheduledPauseSelectedNotice, time)
                bar(text, systemImage: "clock.badge", tint: .indigo, button: settings.t(.buttonCancel),
                    identifier: "descarcator.queue.cancelScheduledPause") {
                    model.cancelScheduledPause()
                }
                .accessibilityIdentifier("descarcator.queue.scheduledPauseBar")
            }
            if let pending = model.scheduledResume {
                let time = Self.timeText(pending.date, settings: settings)
                let text = pending.targets == nil ? settings.t(.scheduledResumeAllNotice, time) : settings.t(.scheduledResumeSelectedNotice, time)
                bar(text, systemImage: "clock.badge.checkmark", tint: .green, button: settings.t(.buttonCancel),
                    identifier: "descarcator.queue.cancelScheduledResume") {
                    model.cancelScheduledResume()
                }
                .accessibilityIdentifier("descarcator.queue.scheduledResumeBar")
            }
        }
    }

    /// Bugünse yalnızca saat, değilse tarih ve saat.
    static func timeText(_ date: Date, settings: AppSettings, now: Date = Date()) -> String {
        let sameDay = Calendar.current.isDate(date, inSameDayAs: now)
        return date.formatted(Date.FormatStyle(date: sameDay ? .omitted : .abbreviated, time: .shortened).locale(settings.locale))
    }

    private func bar(_ text: String, systemImage: String, tint: Color, button: String, identifier: String,
                     action: @escaping () -> Void) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Label(text, systemImage: systemImage)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .help(text)
                    .layoutPriority(-1)
                Spacer(minLength: 4)
                Button(button, action: action)
                    .accessibilityIdentifier(identifier)
            }
            .font(.callout)
            .controlSize(.small)
            .lineLimit(1)
            .foregroundStyle(tint)
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(tint.opacity(0.08))
            Divider()
        }
        .accessibilityElement(children: .contain)
    }
}

/// "Sonra Duraklat…" (madde 106): tüm ya da seçili aktarımlar, bir saatte ya da N dakika sonra.
struct PauseLaterSheet: View {
    let request: PauseLaterRequest
    @Environment(AppModel.self) private var model
    @Environment(AppSettings.self) private var settings
    @Environment(\.dismiss) private var dismiss
    @State private var onlySelected = false
    @State private var atTime = false
    @State private var minutes = 30
    @State private var time = Date().addingTimeInterval(3600)

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            let title = settings.t(request.resumes ? .resumeLaterTitle : .pauseLaterTitle)
            Text(title)
                .font(.headline)
            Picker(title, selection: $onlySelected) {
                Text(settings.t(request.resumes ? .resumeLaterAll : .pauseLaterAll)).tag(false)
                Text(settings.t(.pauseLaterSelected, request.selection.count)).tag(true)
                    .selectionDisabled(request.selection.isEmpty)
            }
            .pickerStyle(.radioGroup)
            .labelsHidden()
            .accessibilityIdentifier("descarcator.pauseLater.scope")
            Picker(settings.t(.pauseLaterTitle), selection: $atTime) {
                Text(settings.t(.pauseLaterAfter)).tag(false)
                Text(settings.t(.pauseLaterAtTime)).tag(true)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .accessibilityIdentifier("descarcator.pauseLater.mode")
            if atTime {
                DatePicker(settings.t(.pauseLaterAtTime), selection: $time, displayedComponents: .hourAndMinute)
                    .labelsHidden()
                    .environment(\.locale, settings.locale)
                    .accessibilityIdentifier("descarcator.pauseLater.time")
            } else {
                HStack(spacing: 6) {
                    TextField(settings.t(.pauseLaterMinutes), value: $minutes, format: .number.grouping(.never))
                        .labelsHidden()
                        .multilineTextAlignment(.trailing)
                        .frame(width: 70)
                        .accessibilityLabel(settings.t(.pauseLaterMinutes))
                        .accessibilityIdentifier("descarcator.pauseLater.minutes")
                    Stepper(settings.t(.pauseLaterMinutes), value: $minutes, in: AppModel.pauseLaterMinuteRange)
                        .labelsHidden()
                    Text(settings.t(.pauseLaterMinutes))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            Text(settings.t(request.resumes ? .resumeLaterNote : .pauseLaterNote))
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                Button(settings.t(.buttonCancel), role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button(settings.t(.pauseLaterSchedule)) {
                    let targets = onlySelected ? request.selection : nil
                    let date = atTime ? AppModel.nextOccurrence(ofTimeIn: time, after: model.clock()) : nil
                    switch (request.resumes, date) {
                    case (false, let date?): model.schedulePause(at: date, targets: targets)
                    case (false, nil): model.schedulePause(afterMinutes: minutes, targets: targets)
                    case (true, let date?): model.scheduleResume(at: date, targets: targets)
                    case (true, nil): model.scheduleResume(afterMinutes: minutes, targets: targets)
                    }
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(!atTime && !AppModel.pauseLaterMinuteRange.contains(minutes))
                .accessibilityIdentifier("descarcator.pauseLater.schedule")
            }
        }
        .padding(20)
        .frame(width: 360)
        .onAppear { onlySelected = !request.selection.isEmpty }
    }
}

/// "Hız Sınırı…" (madde 112): bağlantıların ve sunucu aktarımlarının kendi sınırı (KB/sn).
struct ItemLimitSheet: View {
    let request: ItemLimitRequest
    @Environment(AppModel.self) private var model
    @Environment(AppSettings.self) private var settings
    @Environment(\.dismiss) private var dismiss
    @State private var limited = false
    @State private var value = 500

    var body: some View {
        let hasServer = model.itemLimitTargets(request.ids).contains { $0.engine == .rclone }
        VStack(alignment: .leading, spacing: 14) {
            Text(settings.t(.itemLimitTitle))
                .font(.headline)
            Toggle(settings.t(.itemLimitToggle), isOn: $limited)
                .toggleStyle(.checkbox)
                .accessibilityIdentifier("descarcator.itemLimit.toggle")
            HStack(spacing: 6) {
                TextField(settings.t(.itemLimitTitle), value: $value, format: .number.grouping(.never))
                    .labelsHidden()
                    .multilineTextAlignment(.trailing)
                    .frame(width: 90)
                    .disabled(!limited)
                    .accessibilityLabel(settings.t(.itemLimitTitle))
                    .accessibilityIdentifier("descarcator.itemLimit.value")
                Text(settings.t(.unitKBps))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            .padding(.leading, 20)
            if hasServer {
                Text(settings.t(.itemLimitServerNote))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Spacer()
                Button(settings.t(.buttonCancel), role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button(settings.t(.itemLimitApply)) {
                    let limit = limited ? value : nil
                    let ids = request.ids
                    Task { await model.setItemLimit(limit, for: ids) }
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(limited && !(1...AppSettings.speedLimitRange.upperBound).contains(value))
                .accessibilityIdentifier("descarcator.itemLimit.apply")
            }
        }
        .padding(20)
        .frame(width: 340)
        .onAppear {
            if let current = model.itemLimit(request.ids) {
                limited = true
                value = current
            }
        }
    }
}
