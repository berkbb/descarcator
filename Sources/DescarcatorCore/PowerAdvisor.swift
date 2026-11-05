// SPDX-License-Identifier: GPL-3.0-only
import Foundation
import IOKit.ps
import IOKit.pwr_mgt

// Uyku engeli, güç durumu ve güç önerileri (Copiator'dan uyarlandı). Copiator engeli iş başına tutar; Descarcator
// herhangi bir aktarım veri taşırken tutar ve aktarımlar art arda başlayıp bitince engeli ve bildirimleri oynatmamak için
// kısa bir bekleme uygular (`SleepHoldMachine`).

/// Bilgisayarın güç durumu: güç kaynağı, pil, Düşük Güç Modu.
public struct PowerSnapshot: Equatable, Sendable {
    public enum Source: String, Sendable { case ac, battery, ups, unknown }

    public var source: Source
    /// Dahili pil var mı (dizüstü)?
    public var hasBattery: Bool
    /// Pil yüzdesi (0...100); pil yoksa nil.
    public var batteryPercent: Int?
    public var isCharging: Bool
    public var lowPowerMode: Bool

    public init(source: Source, hasBattery: Bool, batteryPercent: Int? = nil, isCharging: Bool = false, lowPowerMode: Bool = false) {
        self.source = source
        self.hasBattery = hasBattery
        self.batteryPercent = batteryPercent
        self.isCharging = isCharging
        self.lowPowerMode = lowPowerMode
    }

    /// Şu anki durum (IOKit güç kaynakları ve `ProcessInfo.isLowPowerModeEnabled`).
    public static func current() -> PowerSnapshot {
        let lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue() else {
            return PowerSnapshot(source: .unknown, hasBattery: false, lowPowerMode: lowPower)
        }
        let providing = IOPSGetProvidingPowerSourceType(info)?.takeUnretainedValue() as String?
        let source: Source = switch providing {
        case kIOPMACPowerKey: .ac
        case kIOPMBatteryPowerKey: .battery
        case kIOPMUPSPowerKey: .ups
        default: .unknown
        }
        var snapshot = PowerSnapshot(source: source, hasBattery: false, lowPowerMode: lowPower)
        let list = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef] ?? []
        for item in list {
            guard let description = IOPSGetPowerSourceDescription(info, item)?.takeUnretainedValue() as? [String: Any],
                  description[kIOPSTypeKey] as? String == kIOPSInternalBatteryType else { continue }
            snapshot.hasBattery = true
            if let currentCapacity = description[kIOPSCurrentCapacityKey] as? Int,
               let maxCapacity = description[kIOPSMaxCapacityKey] as? Int, maxCapacity > 0 {
                snapshot.batteryPercent = min(100, max(0, currentCapacity * 100 / maxCapacity))
            }
            snapshot.isCharging = description[kIOPSIsChargingKey] as? Bool ?? false
        }
        return snapshot
    }

    /// Uygulama günlüğündeki kısa açıklama (yol, ad içermez).
    public var logDescription: String {
        var parts = ["power source \(source.rawValue)"]
        if hasBattery {
            let percent = batteryPercent.map { "\($0)%" } ?? "unknown"
            parts.append("battery \(percent)\(isCharging ? " (charging)" : "")")
        } else {
            parts.append("no battery")
        }
        parts.append("Low Power Mode \(lowPowerMode ? "on" : "off")")
        return parts.joined(separator: ", ")
    }
}

/// Uzun bir aktarım için güç, pil ve ekran önerileri.
public enum PowerAdvice: String, CaseIterable, Sendable, Equatable {
    /// Pille çalışıyor (pil yeterli).
    case onBattery
    /// Pil %20'nin altında.
    case batteryLow
    /// Pil %10'un altında: Mac kapanabilir.
    case batteryCritical
    /// Düşük Güç Modu açık: aktarımlar yavaşlayabilir.
    case lowPowerMode
    /// Ekran kararabilir (yalnızca sistem uykusu engellenir); bu aktarımları etkilemez.
    case displayMaySleep
    /// Dizüstünde kapak kapanınca Mac yine uyur.
    case lidClosesSleep

    /// Kullanıcının bir şey yapması önerilen durum (yoksa bilgi). Aktarım sürerken yalnızca yeni çıkan uyarılar bildirilir.
    public var isWarning: Bool {
        switch self {
        case .onBattery, .batteryLow, .batteryCritical, .lowPowerMode: true
        case .displayMaySleep, .lidClosesSleep: false
        }
    }
}

public enum PowerAdvisor {
    public static let lowBatteryPercent = 20
    public static let criticalBatteryPercent = 10

    /// Öneriler, önem sırasıyla (en önemlisi önce).
    /// - Parameter keepDisplayAwake: Ekran da açık tutuluyor mu (`caffeinate -d` karşılığı).
    public static func advice(for snapshot: PowerSnapshot, keepDisplayAwake: Bool) -> [PowerAdvice] {
        var advice: [PowerAdvice] = []
        if snapshot.source == .battery {
            let percent = snapshot.batteryPercent ?? 100
            if percent < criticalBatteryPercent {
                advice.append(.batteryCritical)
            } else if percent < lowBatteryPercent {
                advice.append(.batteryLow)
            } else {
                advice.append(.onBattery)
            }
        }
        if snapshot.lowPowerMode { advice.append(.lowPowerMode) }
        if snapshot.hasBattery { advice.append(.lidClosesSleep) }
        if !keepDisplayAwake { advice.append(.displayMaySleep) }
        return advice
    }

    /// Bir önceki duruma göre yeni çıkan uyarılar (engel sürerken her denetimde yalnızca bunlar bildirilir).
    public static func newWarnings(previous: [PowerAdvice], current: [PowerAdvice]) -> [PowerAdvice] {
        current.filter { $0.isWarning && !previous.contains($0) }
    }

    /// Pil beklemesinin kalkması için kritik eşiğin üstünde istenen pay (madde 445): eşiğin çevresinde gidip gelen yüzde
    /// aktarımları duraklatıp sürdürmesin.
    public static let batteryRecoveryMargin = 5

    /// Pil kritik seviyede ve Mac pille çalışıyor (`.batteryCritical` ile aynı eşik): aktarımlar duraklatılır (madde 445).
    public static func pausesForBattery(_ snapshot: PowerSnapshot) -> Bool {
        snapshot.source == .battery && (snapshot.batteryPercent ?? 100) < criticalBatteryPercent
    }

    /// Adaptör takıldı (pille çalışmıyor) ya da pil eşiğin payla üstüne çıktı: pil beklemesi kalkar.
    public static func batteryRecovered(_ snapshot: PowerSnapshot) -> Bool {
        snapshot.source != .battery || (snapshot.batteryPercent ?? 100) >= criticalBatteryPercent + batteryRecoveryMargin
    }
}

/// Uyku engelinin arayüzü (testler sahtesini verir: gerçek IOPM engeli alınmaz).
public protocol SleepGuarding: AnyObject, Sendable {
    /// Engeli alır (ekran isteğe bağlı) ve sistemde doğrular. Engel tutulurken yeniden çağrılınca ekran engeli alınır ya da
    /// bırakılır, sistem engeli korunur.
    func begin(keepDisplayAwake: Bool) -> SleepGuard.Status
    /// Engelleri bırakır. - Returns: Bıraktıktan sonra sistem listesinde hâlâ görünen engel var mı?
    func end() -> Bool
    var isHeld: Bool { get }
}

/// Aktarımlar sürerken Mac'in uyumasını engelleyen ve bunu sistemin kendi kayıtlarında doğrulayan bekçi.
///
/// `caffeinate -i` ile aynı türde (`PreventUserIdleSystemSleep`) bir engel alır; istenirse ekran için de
/// (`PreventUserIdleDisplaySleep`, `caffeinate -d`). Doğrulama, sistemin süreç başına tuttuğu engel listesinde
/// (`pmset -g assertions` çıktısının kaynağı) bu engellerin gerçekten göründüğüne bakar.
public final class SleepGuard: SleepGuarding, @unchecked Sendable {
    public struct Status: Equatable, Sendable {
        /// Sistem uykusu engeli alındı ve sistem listesinde görülüyor.
        public var systemSleepPrevented: Bool
        /// Ekran engeli istendi ve sistem listesinde görülüyor.
        public var displaySleepPrevented: Bool
        /// Engel istendi ama sistem listesinde görülmedi.
        public var unverified: Bool

        public init(systemSleepPrevented: Bool = false, displaySleepPrevented: Bool = false, unverified: Bool = false) {
            self.systemSleepPrevented = systemSleepPrevented
            self.displaySleepPrevented = displaySleepPrevented
            self.unverified = unverified
        }
    }

    /// `pmset -g assertions` çıktısında görünen adlar.
    public let systemReason: String
    public let displayReason: String
    private let system: SleepAssertion
    private let display: SleepAssertion

    public init(reason: String) {
        systemReason = reason
        displayReason = reason + " (display)"
        system = SleepAssertion(reason: systemReason, type: kIOPMAssertionTypePreventUserIdleSystemSleep)
        display = SleepAssertion(reason: displayReason, type: kIOPMAssertionTypePreventUserIdleDisplaySleep)
    }

    @discardableResult
    public func begin(keepDisplayAwake: Bool) -> Status {
        system.acquire()
        if keepDisplayAwake { display.acquire() } else { display.release() }
        return status(expectDisplay: keepDisplayAwake)
    }

    @discardableResult
    public func end() -> Bool {
        system.release()
        display.release()
        let names = SleepAssertion.activeAssertionNames()
        return names.contains(systemReason) || names.contains(displayReason)
    }

    public var isHeld: Bool { system.isHeld }

    public func status(expectDisplay: Bool) -> Status {
        let names = SleepAssertion.activeAssertionNames()
        let systemVerified = system.isHeld && names.contains(systemReason)
        let displayVerified = display.isHeld && names.contains(displayReason)
        return Status(
            systemSleepPrevented: systemVerified,
            displaySleepPrevented: displayVerified,
            unverified: !systemVerified || (expectDisplay && !displayVerified)
        )
    }
}

/// Engelin ne zaman alınıp bırakılacağı ve ne zaman duyurulacağı (saat dışarıdan verilir; testler).
///
/// Aktarımlar sık başlar ve biter (sıradakine geçiş, biten bir indirmenin ardından sıradaki, Transmission'ın durum
/// değişimleri). Engel ilk veri taşıyan aktarımda hemen alınır; son aktarım durduktan sonra `releaseGrace` boyunca yeni bir
/// aktarım başlamazsa bırakılır. "Mac uyanık kalacak" yalnızca engel `announceDelay` boyunca tutulmuş ve aktarım hâlâ
/// sürüyorsa duyurulur; "uyku engeli kaldırıldı" yalnızca başlangıcı duyurulmuş bir engel gerçekten bırakılınca (bütün
/// aktarımlar bitip bekleme dolunca, ayar kapanınca) duyurulur. Ayar kapanınca engel beklemeden bırakılır.
public struct SleepHoldMachine: Equatable, Sendable {
    /// Son aktarım durduktan sonra engelin bırakılması için beklenen süre. Sıradaki aktarıma geçiş bir iki yenileme sürer
    /// (etkinken 1 sn, boştayken 3 sn); kum havuzu yeni bir klasör için rclone'u en çok 30 sn bekletir. macOS'in en kısa boşta
    /// uyku süresi 1 dakikadır: 30 sn geç bırakmak Mac'i fark edilir biçimde uzun uyanık tutmaz.
    public static let defaultReleaseGrace: Duration = .seconds(30)
    /// Engel bu kadar tutulup aktarım hâlâ sürüyorsa başlangıç duyurulur: birkaç saniyelik bir indirme bildirim göstermez.
    public static let defaultAnnounceDelay: Duration = .seconds(5)

    public enum Event: Equatable, Sendable {
        /// Engel şimdi alınır.
        case acquire
        /// "Mac aktarımlar bitene kadar uyanık kalacak" duyurulur.
        case announce
        /// Engel bırakılır; `announce` ise "uyku engeli kaldırıldı" duyurulur.
        case release(announce: Bool)
    }

    public let releaseGrace: Duration
    public let announceDelay: Duration
    public private(set) var isHeld = false
    public private(set) var heldSince: ContinuousClock.Instant?
    /// Engel tutulurken veri taşıyan aktarımın kalmadığı an (bekleme bunun üzerinden sayılır).
    public private(set) var idleSince: ContinuousClock.Instant?
    public private(set) var announced = false

    public init(releaseGrace: Duration = defaultReleaseGrace, announceDelay: Duration = defaultAnnounceDelay) {
        self.releaseGrace = releaseGrace
        self.announceDelay = announceDelay
    }

    /// - Parameters:
    ///   - active: Veri taşıyan bir aktarım var mı (sırada bekleyen ve gönderilen torrentler sayılmaz).
    ///   - enabled: "Aktarım sürerken Mac'in uyumasını engelle" açık mı.
    public mutating func update(active: Bool, enabled: Bool, now: ContinuousClock.Instant) -> [Event] {
        guard enabled else { return isHeld ? [release()] : [] }
        var events: [Event] = []
        if active {
            idleSince = nil
            if !isHeld {
                isHeld = true
                heldSince = now
                announced = false
                events.append(.acquire)
            }
            if !announced, let heldSince, now - heldSince >= announceDelay {
                announced = true
                events.append(.announce)
            }
        } else if isHeld {
            let since = idleSince ?? now
            idleSince = since
            if now - since >= releaseGrace { events.append(release()) }
        }
        return events
    }

    /// Engel beklemeden ve duyurmadan bırakılır (çıkış). - Returns: Engel tutuluyordu.
    @discardableResult
    public mutating func reset() -> Bool {
        let wasHeld = isHeld
        self = SleepHoldMachine(releaseGrace: releaseGrace, announceDelay: announceDelay)
        return wasHeld
    }

    private mutating func release() -> Event {
        let announce = announced
        reset()
        return .release(announce: announce)
    }
}
