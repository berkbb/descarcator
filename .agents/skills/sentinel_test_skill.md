# Sentinel Test Skill — Test Execution & Static Validation

> **Memory Category:** TencentDB Procedural Memory (Skill Asset)
> **Trigger:** Before committing, packaging, or completing any code/resource change in `Descarcator`.

---

## 1. Purpose

Validates `DescarcatorCore` and `Descarcator` across unit tests (fake RPC transports), live tests with the three real bundled engines, the app model flows, off-screen SwiftUI rendering in three languages, and trilingual (`tr`, `en`, `ro`) localization parity.

## 2. Standard Execution Procedure

### Step 1: Regenerate strings if the source changed
```bash
/opt/homebrew/opt/python@3/libexec/bin/python3 -I Scripts/dev/generate_strings.py
```

### Step 2: Run the Full Swift Test Suite
```bash
swift test
```
- **Expected Result:** all suites pass: `LocalizationTests` (free functions), `HardcodedTextGuardTests`, `Aria2MappingTests`, `TransmissionMappingTests`, `RcloneModelTests`, `ConnectionDraftTests`, `LinkClassifierTests`, `TransferRecordTests`, `HelperTests`, `EngineSandboxModelTests`, `EngineSandboxKernelTests`, `RcloneSandboxModelTests`, `EngineSandboxLiveTests`, `LiveEngineTests`, `RemoteVersionTests`, `RemoteEditingTests`, `RemoteAddressTests`, `RemoteFileLiveTests`, `MountModelTests`, `LiveMountTests`, `ConnectionHistoryTests`, `TransferRowActionTests`, `TransferEmptyStateTests`, `TransferActionsAppTests`, `AppModelTests` (including `RemoteFileAppTests.swift`, `MountAppTests.swift`, `LoginItemAppTests.swift`, `WorkspaceAppTests.swift` and `SandboxAppTests.swift`), `WindowLayoutTests`, `ViewRenderTests`.
- **Sandbox on:** live and app suites run the engines in their `sandbox-exec` profiles with a fake home (`testSandbox`); they never touch the real `~/.ssh` or keychains. A denial shows in `log show --predicate 'eventMessage CONTAINS "deny("'`.
- **No leftovers:** afterwards `mount | grep localhost:/` prints nothing and `pgrep -fl "$(pwd)/Vendor"` finds no `rclone`, `aria2c` or `transmission-daemon`. Live mount tests mount only in temporary folders with `-o nobrowse`.
- **Real Engine Requirement:** live and app suites use `Vendor/<engine>/<binary>` (or `DESCARCATOR_ARIA2`, `DESCARCATOR_TRANSMISSION`, `DESCARCATOR_RCLONE` for core tests). If one is missing, run its build script so no suite is skipped. Tests never leave the Mac: HTTP comes from a local `rclone serve http`, torrents are trackerless with DHT/PEX/LPD off.

### Step 3: Inspect the UI (after view changes)
```bash
DESCARCATOR_SNAPSHOT_DIR=/tmp/descarcator-snapshots swift test --filter ViewRenderTests
```
- Writes every screen in Turkish, English and Romanian (light and dark) as PNG files.

### Step 4: Verify the Universal App Bundle (when packaging)
```bash
./Scripts/build_app.sh && ./Scripts/verify_bundle.sh
```
- Checks a universal app and engines, system-only linkage, engine versions, license and source files, per-language strings, the `magnet` scheme and the code signature.
