# Mathematical, Byte-Counting & Unit Invariants (`math_rules.md`)

> **Memory Category:** Declarative Domain Rule
> **Source:** Project domain invariants (`DescarcatorShared`, `DescarcatorCore`)
> **Version / Date:** 1.0.0 (content of 2026-10-24)
> **Last Reviewed:** 2026-11-04
> **Change Summary:** 2026-11-04: header aligned with the standard rule files and every cited symbol re-checked against `Sources/` through the code graph (the saturating helpers live in `DescarcatorShared/SaturatingMath.swift`, not `Transfer.swift`); rule content otherwise unchanged from 1.0.0 (2026-10-24: initial Descarcator invariants: saturating sums, per-engine unit conversions, ETA, combined progress, polling and persistence windows).
> **Scope:** Saturating `Int64` byte arithmetic, unit conversions between engines, progress and ETA, polling and persistence windows.

---

## 1. Saturating `Int64` Byte Arithmetic

- **Rule:** Never sum transfer sizes or speeds with unchecked `+`. Use `Int64.saturatingAdding(_:)` / `Sequence<Int64>.saturatingSum()` (`Sources/DescarcatorShared/SaturatingMath.swift`).
- $$\text{saturatingAdd}(a, b) = \min(\max(a + b, \text{Int64.min}), \text{Int64.max})$$
- Engine numbers that do not fit `Int64` (aria2 sends decimal strings) clamp to `Int64.max` (`JSONValue.int64`, `RPCTransport.swift`).

## 2. Engine Units

| Engine | Sizes | Speeds sent to the engine | Notes |
| :--- | :--- | :--- | :--- |
| aria2 | decimal strings, bytes | `max-overall-download-limit` in bytes/s (`0` = unlimited) | `max-connection-per-server` ∈ [1, 16], `max-concurrent-downloads` ∈ [1, 50] (`Aria2Configuration.Settings.clamped`) |
| Transmission | JSON numbers, bytes | `speed-limit-down/up` in **KB/s (1000 bytes)**, at least 1, with `*-enabled` | `eta` −1/−2 = unknown; `uploadRatio` −1/−2 = not available |
| rclone | JSON numbers, bytes | `core/bwlimit rate = "UP:DOWN"`, each `"<n>B"` or `off` | A number **without** a suffix means KiB/s in rclone; always send the `B` suffix (`RcloneClient.bandwidthRate`). |

- The app stores limits in KB/s (1000 bytes) and converts once: $$\text{bytes/s} = \text{KB/s} \times 1000$$
- Displayed sizes use the file-style byte count of the selected language with digits for zero (`spellsOutZero: false`).

## 3. Progress and ETA

- $$\text{fraction} = \min(1, \max(0, \text{completed} / \text{total}))$$, undefined when the total is unknown or zero; finished and seeding transfers report 1.
- $$\text{ETA} = \lceil (\text{total} - \text{completed}) / \text{speed} \rceil$$, only when speed > 0, total is known and completed < total; otherwise no estimate.
- Dock progress: the ratio of the saturating sums of completed and total bytes over active transfers with a known total (`TransferMath.combinedFraction`).

## 4. Time Windows

- Polling: every 1 s while any transfer is active, otherwise every 3 s; only one refresh runs at a time (`AppModel.refresh`, guarded by `refreshInFlight`).
- `transfers.json` is written at most every 5 s; adding, removing and quitting write immediately.
- aria2 writes its session every 15 s and at shutdown; rclone keeps finished job status for 24 h (`--rc-job-expire-duration`).
- Engine readiness: up to 20 s per launch attempt, at most 3 attempts with a new loopback port (`EngineLaunch`).
