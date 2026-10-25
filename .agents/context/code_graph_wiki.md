# Code-Graph Wiki — Indexed Symbols & Impact Map

> **Memory Category:** TencentDB Code-Graph Memory Asset
> **Scope:** Module boundaries, key types, call hierarchy, and cross-file modification impact map.

---

## 1. Module & File Index

### Target: `DescarcatorCore` (`Sources/DescarcatorCore/`)

| File | Primary Symbols | Responsibilities |
| :--- | :--- | :--- |
| `Transfer.swift` | `EngineKind`, `TransferID`, `TransferStatus` (`stopped`, `isActive`, `isDone`, `isFinished`), `TransferDirection`, `TransferFile`, `Transfer`, `TransferNote`, `TransferFilter`, `TransferMath`, `Int64.saturatingAdding` | Engine-independent model, filters, ETA, combined progress; `isFinished` (completed, failed, stopped) drives Clear and the row's ✕ |
| `RPCTransport.swift` | `JSONValue`, `HTTPResponse`, `RPCTransport`, `RPCError`, `LoopbackTransport`, `BasicAuth` | Flexible JSON, loopback-only HTTP |
| `EngineProcess.swift` | `EngineProcess`, `EngineError`, `LoopbackPort`, `Secret`, `PrivateFiles` | Long-running engine processes (optionally `sandbox-exec -f <profile> <engine>`, `sandboxFailure`), output tail, graceful stop, free ports, secrets, 0600 files |
| `EngineSandbox.swift` | `EngineSandbox` (`Rule`, `make`, `profileText`, `allowsWriting`, `allowsReading`, `protectedItem`, `resolved`, `personalDataFolders`/`Files`, `protectedFromWriting`), `RcloneConfigPaths`, `SandboxLaunch`, `SandboxSetup` | Engine sandbox profiles (item 1, adapted from Copiator's `Sandbox.swift`): SBPL generation and escaping, deny list, per-engine allowances, a Swift evaluator that mirrors the profile, rclone config paths that need exceptions, owner-only profile files, private `TMPDIR` |
| `EngineLaunch.swift` | `EngineLaunch.start` | Port → process → readiness loop with retries; a sandbox failure stops the retries (`EngineError.sandboxFailed`) |
| `EngineLocator.swift` | `EngineInfo`, `EngineLocator` (`bundledURL`, `locate`, `probe`, `parseVersion`), `OneShot` | Finding bundled/custom engines, version probes |
| `Aria2.swift` | `Aria2Client`, `Aria2Mapper`, `Aria2Configuration`, `Aria2Service` | aria2 JSON-RPC, status mapping, conf file, lifecycle |
| `Transmission.swift` | `TransmissionClient`, `TransmissionMapper`, `TransmissionConfiguration`, `TransmissionService` | Transmission RPC with session handshake, mapping, settings.json, lifecycle |
| `Rclone.swift` | `RemoteEntry`, `RemoteConnection`, `RemotePath`, `RcloneConfigStep`, `DriveChoices`, `RcloneClient`, `RcloneSpec`, `UniqueName`, `RcloneConfigLocation`, `RcloneService` | rclone rc API, step-by-step config (`beginRemoteSetup`, `beginReauthorization`, `continueRemoteSetup`, `oauthURL`, `stopOAuth`), sections (`section`, `replaceRemote`, `saveRemote`, `unset`, `obscure`, `dropCachedBackend`), OneDrive drive choices, remote listing, transfer specs, free names, config location, lifecycle (`--password-command`) |
| `RemoteFiles.swift` | `RemoteFileError`, `RcloneClient.stat`, `runJob`, `move`, `copy`, `createEmptyFile`, `download`, `replace`, `files(job:)`, `UniqueName.free`, `copyName`, `isValidRemoteName` | `operations/stat`, async jobs awaited by polling, server-side move/copy only onto a free name, empty files from a private staging folder, size-limited downloads (`MaxTransfer`), confirmed replacements (`IgnoreTimes` + backup), per-file progress of folder jobs |
| `RemoteVersions.swift` | `RemoteBackup`, `RemoteVersion`, `RemoteVersions`, `RcloneClient.versions`, `restore` | `.descarcator-versions` backups (`BackupDir` + dated `Suffix` via `_config`), rclone version names, S3/B2 server versions (`remote,versions=true:`) |
| `RemoteEditing.swift` | `FileDigest`, `RemoteFileState` | SHA-256 of an edited copy; server size and modification time to detect changes made by others |
| `RemoteAddress.swift` | `RemoteAddress`, `RcloneClient.address` | Item addresses from host, port and user only (sftp, ftp/ftps, smb, WebDAV/HTTP url, S3), rclone paths |
| `ShareLinks.swift` | `ShareLinkExpiry`, `RemoteShareLink`, `RcloneClient.features`, `RcloneClient.publicLink` | `operations/fsinfo` features, `operations/publiclink`, expiry read from signed links |
| `Mounts.swift` | `MountOptions`, `RcloneMountCommand`, `MountEntry`, `MountTable`, `MountPaths`, `UnmountResult`, `MountRecovery`, `VFSQueueItem` (`failedAttempts`, `isFailing`), `MountUploadLog`, `VolumeUploadFilter`, `RcloneClient.vfsQueue`, `uploadNow`, `holdBlockedUploads`, `RcloneMount` (`writeBack`, `uploadError`, `uploads`, `setBlocksAllDotNames`) | Finder volumes (item 44): `rclone nfsmount` arguments, the mount table read with `getfsstat(MNT_NOWAIT)` (never touching mount points), Descarcator's own mounts, time-limited `umount` / `umount -f` / `diskutil unmount force` in child processes, stale-mount recovery, the volume's rc (`vfs/queue`, `vfs/queue-set-expiry`), consecutive upload failures from `delay` and per-file errors from the mount's output, names never uploaded (held in the queue by a 0.5 s poll, never deleted), one actor per mount process |
| `ConnectionHistory.swift` | `ConnectionHistory`, `ConnectionHistory.Entry` | Recently opened connections and folders (item 52): dedupe, limit 12, rename, remove, tolerant property-list storage |
| `Bonjour.swift` | `BonjourServiceType`, `NearbyServer`, `ResolvedServer`, `BonjourResolver`, `BonjourBrowser` | Local network discovery (`NWBrowser`), `DNSServiceResolve`, prefilled connection drafts |
| `RcloneConfig.swift` | `RcloneConfigState`, `RcloneConfigError`, `RcloneConfigFile`, `RcloneKeychain`, `RcloneConfigVault`, `FileChangeWatcher` | Config encryption state and backups, Keychain password through `/usr/bin/security`, `rclone config encryption set/remove`, file and folder watching |
| `LinkClassifier.swift` | `LinkKind`, `ClassifiedLink`, `LinkClassifier` | Input lines → engine |
| `DownloadSafety.swift` | `DownloadQuarantine`, `DownloadTrash` | Quarantine marking, contained Trash moves (`moveToTrash(_:engine:inside:trash:)`: the app passes its injectable `moveToTrash`) |
| `TransferRecords.swift` | `TransferRecord`, `TransferRecordStore` | Backward-compatible persistence (`transfers.json`) |
| `OAuthRegistrations.swift` | `OAuthService`, `OAuthClient`, `OAuthRegistrations` | Descarcator's own OAuth client IDs and secrets (single source `builtIn`), backend mapping, redirect URIs rclone sends |
| `Connections.swift` | `ConnectionKind`, `ConnectionProfile` (`SignIn`, `titles`, `parameterNames`), `ConnectionField`, `ConnectionDraft`, `ConnectionEdit`, `S3ProviderHints` | rclone backends, Cyberduck-style connection profiles (grouped Type menu, S3-compatible providers, GCS, Azure, B2, Swift, Files.com, iCloud Drive, Proton Drive), form validation, edit drafts and edited sections, anonymous FTP, S3/GCS suggestions and per-provider options |
| `Localization.swift` | `AppLanguage`, `StringTable`, `LKey` (generated) | Language resolution and tables |
| `ChildProcessGuard.swift` | `ChildProcessGuard` | Signal-safe child registry, crash handlers, orphan reaping |
| `SleepAssertion.swift` | `SleepAssertion` | IOPM idle-sleep assertion |
| `OpenSafety.swift` | `OpenSafety` | Deceptive characters, risky types |

### Target: `Descarcator` (`Sources/Descarcator/`)

| File | Primary Symbols | Responsibilities |
| :--- | :--- | :--- |
| `DescarcatorApp.swift` | `DescarcatorApp`, `AppDelegate`, `NotificationPresenter`, `AppCommands`, `TorrentPanels` | Scenes, open-file/URL handling, quit flow, menus |
| `AppModel.swift` | `AppModel`, `EngineState`, `SidebarItem`, `RemoteBrowserState`, `AppLinks`, `AppInfo`, `TransferRowActions`, `TransferListEmptyState`, `AppModel.StopKind`, `stopKind`, `rowActions(for:)`, `requestStop`, `requestRemoveFromList`, `clearableTransfers(in:)`, `clearList`, `transferListEmptyState` | Engines, refresh loop, records merge, actions, remote browser; row buttons, Stop (seeding → completed, active/queued → stopped, `detachFromEngine`, `moveDownloadedDataToTrash`), Clear, empty states |
| `AppModel+Editing.swift` | `EditingSession`, `EditorApps`, `AppModel.edit`, `startEditing`, `editedFileChanged`, `uploadEditingSession`, `requestEndEditing`, `endEditing`, `closeEditingSessions`, `recoverEditingLeftovers` | Editing sessions (item 28): private 0700 copies, file watching, one confirmation per session, conflict check, Trash for unsaved copies |
| `AppModel+Versions.swift` | `VersionsRequest`, `AppModel.backup(forItem:)`, `versions(for:)`, `restore`, `download(_:for:)` | Previous versions (item 47) |
| `AppModel+RemoteFiles.swift` | `MoveRequest`, `AppModel.beginRename`, `rename`, `performRename`, `retargetEditingSessions`, `requestMove`, `move`, `duplicate`, `downloadPromised`, `makeFile`, `quickLook`, `endQuickLook`, `quickLookClosed`, `copyAddress`, `copyRclonePath` | Rename, move, duplicate, drag-out downloads, new file, Quick Look cache, addresses (items 7, 43, 35, 42) |
| `AppModel+SameName.swift` | `SameNameChoice`, `SameNameRequest`, `AppModel.download(_:to:openWhenDone:)`, `download(_:as:openWhenDone:)`, `requestUpload`, `resolveSameName`, `openAfterDownload`, `DownloadPanels` | Same-name choice per transfer (item 39), Download To/As and Open after download (item 38) |
| `AppModel+Mounts.swift` | `FinderVolume`, `AppModel.mountNow`, `mountExited`, `refreshVolumes`, `pendingMountUploads`, `waitForMountUploads`, `requestUnmount`, `unmountWhenUploaded`, `unmount`, `unmountAllVolumesForQuit`, `recoverStaleMounts`, `reportStaleMounts`, `remountVolumes`, `showVolume` | Finder volumes (item 44) and remounting at launch (item 45) |
| `AppModel+Sandbox.swift` | `AppModel.sandboxSetup(for:)`, `mountSandboxSetup`, `privateItems`, `requiredWritableFolders`, `sandboxFolders(for:)`, `prepareFolderAccess`, `reconcileSandboxGrants`, `engineIsIdle`, `restartForSandbox`, `releaseWaitingTransfers`, `isSandboxProblem`, `presentSandboxFailures`, `runWithoutSandbox`, `setSandboxed`, `protectedUploads` | Engine sandbox (item 1): grants per engine, restart only when idle, waiting transfers, fallback alert, protected uploads |
| `AppModel+LoginItem.swift` | `LoginItemControl`, `MainAppLoginItem`, `AppModel.startsAtLogin`, `refreshLoginItemStatus`, `setStartAtLogin` | Start at login (item 45) through `SMAppService.mainApp` |
| `AppModel+Workspace.swift` | `AppModel.browserOpened`, `sidebarSelectionChanged`, `restoreWorkspace`, `recentConnections`, `openHistoryEntry`, `removeHistoryEntry`, `clearHistory` | Last connection at launch (item 41) and history (item 52); `AppModel.selectRemote(_:path:)` and `openRemote` open a folder |
| `RemoteDragOut.swift` | `RemoteDragOut`, `RemoteFilePromise` | Finder drag-out: a local mouse-down monitor on selected rows of the browser table (found by its column titles) starts an `NSFilePromiseProvider` drag |
| `RemoteSetup.swift` | `RemoteSetup` | Browser sign-in for OAuth services: rclone config steps (including `ConfigError` jumps), browser opening, cancel, timeout, root listing before a remote is kept, cleanup of half-made remotes |
| `AppSettings.swift` | `AppSettings`, `AppAppearance` | Preferences, engine settings, formatting |
| `StatusItems.swift` | `MenuBarContent`, `MenuBarLabel`, `DockProgress` | Menu bar and Dock |
| `Views/*.swift` | `ContentView` (`MainWindowLayout`: window minimum and column limits), `SidebarView` (connections with session markers, On This Network), `TransferListView`, `TransferRow`, `TransferRowButtons` / `RowIconButton` (model passed explicitly), `ClearListButton`, `TransferEmptyStateView`, `TransferDetailView`, `AddLinksSheet`, `RemoteBrowserView` (Disconnect, Sign In Again notice, Share Link, Edit, inline `RenameField`, Space for Quick Look), `EditingSessionRow`, `VolumeRow`, `HistoryRow`, `QuitUploadsView` / `QuitUploadsPanel`, `PreviousVersionsSheet`, `MoveToSheet`, `SameNameSheet`, `NewConnectionSheet` (new, edit, duplicate, upload defaults, OneDrive drives), `ShareLinkSheet`, `WelcomeView`, `SettingsView` (General: start at login; Volumes: `VolumeSettings`), `AboutView`, `LicenseViewerSheet` | UI |

## 2. Impact Map

| Change | Also update |
| :--- | :--- |
| New user-facing string | `Scripts/dev/strings_source.py` (all three languages) → run `generate_strings.py`; `LocalizationTests` |
| New engine option / RPC method | `domain_wiki.md` §3, `EngineModelTests` (fake transport), `LiveEngineTests` |
| Writes that replace a server file | Pass `IgnoreTimes` and `backup(forItem:)`; never let rclone overwrite through `movefile` (same-size targets on FTP delete the source); `RemoteFileLiveTests` |
| Test that moves or renames folders on `rclone serve ftp` | Start the server with `keepsFolderCache: true` and call `forgetFTPFolderCaches()` / `forgetFolderCache()` after writing to the served folder directly; `--dir-cache-time 0s` crashes rclone v1.75.2 during folder renames (reflexion episode 40) |
| Remote browser listing | Only the newest `reloadBrowser` result is applied (`browserListing`); tests inject listings through `AppModel.listFolder`; `olderBrowserListingsNeverReplaceNewerOnes` |
| New view inside a `Table` cell | Pass the model explicitly: `@Environment(AppModel.self)` is not available in table cells (crash) |
| New `TransferStatus` | `isActive`/`isDone`/`isFinished`, `TransferFilter.matches`, `titleKey`, `StatusBadge`, `TransferRow.progressBar`, `AppModel.merge`/`rebuildTransfers`, `rowActions`, `stoppedStatusRoundTripsAndIsFinished` |
| Transfer row or list layout | `WindowLayoutTests.transferRowButtonsStayInsideAtEveryWidth`, `sidebarFiltersChangeTheContentWhenClicked`; no vertical `fixedSize` text |
| Main window minimum, sidebar or Details column widths | `MainWindowLayout` only (`DescarcatorApp` and the tests read it); keep `widestColumnsRequirement <= minWidth` (SwiftUI counts the sidebar twice with Details open, reflexion episode 32); `WindowLayoutTests.inspectorNeverLoopsTheWindowLayout`, `columnLimitsLeaveRoomForTheContent` |
| `TransferRecord` fields | Defaults in `init(from:)`, `TransferRecordTests.decodesOldAndUnknownValues`, `skills/snapshot_audit_skill.md` |
| Engine version bump | `Vendor/<engine>/SOURCE.txt` via the build script, `THIRD_PARTY_NOTICES.md`, `LiveEngineTests` version expectations, README |
| Mount arguments or mount lifecycle | `MountModelTests`, `LiveMountTests`, `MountAppTests.swift`; never stat a mount point that may be dead (use `MountTable`); every process through `EngineProcess`/`OneShot` (`ChildProcessGuard`); tests mount with `browsable: false` and unmount in cleanup |
| New app setting | Default in `AppSettings.init`, `Key.all`, `resetAll` (keep `mountedVolumes` and the last connection) |
| Names never uploaded from volumes | Only `VolumeUploadFilter` (single source); `MountModelTests.uploadFilterBlocksMetadataAndLockNamesOnly`, `LiveMountTests.metadataNamesNeverReachTheServer`, the Settings › Volumes note in all three languages; never unlink held items |
| New bundled file | `Scripts/build_app.sh`, `Scripts/verify_bundle.sh`, `LicenseDocument` |
| New engine process, helper program or engine option that reads or writes files | Pass a `SandboxSetup` (never start an engine without deciding); add its folders to the service's `SandboxLaunch.prepare` call or to `AppModel.requiredWritableFolders`; helpers it runs go into `helpers:` (check with `log show --predicate 'eventMessage CONTAINS "deny("'`); `EngineSandboxLiveTests` with the real binary |
| New place where a transfer writes (download folder, Set Location, incomplete folder, log folder) | `sandboxFolders(for:)`/`requiredWritableFolders`; call `prepareFolderAccess` before handing the folder to the engine; a waiting transfer gets `TransferNote.waitingForFolderAccess`; `SandboxAppTests.swift` |
