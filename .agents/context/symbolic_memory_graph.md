# Symbolic Memory Graph — State Topology & Node Lookup

> **Memory Category:** TencentDB Symbolic Short-Term Memory Topo-Graph
> **Scope:** State machines, execution pipelines, and symbolic `node_id` lookup for `Descarcator`.

---

## 1. Symbolic Node Lookup Table

| `node_id` | Symbol | File | Role |
| :--- | :--- | :--- | :--- |
| `N_APP_MODEL` | `AppModel` | `Sources/Descarcator/AppModel.swift` | Engines, refresh loop, records, actions, remote browser |
| `N_SETTINGS` | `AppSettings` | `Sources/Descarcator/AppSettings.swift` | Preferences, engine settings, localization |
| `N_LAUNCH` | `EngineLaunch` | `Sources/DescarcatorCore/EngineLaunch.swift` | Port, process, readiness |
| `N_PROCESS` | `EngineProcess` | `Sources/DescarcatorCore/EngineProcess.swift` | Engine child process |
| `N_ARIA2` | `Aria2Service` / `Aria2Client` | `Sources/DescarcatorCore/Aria2.swift` | HTTP/FTP/Metalink |
| `N_TRANSMISSION` | `TransmissionService` / `TransmissionClient` | `Sources/DescarcatorCore/Transmission.swift` | BitTorrent |
| `N_RCLONE` | `RcloneService` / `RcloneClient` | `Sources/DescarcatorCore/Rclone.swift` | Remote storage |
| `N_RCLONE_VAULT` | `RcloneKeychain`, `RcloneConfigVault`, `FileChangeWatcher` | `Sources/DescarcatorCore/RcloneConfig.swift` | Encrypted rclone config, Keychain password, config watching |
| `N_REMOTE_SETUP` | `RemoteSetup` | `Sources/Descarcator/RemoteSetup.swift` | OAuth sign-in state machine (working → browser → question → verifying → finished / failed; failed or cancelled new setups delete the remote, failed or cancelled Sign In Again restores the original section) |
| `N_OAUTH` | `OAuthRegistrations` | `Sources/DescarcatorCore/OAuthRegistrations.swift` | Descarcator's own OAuth client IDs (single source `builtIn`) |
| `N_EDITING` | `EditingSession`, `AppModel.edit…` | `Sources/Descarcator/AppModel+Editing.swift` | Editing sessions: downloading → editing ⇄ modified → uploading → editing; conflict (server changed) and failed wait for the user; stop removes the copy or moves unsaved edits to the Trash |
| `N_REMOTE_FILES` | `RcloneClient.stat/move/copy/replace/versions`, `RemoteBackup` | `Sources/DescarcatorCore/RemoteFiles.swift`, `RemoteVersions.swift` | Server-side file operations and previous versions |
| `N_RECORDS` | `TransferRecordStore` | `Sources/DescarcatorCore/TransferRecords.swift` | `transfers.json` |
| `N_SAFETY` | `DownloadQuarantine`, `DownloadTrash` | `Sources/DescarcatorCore/DownloadSafety.swift` | Quarantine, Trash |
| `N_ORPHANS` | `ChildProcessGuard` | `Sources/DescarcatorCore/ChildProcessGuard.swift` | Child registry, crash handlers, reaping |
| `N_LINKS` | `LinkClassifier` | `Sources/DescarcatorCore/LinkClassifier.swift` | Input routing |
| `N_MOUNTS` | `RcloneMount`, `MountTable`, `MountRecovery`, `FinderVolume` | `Sources/DescarcatorCore/Mounts.swift`, `Sources/Descarcator/AppModel+Mounts.swift` | Finder volumes (`rclone nfsmount`), stale-mount recovery, pending uploads |
| `N_SANDBOX` | `EngineSandbox`, `SandboxLaunch`, `SandboxSetup`, `RcloneConfigPaths`, `AppModel.reconcileSandboxGrants` | `Sources/DescarcatorCore/EngineSandbox.swift`, `Sources/Descarcator/AppModel+Sandbox.swift` | Engine sandbox profiles (item 1), folder grants, restart when idle, fallback |
| `N_APP_UPDATE` | `AppUpdateChecker`, `UpdateSignature`, `UpdateChecksums`, `AppModel.checkForAppUpdate`, `AppModel.downloadAndVerifyAppUpdate` | `Sources/DescarcatorCore/AppUpdate.swift`, `Sources/Descarcator/AppModel+AppUpdate.swift` | App update: idle → checking → available / upToDate / noReleases / failed; download: idle → downloading → verified (version-bound Ed25519 `.dmg.relsig` required) / failed |
| `N_WORKSPACE` | `ConnectionHistory`, `AppModel.restoreWorkspace`, `LoginItemControl` | `Sources/DescarcatorCore/ConnectionHistory.swift`, `Sources/Descarcator/AppModel+Mounts.swift` | Last connection at launch, history, start at login |

## 2. Engine State Machine

```mermaid
stateDiagram-v2
    [*] --> stopped
    stopped --> starting: AppModel.startEngine
    starting --> running: EngineLaunch ready (version)
    starting --> failed: not found / not responding (3 ports)
    running --> failed: process exited (engineExited, last output lines)
    failed --> starting: Restart
    running --> stopped: prepareForTermination / restartEngine
```

## 3. Transfer State Machine

```mermaid
stateDiagram-v2
    [*] --> queued: add (aria2/transmission) or record (rclone)
    queued --> fetchingMetadata: magnet without metadata
    fetchingMetadata --> downloading
    queued --> downloading
    queued --> uploading: rclone upload
    downloading --> checking: torrent verify
    checking --> seeding
    downloading --> seeding: torrent complete
    downloading --> completed: aria2 / rclone complete
    uploading --> completed
    seeding --> completed: stopped or ratio reached
    downloading --> paused: pause
    uploading --> paused: pause (rclone job stopped)
    paused --> queued: resume
    downloading --> failed: engine error
    downloading --> checking: aria2 no longer lists it (item 59, file examined off the main thread)
    checking --> completed: complete file, no .aria2 control file (checksum matches if given)
    checking --> failed: anything less (missingInEngine) or checksum mismatch
    failed --> queued: retry (aria2 re-add, rclone restart)
    completed --> [*]: remove
    seeding --> completed: Stop Seeding (row button, no question)
    queued --> stopped: Stop (asked; engine forgets it)
    downloading --> stopped: Stop (asked; partial data kept or moved to the Trash)
    uploading --> stopped: Stop (asked)
    stopped --> [*]: remove (row ✕ at once) or Clear
    failed --> [*]: remove or Clear
```

## 4. Finder Volume State Machine (`FinderVolume.State`)

```mermaid
stateDiagram-v2
    [*] --> mounting: mount (sidebar, toolbar, File menu, menu bar, remount at launch)
    mounting --> mounted: in getfsstat + rc answers
    mounting --> [*]: failed (alert, folder removed)
    mounting --> failed: failed at launch (stays listed)
    mounted --> waitingForUploads: Unmount When Uploaded
    waitingForUploads --> unmounting: no uploads left (held names excluded)
    mounted --> unmounting: unmount (no pending uploads, or Unmount Now)
    unmounting --> mounted: busy (ask: Force Unmount)
    unmounting --> [*]: unmounted (removed from mountedVolumes)
    mounted --> [*]: ejected outside the app (process exits, mount gone)
    mounted --> failed: rclone died, dead mount force-unmounted (alert)
    failed --> mounting: Mount Again
    failed --> [*]: Don't Mount at Launch
    mounted --> [*]: quit (kept in mountedVolumes, remounted at launch)
```

## 5. Refresh Pipeline (`AppModel.refresh`, single-flight)

1. aria2 `system.multicall` → `Aria2Mapper` → live map.
2. Transmission `torrent-get` → `TransmissionMapper` → live map (+ detail files for the inspected torrent).
3. rclone: `job/status` + `core/stats` for each active record (skipped if the record changed while awaiting).
0. `refreshDiskMounts`: the mount table (`getfsstat`) for this refresh; free space is read at most once per volume (item 67).
4. `merge`: update/create records, completion handling (quarantine, notification), drop removed torrents, examine unfinished aria2 records aria2 no longer lists (`checkUnlistedAria2Download`, item 59: `checking`, then completed through `complete` or failed `missingInEngine`; never a record waiting for its disk, never while quitting); a failure on a missing or full disk becomes `waitingForDisk` instead (no failure notification); waiting records only take name, size and labels from the engine.
4b. `checkDisks`: transfers on a missing disk (or one about to be ejected) and downloads that do not fit beside the reserve wait and are paused in their engine; waits whose disk is back or that fit again resume in list order (aria2 unpause or re-add, Transmission verify then start, rclone queued); one notification per disk and reason.
4a. `reconcileSandboxGrants`: for each running engine whose profile no longer covers its required folders (and, for rclone, the items named in its configuration), restart it if it is idle, then release transfers waiting for folder access.
5. Start queued rclone records up to `maxActiveDownloads` (not while rclone restarts for its sandbox; records whose folder is not granted yet stay queued with `waitingForFolderAccess`).
6. Finder volumes: `vfs/queue` of each mounted volume through `RcloneMount.uploads()` (names in `VolumeUploadFilter` are held and left out; each mount also holds them itself every 0.5 s; pending uploads; a file counts as failing after 3 consecutive failed attempts read from `delay`, never from `tries`; one notification per newly failing file, with its own error from the volume's output); a volume whose mount vanished while its process runs is stopped and forgotten.
7. Save records (≤ every 5 s); `updateActivity`: `SleepHoldMachine` decides the sleep guard (acquire, announce after 5 s, release 30 s after the last transfer moving data; display option swap; power check every 60 s while held), then the Dock and menu bar.

## 6. Engine Sandbox Grants (`AppModel+Sandbox.swift`, item 1)

```mermaid
stateDiagram-v2
    [*] --> covered: engine started with a profile for its required folders
    covered --> missing: new download folder, Settings default folder, alias target or key file in the rclone config
    missing --> covered: engine idle → restartForSandbox (new profile) → releaseWaitingTransfers
    missing --> waiting: engine busy → transfer added paused (aria2, Transmission) or kept queued (rclone), note waitingForFolderAccess
    waiting --> covered: running transfers finish → refresh → reconcileSandboxGrants restarts the engine → transfer resumes
    missing --> attempted: restart did not cover the folder (same missing set is not retried)
    [*] --> failed: sandbox-exec missing or profile rejected → engine stopped, one alert
    failed --> unsandboxed: user chooses Run Without Sandbox (Settings › Engines switch off)
    unsandboxed --> covered: user turns the switch back on (engine restarts)
```

