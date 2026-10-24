# Snapshot Audit Skill — Persisted Data & Bundle Metadata Compatibility

> **Memory Category:** TencentDB Procedural Memory (Skill Asset)
> **Trigger:** Changing `TransferRecord`, `RcloneSpec`, `AppSettings` keys, engine state folders or `Support/Info.plist`.

---

## 1. Checks

1. New `TransferRecord` / `RcloneSpec` fields decode with defaults when missing; unknown enum values fall back safely (`TransferStatus` → `.paused`, `TransferDirection` → `.download`). Extend `TransferRecordTests.decodesOldAndUnknownValues`.
2. `TransferRecordStore.currentVersion` is bumped only with a migration; a corrupt file is set aside, never deleted.
3. `AppSettings` keys are listed in `Key.all` (so Reset removes them) and clamp out-of-range stored values.
4. Engine state folders (`~/Library/Application Support/Descarcator/{aria2,transmission,rclone}`) stay 0700 and their secret-bearing files 0600.
5. `Info.plist`: bundle id `com.babadogantech.descarcator`, `CFBundleLocalizations` = tr/en/ro, document types and the `magnet` scheme localized in every `InfoPlist.strings` (`infoPlistNamesAreLocalized`); `NSBonjourServices` equals `BonjourServiceType.allCases` and `NSLocalNetworkUsageDescription` is translated in every `InfoPlist.strings` (`BonjourTests.infoPlistDeclaresTheBrowsedServicesAndLocalNetworkUse`).
