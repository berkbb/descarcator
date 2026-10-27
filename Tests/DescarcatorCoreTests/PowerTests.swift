// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import IOKit.pwr_mgt
import Testing
@testable import DescarcatorCore

/// Güç önerileri, uyku engelinin bekleme kuralları ve gerçek IOPM engeli (Copiator'ın testlerinden uyarlandı). Gerçek
/// engel testleri engeli yalnızca kısa süre tutar ve her durumda bırakır (`defer`).
@Suite struct PowerAdviceTests {
    @Test func powerAdviceRules() {
        let desktop = PowerSnapshot(source: .ac, hasBattery: false)
        #expect(PowerAdvisor.advice(for: desktop, keepDisplayAwake: false) == [.displayMaySleep])
        #expect(PowerAdvisor.advice(for: desktop, keepDisplayAwake: true).isEmpty)

        let laptopPlugged = PowerSnapshot(source: .ac, hasBattery: true, batteryPercent: 80, isCharging: true)
        #expect(PowerAdvisor.advice(for: laptopPlugged, keepDisplayAwake: true) == [.lidClosesSleep])

        let onBattery = PowerSnapshot(source: .battery, hasBattery: true, batteryPercent: 64, lowPowerMode: true)
        #expect(PowerAdvisor.advice(for: onBattery, keepDisplayAwake: false) == [.onBattery, .lowPowerMode, .lidClosesSleep, .displayMaySleep])
        #expect(PowerAdvisor.advice(for: PowerSnapshot(source: .battery, hasBattery: true, batteryPercent: 15), keepDisplayAwake: true).first == .batteryLow)
        #expect(PowerAdvisor.advice(for: PowerSnapshot(source: .battery, hasBattery: true, batteryPercent: 4), keepDisplayAwake: true).first == .batteryCritical)
        // Sınırlar: %20 ve %10 hâlâ bir üst basamaktır; yüzdesi bilinmeyen pil yeterli sayılır.
        #expect(PowerAdvisor.advice(for: PowerSnapshot(source: .battery, hasBattery: true, batteryPercent: 20), keepDisplayAwake: true).first == .onBattery)
        #expect(PowerAdvisor.advice(for: PowerSnapshot(source: .battery, hasBattery: true, batteryPercent: 10), keepDisplayAwake: true).first == .batteryLow)
        #expect(PowerAdvisor.advice(for: PowerSnapshot(source: .battery, hasBattery: true), keepDisplayAwake: true).first == .onBattery)
        // Kesintisiz güç kaynağı pil sayılmaz.
        #expect(PowerAdvisor.advice(for: PowerSnapshot(source: .ups, hasBattery: false), keepDisplayAwake: true).isEmpty)

        // Engel sürerken yalnızca yeni çıkan uyarılar bildirilir; bilgi niteliğindeki öneriler hiç bildirilmez.
        let before = PowerAdvisor.advice(for: laptopPlugged, keepDisplayAwake: false)
        let after = PowerAdvisor.advice(for: PowerSnapshot(source: .battery, hasBattery: true, batteryPercent: 15), keepDisplayAwake: false)
        #expect(PowerAdvisor.newWarnings(previous: before, current: after) == [.batteryLow])
        #expect(PowerAdvisor.newWarnings(previous: after, current: after).isEmpty)
        #expect(PowerAdvisor.newWarnings(previous: [], current: [.lidClosesSleep, .displayMaySleep]).isEmpty)
        #expect(PowerAdvice.allCases.filter(\.isWarning) == [.onBattery, .batteryLow, .batteryCritical, .lowPowerMode])
    }

    @Test func currentPowerSnapshotIsReadable() {
        let snapshot = PowerSnapshot.current()
        #expect(snapshot.source != .unknown || !snapshot.hasBattery)
        if let percent = snapshot.batteryPercent { #expect((0...100).contains(percent)) }
        #expect(snapshot.logDescription.hasPrefix("power source "))
    }

    /// Günlükteki açıklama kısa ve sabittir (yol, ad yok).
    @Test func logDescriptionNamesOnlyThePowerState() {
        #expect(PowerSnapshot(source: .battery, hasBattery: true, batteryPercent: 15, isCharging: false, lowPowerMode: true).logDescription
            == "power source battery, battery 15%, Low Power Mode on")
        #expect(PowerSnapshot(source: .ac, hasBattery: true, batteryPercent: 80, isCharging: true).logDescription
            == "power source ac, battery 80% (charging), Low Power Mode off")
        #expect(PowerSnapshot(source: .ac, hasBattery: false).logDescription == "power source ac, no battery, Low Power Mode off")
    }
}

/// Bekleme kuralları sahte saatle: engel hemen alınır, 5 sn sonra duyurulur, son aktarımdan 30 sn sonra bırakılır.
@Suite struct SleepHoldMachineTests {
    let start = ContinuousClock.now

    func at(_ seconds: Double) -> ContinuousClock.Instant { start + .milliseconds(Int(seconds * 1000)) }

    @Test func defaultValues() {
        #expect(SleepHoldMachine.defaultReleaseGrace == .seconds(30))
        #expect(SleepHoldMachine.defaultAnnounceDelay == .seconds(5))
    }

    @Test func acquiresAtOnceAndAnnouncesAfterTheDelay() {
        var machine = SleepHoldMachine()
        #expect(machine.update(active: false, enabled: true, now: at(0)).isEmpty)
        #expect(machine.update(active: true, enabled: true, now: at(1)) == [.acquire])
        #expect(machine.isHeld)
        #expect(machine.update(active: true, enabled: true, now: at(5.9)).isEmpty)
        #expect(machine.update(active: true, enabled: true, now: at(6)) == [.announce])
        // Bir kez duyurulur.
        #expect(machine.update(active: true, enabled: true, now: at(60)).isEmpty)
        #expect(machine.announced)
    }

    /// Art arda aktarımlar (sıradakine geçiş, Transmission'ın durum değişimi) engeli bırakmaz ve yeniden duyurulmaz.
    @Test func backToBackTransfersDoNotFlap() {
        var machine = SleepHoldMachine()
        var events: [SleepHoldMachine.Event] = []
        events += machine.update(active: true, enabled: true, now: at(0))
        events += machine.update(active: true, enabled: true, now: at(10))
        // Beş kez: 29 sn boşluk, sonra yeni aktarım.
        var time = 10.0
        for _ in 0..<5 {
            for step in stride(from: 1.0, through: 29.0, by: 3.0) { events += machine.update(active: false, enabled: true, now: at(time + step)) }
            time += 29.5
            events += machine.update(active: true, enabled: true, now: at(time))
        }
        #expect(events == [.acquire, .announce])
        #expect(machine.isHeld)
    }

    @Test func releasesOnlyAfterTheGraceAndAnnouncesOnlyAnAnnouncedHold() {
        var machine = SleepHoldMachine()
        _ = machine.update(active: true, enabled: true, now: at(0))
        _ = machine.update(active: true, enabled: true, now: at(5))
        #expect(machine.update(active: false, enabled: true, now: at(100)).isEmpty)
        #expect(machine.update(active: false, enabled: true, now: at(129.9)).isEmpty)
        #expect(machine.update(active: false, enabled: true, now: at(130)) == [.release(announce: true)])
        #expect(!machine.isHeld && !machine.announced && machine.heldSince == nil && machine.idleSince == nil)
        #expect(machine.update(active: false, enabled: true, now: at(200)).isEmpty)

        // Birkaç saniyelik bir indirme: engel alınır ve bekleme sonunda sessizce bırakılır.
        #expect(machine.update(active: true, enabled: true, now: at(300)) == [.acquire])
        #expect(machine.update(active: false, enabled: true, now: at(302)).isEmpty)
        #expect(machine.update(active: false, enabled: true, now: at(332)) == [.release(announce: false)])
    }

    /// Ayar kapanınca engel beklemeden bırakılır; açılınca aktarım sürüyorsa hemen alınır. Kapalıyken hiçbir şey olmaz.
    @Test func settingChangesApplyAtOnce() {
        var machine = SleepHoldMachine()
        #expect(machine.update(active: true, enabled: false, now: at(0)).isEmpty)
        #expect(machine.update(active: true, enabled: true, now: at(1)) == [.acquire])
        #expect(machine.update(active: true, enabled: true, now: at(7)) == [.announce])
        #expect(machine.update(active: true, enabled: false, now: at(8)) == [.release(announce: true)])
        #expect(machine.update(active: true, enabled: false, now: at(9)).isEmpty)
        #expect(machine.update(active: true, enabled: true, now: at(10)) == [.acquire])
        // Bekleme sırasında kapanınca da hemen bırakılır.
        #expect(machine.update(active: false, enabled: true, now: at(11)).isEmpty)
        #expect(machine.update(active: false, enabled: false, now: at(12)) == [.release(announce: false)])
    }

    @Test func resetReleasesWithoutAnEvent() {
        var machine = SleepHoldMachine(releaseGrace: .seconds(2), announceDelay: .zero)
        #expect(machine.update(active: true, enabled: true, now: at(0)) == [.acquire, .announce])
        let wasHeld = machine.reset()
        #expect(wasHeld)
        #expect(!machine.isHeld && machine.releaseGrace == .seconds(2) && machine.announceDelay == .zero)
        let heldAgain = machine.reset()
        #expect(!heldAgain)
    }
}

/// Gerçek IOPM engeli: sistemin engel listesinde doğrulanır ve bırakılınca listeden çıkar; ekran engeli isteğe bağlıdır.
@Suite struct SleepGuardSystemTests {
    @Test func sleepGuardIsVerifiedAgainstTheSystem() {
        let reason = "Descarcator test guard \(UUID().uuidString)"
        let guardian = SleepGuard(reason: reason)
        defer { guardian.end() }
        let status = guardian.begin(keepDisplayAwake: false)
        #expect(status.systemSleepPrevented)
        #expect(!status.displaySleepPrevented)
        #expect(!status.unverified)
        #expect(SleepAssertion.activeAssertionNames().contains(reason))
        #expect(!SleepAssertion.activeAssertionNames().contains(reason + " (display)"))

        let withDisplay = guardian.begin(keepDisplayAwake: true)
        #expect(withDisplay.systemSleepPrevented && withDisplay.displaySleepPrevented && !withDisplay.unverified)
        #expect(SleepAssertion.activeAssertionNames().contains(reason + " (display)"))

        // Ekran engeli bırakılır, sistem engeli kalır.
        let withoutDisplay = guardian.begin(keepDisplayAwake: false)
        #expect(withoutDisplay.systemSleepPrevented && !withoutDisplay.displaySleepPrevented && !withoutDisplay.unverified)
        #expect(!SleepAssertion.activeAssertionNames().contains(reason + " (display)"))

        #expect(guardian.end() == false)
        let names = SleepAssertion.activeAssertionNames()
        #expect(!names.contains(reason) && !names.contains(reason + " (display)"))
        #expect(!guardian.isHeld)
        #expect(guardian.status(expectDisplay: false).unverified)
    }

    @Test func displayAssertionTypeIsUsed() {
        let reason = "Descarcator display \(UUID().uuidString)"
        let assertion = SleepAssertion(reason: reason, type: kIOPMAssertionTypePreventUserIdleDisplaySleep)
        defer { assertion.release() }
        #expect(assertion.acquire())
        #expect(SleepAssertion.activeAssertionNames().contains(reason))
        assertion.release()
        #expect(!SleepAssertion.activeAssertionNames().contains(reason))
    }
}
