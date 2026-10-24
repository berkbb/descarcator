# Domain Wiki — Descarcator Knowledge Asset

> **Memory Category:** TencentDB LLM-Wiki Knowledge Asset
> **Scope:** Domain workflows, the three engine RPC contracts, security boundaries, transfer lifecycle and macOS integration.

---

## 1. System Overview

**Descarcator** is a universal macOS download manager (`arm64` + `x86_64`, macOS 26+) split into two SwiftPM targets:
- **`DescarcatorCore`**: engine processes (`EngineProcess`, `EngineLaunch`, `EngineLocator`), RPC clients and services (`Aria2*`, `Transmission*`, `Rclone*`), the common `Transfer` model, link classification, records, quarantine and Trash safety, connections, localization tables, `ChildProcessGuard`, `SleepAssertion`, `OpenSafety`.
- **`Descarcator`**: `@MainActor` SwiftUI app (`AppModel`, `AppSettings`, views, menu bar, Dock).

## 2. Link Routing (`LinkClassifier`)

| Input | Kind | Engine |
| :--- | :--- | :--- |
| `magnet:?xt=urn:btih:…` / `urn:btmh:` | `.magnet` | Transmission (`torrent-add filename`) |
| bare 40-hex or 32-base32 info hash | `.magnet` (wrapped) | Transmission |
| `http(s)://…/*.torrent` | `.torrentURL` | Transmission (the daemon fetches it) |
| local `*.torrent` path or `file://` | `.torrentFile` | Transmission (`metainfo`, ≤ 16 MiB) |
| local `*.metalink` / `*.meta4` | `.metalinkFile` | aria2 (`addMetalink`) |
| `http`, `https`, `ftp` (Metalink URLs included) | `.web` | aria2 (`addUri`) |
| anything else (`sftp://` included) | `.unsupported` | — (SFTP servers are opened as connections) |

## 3. Engine Contracts

### aria2 (`Aria2Client`, `Aria2Configuration`)
- Launched as `aria2c --conf-path=<state>/aria2.conf`; the 0600 conf carries `enable-rpc`, `rpc-listen-port`, `rpc-listen-all=false`, `rpc-secret`, `dir`, `continue=false`, `allow-overwrite=false`, `auto-file-renaming=true`, `follow-torrent=false`, `follow-metalink=true`, DHT/LPD/PEX off, `save-session` (+ `input-file` when it exists), `stop-with-process=<app pid>`.
- Status via one `system.multicall` (`tellActive`, `tellWaiting 0..1000`, `tellStopped 0..1000`). Numbers are strings. Status `active/waiting/paused/error/complete/removed`; items with `followedBy` are Metalink parents and are hidden.
- Pause = `forcePause`, resume = `unpause`, remove = `forceRemove` + `removeDownloadResult`; failed or missing downloads are retried by re-adding the source URL in the same folder (the `.aria2` control file resumes the data).
- Finished downloads are not in the aria2 session; `transfers.json` keeps them.
- Verified on 1.37.0: `--continue=true` appends to an unrelated same-named file → keep it off; with it off a second download of the same URL is saved as `name.1.ext`.

### Transmission (`TransmissionClient`, `TransmissionConfiguration`)
- Launched as `transmission-daemon --foreground --config-dir <state>/transmission --log-level=error`; the app rewrites `settings.json` before each launch (RPC on 127.0.0.1 with a new password, whitelist on, `incomplete-dir-enabled=false` so partial files never land in `~/Downloads` by default, scripts off) and keeps the daemon's other keys.
- Legacy kebab-case methods (rpc-version 19 on 4.1.4 also speaks JSON-RPC 2.0): `session-get/set`, `torrent-get/add/start/stop/verify/reannounce/remove`, `session-close`. A 409 carries the new `X-Transmission-Session-Id`.
- Status codes 0 stopped, 1–2 checking, 3 download queue, 4 downloading, 5–6 seeding; `error` 1–2 tracker warning/error (transfer continues), 3 local error (failed). Torrents are identified by `hashString`.
- Session speed limits are KB/s; settings.json uses `ratio-limit(-enabled)` and numeric `encryption`, `session-set` uses `seedRatioLimit(ed)` and `"tolerated"|"preferred"|"required"`.
- With authentication on, Transmission does not enforce the host whitelist; the password protects against DNS rebinding.

### rclone (`RcloneClient`, `RcloneService`, `RcloneSpec`)
- Launched as `rclone rcd --rc-addr 127.0.0.1:<port> --config <file> --rc-job-expire-duration 24h --log-level NOTICE --cache-dir <state>/cache --local-no-clone [--password-command <cmd>]` with `RCLONE_RC_USER/PASS` in the environment. The config file is rclone's default (`~/.config/rclone/rclone.conf`, legacy `~/.rclone.conf`, `RCLONE_CONFIG`, `XDG_CONFIG_HOME`) or the one chosen in Settings. `rcd` re-reads it when its modification time or size changes (`configfile.Storage._check`, calling the password command again), and `FileChangeWatcher` reloads the remote list, so remotes added with `rclone config` in Terminal appear immediately; the list also reloads when the app becomes active.
- **Config encryption (`RcloneConfig.swift`):** the password lives in the login Keychain (service `com.babadogantech.descarcator.rclone-config`, account = config path, label "Descarcator (rclone)"), written with `security -i` from standard input as hex (`-X`) and read with `/usr/bin/security find-generic-password -s … -a … -w`, which is the `--password-command` (CSV-style space-separated list: items with spaces or quotes are quoted, inner quotes doubled). Items created by `security` trust `security`, so rclone and Terminal read them without a prompt and app updates do not invalidate access. `security -w` prints non-printable-ASCII passwords as hex, so typed passwords must be printable ASCII (`RcloneKeychain.isUsablePassword`). `RcloneConfigVault` runs `rclone config encryption set` (with no current password rclone calls the command once with `RCLONE_PASSWORD_CHANGE=1`) or `remove` while `rcd` is stopped. Policy (`AppModel.prepareRcloneConfig`, setting `rcloneEncryptConfig`: nil = not asked): missing/empty config → encrypted silently (rclone creates the folder); plain config with remotes → offered once, encrypted after consent with a 0600 copy in `Application Support/Descarcator/rclone/config-backups/` that is never deleted; encrypted config without a Keychain password → rclone is not started (`RcloneConfigError.passwordMissing`), Settings stores the password.
- `config/dump` (only names and types are read), `config/create` with `opt.obscure=true, nonInteractive=true`, `config/delete`, `operations/list|mkdir|deletefile|purge`, `operations/copyfile` and `sync/copy` with `_async`, `job/status`, `core/stats group=job/<id>`, `job/stop`, `core/bwlimit rate=UP:DOWN` (numbers need the `B` suffix; bare numbers are KiB/s), `core/quit`.
- **Connection profiles (`ConnectionProfile`):** the New Connection Type menu lists profiles, not backends: a profile is a backend plus fixed rclone values (`provider`, `vendor`, `explicit_tls`), defaults and required fields, like Cyberduck's `.cyberduckprofile`. Sections follow Cyberduck's default menu (file transfer; Amazon S3 with an S3-compatible submenu; cloud drives). The S3 submenu has one profile per `provider` value of the bundled rclone (51 plus "Other"; a live test compares the lists); endpoint and region suggestions come from `config/providers` (≈1 MB, read once per sheet; example `Provider` fields are comma lists, empty values and `other-v2-signature` are skipped). Endpoints may omit the scheme. Nextcloud/ownCloud send `vendor` and `url = https://<server>/remote.php/dav/files/<user>/` unless the address already contains `/remote.php/`. SharePoint uses the OneDrive backend and preselects `url` at the `config_type` question.
- **Browser sign-in (`RemoteSetup`):** `config/create` with `nonInteractive` returns rclone's `ConfigOut` (`State`, `Option` with `Name`, `Help`, `Type`, `DefaultStr`, `Examples`, `Exclusive`, `Required`, `IsPassword`; `Error`); every answer goes back with `config/update` and `opt.continue=true, state, result`; `Option: null` with `State: ""` means done (`Error` may still carry a note); `Option: null` with a non-empty `State` is rclone's `ConfigError` ("show `Error`, then go to `State`", e.g. OneDrive's failed drive query → `driveid`) and must be continued with `result: ""` like `rclone config` does — treating it as done keeps a remote without `drive_id`. rclone writes the remote (token included) before OneDrive's drive type and drive are chosen, so `RemoteSetup` deletes an unfinished remote on Cancel or failure and lists a finished remote's root once before keeping it. The section is written at `config/create`, which overwrites a same-named remote, so the name is checked against a fresh `config/dump` first. `config_is_local` is answered `true` with the ephemeral parameter `config_auth_no_browser=true`: rclone binds `127.0.0.1:53682`, and the `config/update` call blocks until the browser returns a code (or forever); the app reads the address from `config/oauthstatus` (accepted only as `http://127.0.0.1…`), opens it with `NSWorkspace`, and ends the wait with `config/oauthstop` on Cancel or after `RemoteSetup.defaultSignInTimeout` (600 s), then deletes the half-made remote. Known questions are localized: `config_shared_client_id` (rclone's shared Google client is being retired), `client_id`, `client_secret`, `config_change_team_drive`, `config_team_drive`, OneDrive `config_type` (onedrive, sharepoint, url, search, driveid, siteid, path), `config_driveid`, `config_drive_ok`, `config_site_url`, `config_sharepoint_url`, `config_search_term`, `config_site`, `config_driveid_fixed`, `config_siteid`, `config_refresh_token`; others show rclone's own text. Some Microsoft 365 tenants require admin consent for rclone's app; rclone's shared Google Drive client ID is being retired and will stop working (rclone v1.75.2 asks `config_shared_client_id`, default No, when no `client_id` is given) — both are solved with the user's own client ID (`client_id`, `client_secret` fields; for Google a Desktop app OAuth client from Google Cloud Console). Drive remotes without `client_id` or a service account are flagged by `RemoteConnection.usesSharedGoogleClient`.
- Every rc call, synchronous ones included, consumes a job id.
- rclone transfers are app-managed records (`RcloneSpec`); jobs die with the engine, so interrupted transfers become paused (`TransferNote.interrupted`). Pausing stops the job and waits until it has finished (up to 30 s); resuming starts a new job (the unfinished file starts over), but not while the old job is still stopping (`stoppingRcloneTransfers`, counted per transfer). The partial name is stable (`<name>.<crc32(remote+source fingerprint)>.partial`), and a cancelled copy removes it in `removeFailedPartialCopy` before the job reports finished.
- For local→local copies (alias remotes in tests) rclone does not apply the download half of `core/bwlimit`; tests throttle both directions.
- `--local-no-clone`: without it, local→local copies are APFS clones that ignore bandwidth limits and a restarted copy can collide with the partial clone of a stopped one (`errno -1`).

## 4. Transfer Lifecycle

`queued → fetchingMetadata/checking → downloading|uploading → seeding (torrents) → completed`, with `paused` and `failed` from any active state. On the first transition to done: `finishedAt`, quarantine (downloads seen incomplete), one notification. Failed transitions notify once.

## 5. macOS Integration

- Finder: `.torrent` and `.metalink` document types (`LSHandlerRank Alternate`), `magnet:` URL scheme; Settings › General can make Descarcator the default via `NSWorkspace.setDefaultApplication`.
- Menu bar extra (speeds, active transfers, pause/resume all); the app keeps running (and seeding) without a window while it is shown. Dock badge = active transfers, Dock bar = combined progress.
- Notifications only inside the real bundle (`Bundle.main.bundleIdentifier == AppInfo.bundleIdentifier`).
