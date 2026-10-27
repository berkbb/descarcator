// SPDX-License-Identifier: GPL-3.0-or-later
import DescarcatorCore
import Foundation

/// Güç önerilerinin arayüzdeki karşılığı: metin ve simge (Copiator'dan uyarlandı).
extension PowerAdvice {
    var titleKey: LKey {
        switch self {
        case .onBattery: .adviceOnBattery
        case .batteryLow: .adviceBatteryLow
        case .batteryCritical: .adviceBatteryCritical
        case .lowPowerMode: .adviceLowPowerMode
        case .displayMaySleep: .adviceDisplaySleep
        case .lidClosesSleep: .adviceLid
        }
    }

    var systemImage: String {
        switch self {
        case .onBattery: "battery.50percent"
        case .batteryLow: "battery.25percent"
        case .batteryCritical: "battery.0percent"
        case .lowPowerMode: "leaf.fill"
        case .displayMaySleep: "display"
        case .lidClosesSleep: "laptopcomputer"
        }
    }

    /// Önerinin metni; pil önerileri pil yüzdesini içerir.
    func text(_ snapshot: PowerSnapshot?, _ settings: AppSettings) -> String {
        switch self {
        case .onBattery, .batteryLow, .batteryCritical:
            settings.t(titleKey, settings.percent(Double(snapshot?.batteryPercent ?? 0) / 100))
        default:
            settings.t(titleKey)
        }
    }
}

/// Durum çubuğu ve menü çubuğu rozetinin metinleri.
enum SleepBadgeText {
    /// Son aktarım durduktan sonra engelin bırakılması için beklenen saniye (metinler bunu söyler).
    static var releaseGraceSeconds: Int { Int(SleepHoldMachine.defaultReleaseGrace.components.seconds) }

    /// Kısa ad (erişilebilirlik etiketi, menü çubuğu penceresi).
    static func title(_ status: SleepGuard.Status, _ settings: AppSettings) -> String {
        settings.t(status.systemSleepPrevented ? .sleepBadge : .sleepBadgeUnverified)
    }

    /// İpucu: ne anlama geldiği ve nasıl doğrulandığı, ekranın durumu ve bütün güç önerileri.
    static func help(_ status: SleepGuard.Status, advice: [PowerAdvice], snapshot: PowerSnapshot?, _ settings: AppSettings) -> String {
        var lines = [status.systemSleepPrevented ? settings.t(.sleepBadgeHelp, releaseGraceSeconds) : settings.t(.sleepBadgeUnverifiedHelp)]
        if status.displaySleepPrevented { lines.append(settings.t(.sleepBadgeDisplayKept)) }
        lines += advice.map { $0.text(snapshot, settings) }
        return lines.joined(separator: "\n")
    }

    /// En önemli güç uyarısı (yoksa nil); öneriler önem sırasındadır.
    static func topWarning(_ advice: [PowerAdvice]) -> PowerAdvice? {
        advice.first(where: \.isWarning)
    }
}
