# Development

## Architecture

```
Descarcator.app/Contents/MacOS/
├── Descarcator             SwiftUI app (AppModel, AppSettings, views)
├── aria2c                  HTTP/HTTPS/FTP/Metalink   ← JSON-RPC  127.0.0.1:<random>  token:<random>
├── transmission-daemon     BitTorrent                ← RPC       127.0.0.1:<random>  Basic auth + session id
└── rclone                  remote storage (rcd)      ← rc API    127.0.0.1:<random>  Basic auth
```

- `DescarcatorCore` holds everything that does not need AppKit: engine processes (`EngineProcess`, `EngineLaunch`, `EngineLocator`), one client, mapper and service per engine, the common `Transfer` model, `LinkClassifier`, `TransferRecordStore`, `DownloadQuarantine`, `DownloadTrash`, `ConnectionDraft` and the localization tables.
- `Descarcator` (`@MainActor` by default) owns one `AppModel`: it starts the three engines in parallel at launch, polls them (1 s while transfers are active, 3 s otherwise, one refresh at a time), merges engine states with `transfers.json`, applies completion handling and drives the views.
- Engine state lives in `~/Library/Application Support/Descarcator/` (`aria2/` session and conf, `transmission/` config dir, `rclone/` cache, `transfers.json`, `running-processes.json`), all owner-only.
- rclone uses the user's rclone configuration (`~/.config/rclone/rclone.conf` by default, or the file chosen in Settings). It is encrypted with rclone's config encryption; the password lives in the login Keychain (service `com.babadogantech.descarcator.rclone-config`, account = the configuration path) and is written and read only by `/usr/bin/security` (`RcloneKeychain`: written through `security -i` standard input as hex, read by rclone with `--password-command`). `RcloneConfigVault` runs `rclone config encryption set/remove` while `rcd` is stopped and backs up a plain file first. `FileChangeWatcher` watches the file and its folder, so external edits reload the remote list.
- Descarcator's own OAuth client IDs and secrets have one source, `OAuthRegistrations.builtIn` (`Sources/DescarcatorCore/OAuthRegistrations.swift`); empty entries keep rclone's shared client or the user's own. How to create them: `docs/oauth-registrations.md`.
- OAuth services are added by `RemoteSetup`: `config/create` (`nonInteractive`) and `config/update` (`continue`, `state`, `result`); the `config_is_local` step is answered "true" with `config_auth_no_browser`, the app opens `config/oauthstatus`'s loopback address and stops a pending sign-in with `config/oauthstop` (rclone itself never times out). A step with no question but a state is continued from that state; a finished remote's root is listed once before it is kept, and an unfinished one is deleted.

See `.agents/context/domain_wiki.md` for the RPC contracts and `.agents/AGENTS.md` for the invariants.

## Localization

All strings live in `Scripts/dev/strings_source.py` as (key, Turkish, English, Romanian). After editing it run:

```bash
/opt/homebrew/opt/python@3/libexec/bin/python3 -I Scripts/dev/generate_strings.py
```

This rewrites the three `Localizable.strings` and `InfoPlist.strings` files and the `LKey` enum. `swift test` fails on missing, extra or untranslated keys, mismatched format specifiers and literal text in views.

## Tests

| Suite | What it covers |
| :--- | :--- |
| `EngineModelTests` | aria2/Transmission/rclone mapping, configuration safety, session handshake, bandwidth format, names, paths, connections, link routing, records, quarantine, Trash containment |
| `LiveEngineTests` | the real bundled engines: aria2 download + renaming + quarantine, Transmission seeding/stop/start/remove, rclone remotes/list/copy both ways/delete, S3 providers and every profile's options against `config/providers` |
| `RcloneConfigTests` | OneDrive drive choices (named, unnamed, preselected), config state detection, private backups, `--password-command` and shell quoting, no secret in `rcd` arguments, config step parsing and rc requests, file watching, and a live round trip with a temporary keychain (encrypt, `rcd`, Terminal lines, external change, decrypt) |
| `AppModelTests` | `AppModel` with all three engines: link download and persistence across relaunch, torrent lifecycle, remote browser (download, no overwrite, upload, folders, delete, pause/resume), pause and immediate resume of an rclone download without losing its partial file, engine failure and restart, encryption only after consent (backup, Terminal, file watching, decrypt), browser sign-in against a local fake OAuth provider (success, cancel, timeout, duplicate name), and against an offline `rcd` (shared Google client question, OneDrive drive query failure, cancel after sign-in, failed root listing); the OAuth redirect URIs rclone sends for every service, a new remote with Descarcator's client (no shared-client question), and Sign In Again (switch to Descarcator's client, cancel and failed check restore the old section, retry); editing, renaming (moved transfers, refused while one runs), duplicating and anonymous sign-in against local `rclone serve ftp` servers; S3 and GCS upload defaults written, read back and suggested per provider; nearby servers opening a prefilled sheet (resolver injected); share links against a local `rclone serve s3` (offered only where `PublicLink` is supported, presigned expiry, clipboard, download); the new connection types written offline (and iCloud Drive and Proton Drive setups that leave nothing behind when the server is unreachable); Disconnect closing only that server's FTP connections (counted with `lsof` on the server process), with confirmation, Keep Running and Pause and Disconnect; working with files on a local FTP server (`RemoteFileAppTests.swift`): editing sessions (0700 quarantined copy, atomic saves, one confirmation, same-size uploads, conflict, stop, Trash and recovery at the next launch), previous versions on FTP and S3, rename/move/duplicate, drag-out promises, folder progress, new files, addresses, Quick Look cache, Download To/As with Open after download, and every same-name choice for downloads and uploads |
| `RemoteVersionTests`, `RemoteEditingTests`, `RemoteAddressTests` | version names and backup folders (`_config` values), version dates parsed from real-shaped `operations/list` output, transfer specs with `IgnoreTimes`/`IgnoreExisting`/backups and old records, free and copy names, SHA-256 digests, server change detection, addresses without secrets |
| `RemoteFileLiveTests` | against a local `rclone serve ftp`: rclone skips a same-size upload unless `IgnoreTimes` is set, replacing keeps the previous version, versions are listed and restored, moves and copies refuse existing names (a same-size target would have deleted the source), folders move on the server, empty files, size-limited downloads |
| `ConnectionEditTests` | edit drafts read from a config section without secrets, edited sections (unknown keys kept, empty secrets unchanged, typed secrets sent separately, fixed values swapped), anonymous FTP, copy names |
| `BonjourTests` | Bonjour service types and their profiles, drafts filled from a resolved host and port (WebDAV TXT path), sanitized free connection names, `NSBonjourServices` and the localized `NSLocalNetworkUsageDescription` |
| `ShareLinkTests` | expiry read from S3, Azure and B2 links; which backends get an expiry |
| `OAuthRegistrationTests` | the single source of OAuth registrations, parameters passed to rclone (Descarcator's client, the user's own, none), which client a remote uses, profile recognition from a config section, the registration guide's redirect URIs |
| `CrashHandlerTests` | `ChildProcessGuard`'s crash handlers in a child process (exit tests): `abort()`, a `brk` trap, a bad memory access, SIGTERM and an exception during AppKit layout each end the process within seconds with the expected signal, and a registered child gets SIGTERM |
| `WindowLayoutTests` | the real main window (toolbar bridged, remote browser on a Drive connection with the shared-client notice or the Sign In Again notice, editing sessions in the sidebar, an inline rename field) and the sign-in sheet at the client ID step and in Sign In Again mode, laid out at seven widths in three languages in an offscreen window, each case in a child process so an AppKit layout exception fails one test; the Previous Versions, Move To and same-name sheets also at 560, 640 and 760 point screens; the browser's AppKit table must be found for drag-out |
| `ViewRenderTests` | every screen in three languages (light and dark); `DESCARCATOR_SNAPSHOT_DIR` writes PNGs |
| `LocalizationTests`, `HardcodedTextGuardTests` | 1:1 trilingual tables, Info.plist names, no literal text, labelled icon buttons, SPDX headers |

No test leaves the Mac: HTTP is served by a local `rclone serve http`, torrents are trackerless with DHT/PEX/LPD off, OAuth sign-in runs against a local fake provider (`FakeOAuthProvider`, via rclone's `auth_url`/`token_url`), and Keychain tests use throwaway keychains that are never added to the search list. Real Google and Microsoft accounts are not exercised; steps after sign-in run against a separate `rclone rcd` whose `HTTPS_PROXY` is a closed loopback port, so every Google or Microsoft request fails at once without leaving the Mac. Every app test ends with `defer { await fixture.cleanUp() }`, which stops the engines and helper processes even when the test fails part-way.

## Stabilization Notes (1.0.0)

- aria2 runs with `continue=false`: with it on, aria2 would append to an unrelated same-named file.
- `AppModel.refresh()` is single-flight; rclone starts are marked before they are awaited, so a transfer cannot be started twice.
- rclone runs with `--local-no-clone`, bandwidth limits use `UP:DOWN` with byte suffixes, and pausing waits until the stopped job has finished; a transfer whose old job is still stopping is not restarted (`stoppingRcloneTransfers`), because rclone's partial name `<name>.<crc32>.partial` is the same for both jobs.
- Transmission's default partial-file folder (`~/Downloads`) is disabled; partial files stay in the chosen folder as `.part`.
