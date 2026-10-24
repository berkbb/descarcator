# Code-Graph Wiki — Indexed Symbols & Impact Map

> **Memory Category:** TencentDB Code-Graph Memory Asset
> **Scope:** Module boundaries, key types, call hierarchy, and cross-file modification impact map.

---

## 1. Module & File Index

### Target: `DescarcatorCore` (`Sources/DescarcatorCore/`)

| File | Primary Symbols | Responsibilities |
| :--- | :--- | :--- |
| `Transfer.swift` | `EngineKind`, `TransferID`, `TransferStatus`, `TransferDirection`, `TransferFile`, `Transfer`, `TransferNote`, `TransferFilter`, `TransferMath`, `Int64.saturatingAdding` | Engine-independent model, filters, ETA, combined progress |
| `RPCTransport.swift` | `JSONValue`, `HTTPResponse`, `RPCTransport`, `RPCError`, `LoopbackTransport`, `BasicAuth` | Flexible JSON, loopback-only HTTP |
| `EngineProcess.swift` | `EngineProcess`, `EngineError`, `LoopbackPort`, `Secret`, `PrivateFiles` | Long-running engine processes, output tail, graceful stop, free ports, secrets, 0600 files |
| `EngineLaunch.swift` | `EngineLaunch.start` | Port → process → readiness loop with retries |
| `EngineLocator.swift` | `EngineInfo`, `EngineLocator` (`bundledURL`, `locate`, `probe`, `parseVersion`), `OneShot` | Finding bundled/custom engines, version probes |
| `Aria2.swift` | `Aria2Client`, `Aria2Mapper`, `Aria2Configuration`, `Aria2Service` | aria2 JSON-RPC, status mapping, conf file, lifecycle |
| `Transmission.swift` | `TransmissionClient`, `TransmissionMapper`, `TransmissionConfiguration`, `TransmissionService` | Transmission RPC with session handshake, mapping, settings.json, lifecycle |
| `Rclone.swift` | `RemoteEntry`, `RemoteConnection`, `RemotePath`, `RcloneConfigStep`, `DriveChoices`, `RcloneClient`, `RcloneSpec`, `UniqueName`, `RcloneConfigLocation`, `RcloneService` | rclone rc API, step-by-step config (`beginRemoteSetup`, `beginReauthorization`, `continueRemoteSetup`, `oauthURL`, `stopOAuth`), sections (`section`, `replaceRemote`, `saveRemote`, `unset`, `obscure`, `dropCachedBackend`), OneDrive drive choices, remote listing, transfer specs, free names, config location, lifecycle (`--password-command`) |
| `ShareLinks.swift` | `ShareLinkExpiry`, `RemoteShareLink`, `RcloneClient.features`, `RcloneClient.publicLink` | `operations/fsinfo` features, `operations/publiclink`, expiry read from signed links |
| `Bonjour.swift` | `BonjourServiceType`, `NearbyServer`, `ResolvedServer`, `BonjourResolver`, `BonjourBrowser` | Local network discovery (`NWBrowser`), `DNSServiceResolve`, prefilled connection drafts |
| `RcloneConfig.swift` | `RcloneConfigState`, `RcloneConfigError`, `RcloneConfigFile`, `RcloneKeychain`, `RcloneConfigVault`, `FileChangeWatcher` | Config encryption state and backups, Keychain password through `/usr/bin/security`, `rclone config encryption set/remove`, file and folder watching |
| `LinkClassifier.swift` | `LinkKind`, `ClassifiedLink`, `LinkClassifier` | Input lines → engine |
| `DownloadSafety.swift` | `DownloadQuarantine`, `DownloadTrash` | Quarantine marking, contained Trash moves |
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
| `AppModel.swift` | `AppModel`, `EngineState`, `SidebarItem`, `RemoteBrowserState`, `AppLinks`, `AppInfo` | Engines, refresh loop, records merge, actions, remote browser |
| `RemoteSetup.swift` | `RemoteSetup` | Browser sign-in for OAuth services: rclone config steps (including `ConfigError` jumps), browser opening, cancel, timeout, root listing before a remote is kept, cleanup of half-made remotes |
| `AppSettings.swift` | `AppSettings`, `AppAppearance` | Preferences, engine settings, formatting |
| `StatusItems.swift` | `MenuBarContent`, `MenuBarLabel`, `DockProgress` | Menu bar and Dock |
| `Views/*.swift` | `ContentView`, `SidebarView` (connections with session markers, On This Network), `TransferListView`, `TransferRow`, `TransferDetailView`, `AddLinksSheet`, `RemoteBrowserView` (Disconnect, Sign In Again notice, Share Link), `NewConnectionSheet` (new, edit, duplicate, upload defaults, OneDrive drives), `ShareLinkSheet`, `WelcomeView`, `SettingsView`, `AboutView`, `LicenseViewerSheet` | UI |

## 2. Impact Map

| Change | Also update |
| :--- | :--- |
| New user-facing string | `Scripts/dev/strings_source.py` (all three languages) → run `generate_strings.py`; `LocalizationTests` |
| New engine option / RPC method | `domain_wiki.md` §3, `EngineModelTests` (fake transport), `LiveEngineTests` |
| `TransferRecord` fields | Defaults in `init(from:)`, `TransferRecordTests.decodesOldAndUnknownValues`, `skills/snapshot_audit_skill.md` |
| Engine version bump | `Vendor/<engine>/SOURCE.txt` via the build script, `THIRD_PARTY_NOTICES.md`, `LiveEngineTests` version expectations, README |
| New bundled file | `Scripts/build_app.sh`, `Scripts/verify_bundle.sh`, `LicenseDocument` |
