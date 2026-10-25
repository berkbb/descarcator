# AGENTS.md — Primary Constitution & L3 Persona Governance

> **Language Mandate:** All files inside `.agents/` (`AGENTS.md`, `context/`, `rules/`, `skills/`) **MUST** be written exclusively in English. Inline comments and docstrings inside `Sources/`, `Tests/`, and `Scripts/` may remain in Turkish as part of the developer's native workflow.

---

## 1. Project Identity & Mission

**Descarcator** (`descarcator-mac-universal`, bundle id `com.babadogantech.descarcator`) is a native macOS 26 (Tahoe) universal (`arm64` + `x86_64`) download manager built with Swift 6.2 and SwiftUI (Liquid Glass). It is the sibling of **Arhivar** (archiver) and **Copiator** (copier) and combines one transfer queue for links, torrents and server transfers with a remote file browser. It bundles three engines inside the app and runs each as a separate process controlled over a local RPC channel:

| Engine | Executable in `Contents/MacOS` | Role | Control channel |
| :--- | :--- | :--- | :--- |
| aria2 1.37.0 | `aria2c` | HTTP, HTTPS, FTP, Metalink | JSON-RPC `http://127.0.0.1:<port>/jsonrpc`, `token:<secret>` |
| Transmission 4.1.4 | `transmission-daemon` | BitTorrent (torrent files, magnet links) | RPC `http://127.0.0.1:<port>/transmission/rpc`, Basic auth + `X-Transmission-Session-Id` |
| rclone v1.75.2 | `rclone` (`rclone rcd`) | SFTP, FTP, WebDAV, S3, SMB, HTTP and every remote in the rclone config | rc API `http://127.0.0.1:<port>/`, Basic auth |

License: **GPL-3.0-or-later**.

### Constitutional Invariants (Non-Negotiable)

1. **Process Boundary & License Compliance:** engines are never linked. aria2 and transmission-daemon are built from the unmodified upstream release tarballs by `Scripts/build-aria2.sh` / `Scripts/build-transmission.sh`; rclone is the official release binaries merged with `lipo` by `Scripts/fetch-rclone.sh`. Provenance (URL, package SHA-256, flags, binary SHA-256, dependencies) lives in `Vendor/<engine>/SOURCE.txt`. Every Swift source starts with `// SPDX-License-Identifier: GPL-3.0-or-later`.
2. **Verified, System-Only Engines:** every download in the engine scripts is SHA-256 verified (pinned for the default version, cross-checked against a second source); every bundled engine is universal and links only against `/usr/lib` and `/System/Library/Frameworks` (`check_universal_system_only`, `Scripts/verify_bundle.sh`).
3. **Loopback-Only, Authenticated Control:** every RPC endpoint binds to `127.0.0.1` with a new random secret per launch (`Secret.token`); `LoopbackTransport` refuses any other host. Transmission's RPC always requires authentication and its whitelist stays on. Finder volumes' rc endpoints follow the same rule; their NFS servers bind to `127.0.0.1` only (`--addr 127.0.0.1:0`) and have no authentication, which Settings › Volumes states for shared Macs.
4. **No Secrets on Command Lines:** aria2's `rpc-secret` is passed in a 0600 `aria2.conf`, Transmission's password in its 0600 `settings.json` (hashed by the daemon), rclone's in `RCLONE_RC_USER`/`RCLONE_RC_PASS`. The rclone config encryption password lives only in the Keychain: it is written through `security -i` standard input and reaches rclone through `--password-command` (`/usr/bin/security find-generic-password … -w`), never as an argument or environment value. Launch argument lists must never contain a secret.
5. **Never Overwrite or Corrupt User Files:** aria2 runs with `allow-overwrite=false`, `auto-file-renaming=true` and `continue=false` (it never appends to a same-named file without its `.aria2` control file); rclone transfers that meet a same-named item ask (keep both with a Finder-style free name is the default, `UniqueName.available`/`free`); replacing needs a second confirmation, moves local items to the Trash and keeps the previous server version in `.descarcator-versions` (`RemoteBackup`); editing sessions upload only after one confirmation per session and ask when the server file changed; server-side moves and copies never target an existing name.
6. **Never Delete Permanently:** Transmission removal always sends `delete-local-data: false`; "Remove and move data to Trash" moves only the transfer's own items (and its `.aria2` / `.part` / `.partial` files) to the Trash after `DownloadTrash.check` proves they are inside the transfer's folder and are not the folder itself. Deleting remote items is explicit, confirmed and says it is usually permanent; `RcloneClient.purge` refuses the remote root.
7. **Quarantine Every Download:** command-line engines do not set `com.apple.quarantine`; the app marks every finished download (files and folders, never following symlinks) via Launch Services quarantine properties with an `xattr` fallback (`DownloadQuarantine.apply`). Data that was already complete when first seen (seeding existing files) is not marked.
8. **No Orphaned Engines:** every engine process registers with `ChildProcessGuard`; crash handlers terminate children and then end the app for certain (default action restored, signal unblocked and re-raised, `_exit` as a last resort — `SA_RESETHAND` is not applied to SIGTRAP/SIGILL), launch reaping stops processes left by a killed session (PID + exact start time + launchd parent), and aria2 additionally runs with `stop-with-process=<app pid>`. Quitting saves the aria2 session, closes the Transmission session and stops rclone jobs before the app exits (`applicationShouldTerminate` → `.terminateLater`). Every Finder volume is its own `rclone nfsmount` process, registered the same way; quitting waits for (or, on request, leaves in the cache) its pending uploads and unmounts it, and dead volumes (rclone gone, NFS mount left) are force-unmounted when the process exits and at launch, found only through `getfsstat` so the app never hangs on them.
9. **Engine Independence:** every engine maps to the common `Transfer` model (`Aria2Mapper`, `TransmissionMapper`, rclone records) and is addressed by a stable `TransferID` (`aria2:<gid>`, `transmission:<hashString>`, `rclone:<uuid>`). Queue, persistence and UI never depend on engine wire formats.
10. **Complete Trilingual Localization (`tr`, `en`, `ro`), Mandatory 1:1 Exact Translation & Dedicated File per Language:** every user-facing string is an `LKey` generated from `Scripts/dev/strings_source.py` into `Resources/{tr,en,ro}.lproj/Localizable.strings` and `InfoPlist.strings`. Missing keys, extra keys, English left in other tables, mismatched format specifiers and hard-coded view text fail `swift test`.
11. **Backward-Compatible Persistence:** `TransferRecord` decodes missing or unknown values with defaults (unknown status → paused); a corrupt `transfers.json` is set aside, never deleted.
12. **Serialized Refresh:** only one `AppModel.refresh()` runs at a time, and a queued rclone transfer is marked active before its start call is awaited, so a transfer can never be started twice.
13. **Verified Sleep Prevention:** a transfer that moves data holds a `SleepAssertion` (`caffeinate -i` equivalent) when enabled; seeding never keeps the Mac awake.
14. **User-Rejected Scope:** see `context/user_rejected_spec.md`.

---

## 2. TencentDB Agent Memory Four-Tier Pyramid (L0–L3)

| Tier | Category | Scope in Descarcator | Storage / Artifact |
| :--- | :--- | :--- | :--- |
| **L0** | **Conversation / Execution Logs** | Raw turns, `swift test` output, engine output tails | Session transcripts & temporary build outputs |
| **L1** | **Atom (Atomic Parameters)** | `EngineLaunch.readinessTimeout = 20 s`, `attempts = 3`, `EngineProcess.terminateGracePeriod = 8 s`, `tailLimit = 16 KiB`, `activeInterval = 1 s`, `idleInterval = 3 s`, record save window = 5 s, `LinkClassifier.maxLinks = 1000`, `maxLength = 64 KiB`, `AppModel.maxMetadataFileBytes = 16 MiB`, `DownloadQuarantine.maxItems = 200 000`, `RemoteSetup.defaultSignInTimeout = 600 s`, `RemoteSetup.maxJumps = 8`, `FileChangeWatcher` debounce = 0.4 s, `AppModel.sessionLifetime = 300 s` (rclone's backend cache lifetime), `BonjourResolver.resolve` timeout = 5 s, `AppModel.quickLookLimit = 100 MiB`, `RcloneClient.runJob` poll = 150 ms, editing and Quick Look folders 0700, `RcloneMount.defaultReadinessTimeout = 90 s`, volume cache defaults 30 days / 10 GB (`AppSettings.defaultCacheMaxAgeDays`, `defaultCacheMaxSizeGB`), `MountRecovery` `umount` 20 s and `umount -f` / `diskutil unmount force` 15 s each, quit-upload poll 500 ms, `ConnectionHistory.limit = 12`, `MountOptions.defaultWriteBackSeconds = 10`, `RcloneMount.filterInterval = 500 ms`, `VolumeUploadFilter.holdSeconds = 315 360 000`, `VFSQueueItem.reportedFailureAttempts = 3` | `EngineLaunch.swift`, `EngineProcess.swift`, `AppModel.swift` |
| **L2** | **Scenario (Engine & Runtime States)** | `AppModel` (`EngineState`, transfers, records, browser state), `AppSettings` (`UserDefaults`), `transfers.json`, engine state folders | `context/symbolic_memory_graph.md`, `context/domain_wiki.md` |
| **L3** | **Persona (Governance & Invariants)** | Constitution, security redlines, SDD gates, localization rules | `AGENTS.md`, `rules/`, `context/user_rejected_spec.md` |

---

## 3. Mandatory Agent Workflow

1. **Constitutional Alignment:** Read this file before modifying any source file, script, or resource.
2. **Context & Symbol Lookup:** Consult `context/domain_wiki.md`, `context/code_graph_wiki.md`, `context/symbolic_memory_graph.md`, and `context/reflexion_memory_log.md` before changing engine launch options, RPC calls, status mapping, persistence or the refresh loop.
3. **Rule Verification:** Check `rules/about_rules.md`, `rules/math_rules.md`, `rules/ui_rules.md`, and `rules/github_spec_kit.md`.
4. **Skill Execution:** Use `skills/sentinel_test_skill.md` to validate changes with `swift test` before completing any task; `skills/engine_maintenance_skill.md` when touching `Vendor/` or the engine scripts; `skills/snapshot_audit_skill.md` when touching persisted data or `Info.plist`.
5. **Roadmap & Redlines:** planned work lives only in `context/roadmap.md` (remove items when shipped); never re-propose items in `context/user_rejected_spec.md`.
