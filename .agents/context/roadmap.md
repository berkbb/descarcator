# SOTA Roadmap & Project Enhancement Checklist

> **Memory Category:** TencentDB Context & SOTA Roadmap Asset
> **Single Canonical Roadmap:** the single source of truth for planned work. Shipped work goes to [`/CHANGELOG.md`](../../CHANGELOG.md) and is removed from this list.

**Status legend:** ⬜ Open · 🟡 Partially done.

---

## Work Order

Dependency groups in priority order, decided with the user on 2026-10-24. Inside a group, an arrow means the item on the left comes first. Item numbers are stable IDs; the sections below keep the topic order.

1. **Cloud accounts and the connection sheet (High):** 54 → 33 → 57 → 32 → 50 → 53; 55 and 56 alongside 54; 36.
2. **Editing files on servers (High):** 28 + 47 → 7 → 43, 42; 35 after 28; 38 with 39.
3. **Finder mount (High):** 44 → 45 → 41, 52; 46 after 11.
4. **Security (High):** 1 after 44.
5. **Distribution (High):** 10 and 12 → 11 → 9; 11 also unblocks 46 and 8.
6. **Torrent inspector and adding (Medium):** 4 → 13 → 23; 5 on its own.
7. **Torrent queue, seeding and network (Medium):** 16 → 18; 17, 15, 20, 22.
8. **Remote browser navigation and sync (Medium):** 29, 30, 40 → 31; 34, 37.
9. **Speed and network settings for every engine (Medium):** 14, 48, 49.
10. **Logs and statistics (Low):** 51 → 25.
11. **Transfer list and torrent files (Low):** 21 → 26; 19 + 27; 24.
12. **Independent (Low):** 6.

---

## Open

### Security

1. ⬜ **[High] Engine sandbox profiles:** run each engine under `sandbox-exec` with networking allowed, writes limited to its state folder and the download folders it was given, and personal folders (`~/.ssh`, Keychains, browser profiles) read-denied, like Copiator's rsync profile. rclone uploads need read access to user-chosen items, so its profile must be rebuilt (or the engine restarted) when new folders are used.
    - **Depends on:** 44 (the profile must allow `mount_nfs`, and `/usr/bin/security` for rclone's `--password-command`, which reads the Keychain-backed config password)

### Features

4. ⬜ **[Medium] Torrent file selection and priorities** before and during download (`files-wanted`, `priority-high/low`), and a peers/trackers tab in the inspector.
    - **Unblocks:** 13 and 23
5. ⬜ **[Medium] Create torrents** from files and folders (needs `transmission-create` or an in-app bencoder).
    - **Depends on:** adding `transmission-create` to `Scripts/build-transmission.sh`, with its license notices and the engine source archive
6. ⬜ **[Low] Shortcuts and Siri actions** ("Add Link", "Pause All", "Resume All") like the sibling apps, and a Finder service "Download with Descarcator" for selected `.torrent` files.
7. ⬜ **[Medium] Remote rename, move, duplicate and drag-out** in the remote browser (`operations/movefile`, `operations/copyfile`); download progress per folder item. Raised from Low on 2026-10-24: renaming files on hosting servers is a basic Cyberduck task for the user.
8. ⬜ **[Low] Browser integration** for `http(s)` links (a Safari extension that hands links to the app).
    - **Depends on:** 11 (a Safari extension needs a properly signed app)

### Engines & Distribution

9. ⬜ **[High] App and engine updates:** a GitHub release checker with Ed25519-signed `.dmg` files (as in Copiator) and an engine updater that runs the build scripts with verified checksums.
    - **Depends on:** 11, and releases the app can read without credentials (the repository is private, so a public repository or another release host is needed)
10. ⬜ **[High] Intel verification:** run the universal app and all three engines on an Intel Mac (the x86_64 slices are built and linked but untested).
11. ⬜ **[High] Developer ID signing and notarization** (`SIGN_IDENTITY` is supported by `build_app.sh`) and `Scripts/release.sh` to publish GitHub releases. Raised from Medium on 2026-10-24: it unblocks items 9, 46 and 8.
    - **Depends on:** 10 and 12, so the first signed release has been checked · **Unblocks:** 9, 46 and 8
12. ⬜ **[Medium] Hands-on check of the installed app:** Finder double-click on `.torrent`, a `magnet:` link from a browser, the menu bar window, Dock progress, notifications and the firewall prompt for the peer port (covered by tests and off-screen rendering only so far).

### Torrent Features (Transmission parity)

Features of the Transmission app that Descarcator lacks today (audited 2026-10-24 against the code and the user's Transmission screenshots; the app only sends session-wide `session-set` values and never `torrent-set`). Not planned: the web interface and remote control (redline 4 in `user_rejected_spec.md`) and running a script when a download finishes (`script-torrent-done-*`, arbitrary code execution).

13. ⬜ **[Medium] Per-torrent settings** in the inspector: download/upload limits, seeding ratio and idle limit, bandwidth priority and "honor global limits" (`torrent-set`: `downloadLimit(ed)`, `uploadLimit(ed)`, `seedRatioMode/Limit`, `seedIdleMode/Limit`, `bandwidthPriority`, `honorsSessionLimits`).
    - **Depends on:** 4 (the new inspector tabs)
14. ⬜ **[Medium] Alternative speed mode** ("turtle") with its own limits, a toolbar and menu bar toggle, and an optional schedule (`alt-speed-up/down`, `alt-speed-enabled`, `alt-speed-time-*`); it should also cap aria2 and rclone so the switch applies to every engine.
15. ⬜ **[Medium] Move a torrent's data** to another folder ("Set Location", `torrent-set-location` with `move: true`), with the same Trash and overwrite rules as removal.
16. ⬜ **[Medium] Seeding and queue controls:** stop seeding after N idle minutes (`idle-seeding-limit`, `idle-seeding-limit-enabled`), remove a torrent from the list when seeding finishes, a seeding queue (`seed-queue-enabled`, `seed-queue-size`) next to today's download queue, and let stalled transfers leave the queue after N minutes (`queue-stalled-enabled`, `queue-stalled-minutes`).
    - **Unblocks:** 18 (same queue settings)
17. ⬜ **[Medium] Peer port status and peer limits:** an open/closed indicator next to the peer port in Settings (`port-test`), a random port on every launch (`peer-port-random-on-start`), a µTP switch (`utp-enabled`) and global and per-torrent connection limits (`peer-limit-global`, `peer-limit-per-torrent`).
18. ⬜ **[Low] Queue order:** move transfers to the top, up, down or bottom (`queue-move-*` for torrents, `aria2.changePosition` for links), drag reordering in the list, and "Resume Now" to skip the queue (`torrent-start-now`).
    - **Depends on:** 16
19. ⬜ **[Low] Watch folder:** add `.torrent` files that appear in a chosen folder, implemented in the app (FSEvents → `torrent-add`) so quarantine, size limits and duplicate checks still apply; the daemon's own `watch-dir` stays off.
    - **Unblocks:** 27 (both handle `.torrent` files)
20. ⬜ **[Low] Peer blocklist** from a user-supplied URL (`blocklist-url`, `blocklist-enabled`, `blocklist-update`), downloaded over HTTPS only, with an optional weekly update.
21. ⬜ **[Low] Labels and groups:** tag transfers and filter the sidebar by tag (`labels` for torrents; stored in `TransferRecord` for aria2 and rclone), optionally with a download folder per group.
    - **Unblocks:** 26 (both change the transfer list and `TransferRecord`)
22. ⬜ **[Low] Separate folder for incomplete downloads** (`incomplete-dir`), today partial files stay next to the final name as `.part`; must never point at `~/Downloads` by default (reflexion episode 8).
23. ⬜ **[Low] Add-torrent window:** choose the destination folder, the files (item 4) and whether to start right away for each torrent; a global "start when added" default (`start-added-torrents`, always on today).
    - **Depends on:** 4 (file selection)
24. ⬜ **[Low] Finish actions:** verify local data after a download completes, and an optional sound when a download or seeding finishes.
25. ⬜ **[Low] Statistics and logs:** a statistics window with session and cumulative totals (`session-stats`) and a message log that shows the engines' output tails.
    - **Depends on:** 51 (shared log viewer)
26. ⬜ **[Low] List presentation:** sort transfers (name, progress, date added, speed, ratio, queue order), a compact row style and a piece and availability bar for torrents.
27. ⬜ **[Low] Torrent file handling:** save or share a torrent's `.torrent` file, and an option to move added `.torrent` files to the Trash (`trash-original-torrent-files`; never deleted, redline 6).

### Remote Browser Features (Cyberduck parity)

Features of Cyberduck that the remote browser lacks today (audited 2026-10-24 against the code and the user's Cyberduck screenshots; the app uses only `operations/list`, `copyfile`, `deletefile`, `mkdir`, `purge` and `sync/copy`). Not possible through rclone: changing permissions or owners, sending server commands or opening an SSH terminal, creating or expanding archives on the server, Cryptomator vaults and DRACOON. rclone's own `crypt` remotes already work.

28. ⬜ **[High] Edit with an external editor:** download to a private temporary folder, open with the chosen app, and upload on save after a one-time confirmation per editing session (never a silent overwrite, redline 7). Raised from Medium on 2026-10-24: editing files on hosting servers is a main Cyberduck use for the user.
    - **Depends on:** 47 (build them together) · **Unblocks:** 35 (temporary download helper)
29. ⬜ **[Medium] Search and filter in the current remote folder** and a "Show Hidden Files" toggle; the toolbar search box filters only the transfer list today.
30. ⬜ **[Medium] Info panel for remote items:** size, modification time, MIME type and checksums (`operations/stat` with hashes); permission and owner editing is not available through rclone, so show them read-only where the backend reports them.
31. ⬜ **[Medium] Folder sync and compare** between a local folder and a remote folder, in two modes. One-way: a dry-run comparison first, then a copy of what is missing or newer with `sync/copy`; never `sync/sync`. Two-way (decided with the user on 2026-10-24, like Mountain Duck's sync but for a chosen folder pair): rclone `bisync` over rc (`sync/bisync`), where nothing is ever deleted or overwritten for good — files deleted or replaced on either side move into dated backup folders with `--backup-dir1` (local; the app moves them to the Trash only when the user asks) and `--backup-dir2` (on the same remote, a server-side move), so redline 6 holds. Safeguards: the first run is a `--resync` baseline shown as a `--dry-run` first; `--check-access` marker files stop a sync against an empty or wrong path; `--max-delete` caps how much one run may remove; conflicts keep both versions (`--conflict-resolve none` with `--conflict-loser num` and a clear `--conflict-suffix`), matching Mountain Duck's "rename existing"; `--resilient` and `--recover` let an interrupted run continue; `--max-lock` clears a stale lock. Runs on demand ("Sync Now") or on an interval, each run shown in the transfer list with a summary of copied, backed-up and conflicting files.
    - **Depends on:** 40 (transfer filter) and 47 (previous versions on overwrite)
32. ⬜ **[Medium] More connection types** in the New Connection sheet, all supported by the bundled rclone v1.75.2: Google Cloud Storage, Azure Blob Storage, Backblaze B2, OpenStack Swift and Files.com, plus iCloud Drive and Proton Drive, which Cyberduck lacks, each as a `ConnectionProfile` in the grouped Type menu (Cyberduck's default profiles also include OpenStack Swift Keystone 2/3 and Rackspace US).
33. ⬜ **[Medium] Edit and duplicate saved connections** (⌘E in Cyberduck); today a connection can only be removed. Includes a start folder and anonymous FTP sign-in.
34. ⬜ **[Low] Back/forward history** in the remote browser (today only Up and the path bar), with ⌘[ and ⌘].
35. ⬜ **[Low] Quick Look preview** of remote files: size-limited download to a quarantined temporary cache, shown with `QLPreviewPanel`.
    - **Depends on:** 28
36. ⬜ **[Low] Share links** for backends that support them (`operations/publiclink`: S3 presigned URLs, Dropbox, Google Drive, OneDrive), copied to the clipboard with the expiry shown.
37. ⬜ **[Low] Multiple browser windows or tabs** so two remotes can be open side by side; today the app has a single main window.
38. ⬜ **[Low] "Download To…" and "Download As…":** choose the folder or the name for a single download, with an optional "open after download".
    - **Unblocks:** 39 (build them together)
39. ⬜ **[Low] Same-name choice per transfer:** rename (today's default), resume, skip, or overwrite after an explicit confirmation (never silent, redline 7).
40. ⬜ **[Low] Transfer filter:** skip files matching patterns such as `.DS_Store`, `._*` and `.git` in folder uploads and downloads (rclone filter options on the copy job).
41. ⬜ **[Low] Reopen the last connections at launch** ("save workspace").
    - **Depends on:** 45 (restoring state at launch)
42. ⬜ **[Low] Copy a remote item's address** (`sftp://…`, `https://…`) to the clipboard.
43. ⬜ **[Low] Create an empty file** on the server.
57. ⬜ **[Medium] Disconnect a remote connection** (Cyberduck parity, added with the user on 2026-10-24; matters most for FTP): a "Disconnect" toolbar button and menu item (⌘Y) while a remote is open in the browser. Disconnecting ends the browsing session for that remote: its browser state is cleared and rclone drops the cached backend so idle FTP, SFTP and SMB connections really close (the bundled rclone v1.75.2 has `fscache/clear` and `fscache/entries`; prefer dropping only that remote's entry without disturbing other remotes or running jobs, with lower `--ftp-idle-timeout` / `--sftp-idle-timeout` as a backstop). Running transfers for the remote are never cut silently: the user chooses whether they keep running or stop (no data loss either way). An optional "Ask before disconnecting" setting, as in Cyberduck and Mountain Duck, and the sidebar shows which remotes have an open session. Tested against a local FTP server started by the tests (`rclone serve ftp` on 127.0.0.1), counting the server-side connections before and after.

### Finder Mount (Mountain Duck parity)

Verified on 2026-10-24: the bundled rclone mounts a remote as a Finder volume with `rclone nfsmount` as a normal user, without sudo, macFUSE or a kernel extension, and its NFS server listens on `127.0.0.1` only; a test mount wrote, read and unmounted cleanly. rclone's NFS server has no per-user access control (unlike the engine RPC endpoints it has no secret), so other user accounts on the same Mac can reach a remote while it is mounted. Deleting in Finder deletes on the server immediately, after Finder's own confirmation. Two-way folder sync with backups of deleted and overwritten files is item 31.

44. ⬜ **[High] Mount connections in Finder:** mount and unmount each connection from the sidebar and the menu bar extra (`rclone nfsmount` with `--vfs-cache-mode full`), a chosen mount folder, a read-only option, and cache settings matching Mountain Duck (cache folder, evict files unopened for N days with `--vfs-cache-max-age`, size cap with `--vfs-cache-max-size`); notifications when a volume mounts, unmounts or fails to upload; quitting waits for pending uploads (`vfs/stats`) or asks, every mount process registers with `ChildProcessGuard` (invariant 8), and Settings warns about shared Macs.
    - **Unblocks:** 45, 46 and 1
45. ⬜ **[Medium] Start at login and remount:** a "Start at login" option (`SMAppService.mainApp`) and remounting the volumes that were mounted at quit; the app keeps running in the menu bar without a window, as it already does for seeding.
    - **Depends on:** 44 · **Unblocks:** 41 and 52
46. ⬜ **[Medium] Integrated mode with Apple File Provider** (like Mountain Duck's "Integrated" mode and the OneDrive app): online-only placeholders, "Always keep offline", cloud status badges in Finder, browsing indexed folders while offline, sync conflicts resolved by renaming, optional file locking. Needs a File Provider app extension, an App Group and Developer ID signing, so it is blocked by item 11.
    - **Depends on:** 11 and 44

### Connection & Diagnostics Settings (Cyberduck, Mountain Duck and Transmission parity)

Settings seen in the user's screenshots of the three apps (2026-10-24) that Descarcator has no equivalent for yet; every option named below exists in the bundled aria2 1.37.0 and rclone v1.75.2.

47. ⬜ **[High] Previous versions on overwrite:** when an upload replaces a remote file (items 28 and 39), keep the old copy with rclone's `--backup-dir` or a dated `--suffix` instead of losing it, and list and restore older versions where the backend keeps them (`--s3-versions`, `--s3-version-at`, `--b2-versions`). Matches Cyberduck's and Mountain Duck's "track versions" option. Raised from Medium on 2026-10-24: it is the safety net for item 28.
    - **Unblocks:** 28 and 31
48. ⬜ **[Medium] System proxy:** read the macOS proxy settings and apply them to every engine (aria2 `all-proxy`, rclone and transmission-daemon through the lowercase `https_proxy`/`http_proxy` environment variables, which both Go and libcurl honor), with an on/off switch; proxy passwords never go on a command line (invariant 4).
49. ⬜ **[Low] Timeouts and retries:** connection timeout, retry count and retry delay in Settings, applied to aria2 (`connect-timeout`, `timeout`, `max-tries`, `retry-wait`) and rclone (`--contimeout`, `--timeout`, `--retries`, `--retries-sleep`, `--low-level-retries`).
50. ⬜ **[Low] S3 and Google Cloud Storage defaults and providers:** default region or location, storage class, server-side encryption and ACL for new uploads (`--s3-storage-class`, `--s3-server-side-encryption`, `--s3-acl`, `--gcs-location`, `--gcs-storage-class`, `--gcs-object-acl`, `--gcs-bucket-acl`); the S3 provider presets themselves already exist as connection profiles.
    - **Depends on:** 32 (the New Connection sheet)
51. ⬜ **[Low] Debug log:** a Settings switch for verbose engine logging (aria2 `log-level`, transmission-daemon `message-level`, rclone `--log-level DEBUG` with `--log-file`) into the app's own log folder, with "Show in Finder"; off by default, size-limited, and scrubbed so secrets never reach a log (redline 5).
    - **Unblocks:** 25
52. ⬜ **[Low] Connection history:** a list of recently opened connections and folders in the sidebar and the menu bar extra, stored with the app's settings.
    - **Depends on:** 45
53. ⬜ **[Low] Bonjour discovery** of SFTP, SMB, WebDAV and FTP servers on the local network (`NWBrowser` for `_sftp-ssh._tcp`, `_smb._tcp`, `_webdav._tcp`, `_ftp._tcp`), offered as one-click connections; needs `NSLocalNetworkUsageDescription` and `NSBonjourServices` in `Info.plist`, translated 1:1 in `tr`, `en` and `ro`.

### Cloud Accounts (follow-ups to the in-app sign-in)

Found while testing the in-app sign-in with real Google Drive and OneDrive accounts on 2026-10-24. The bundled rclone stays the engine; these items remove the dependency on rclone's own OAuth app registrations and fix two confusing steps in the sign-in sheet.

54. 🟡 **[High] Descarcator's own OAuth app registrations for every browser sign-in service:** Google (Drive and Google Cloud Storage), Microsoft (one Entra app for OneDrive personal, OneDrive for Business and SharePoint), Dropbox, Box and pCloud, passed to rclone as each remote's `client_id`/`client_secret`, so the consent screens name Descarcator. Rule decided with the user on 2026-10-24: Descarcator never relies on rclone's shared registrations, and every OAuth service added later ships with Descarcator's own registration.
    - **Done (code side):** one source of truth (`OAuthRegistrations.builtIn` in `Sources/DescarcatorCore/OAuthRegistrations.swift`, every entry empty); a filled-in entry is passed to rclone, skips the shared-client question, hides the client ID fields behind "Use my own client ID (advanced)", and remotes on rclone's shared client get a one-click "Sign In Again" (cancel or a failed check restores the old section); the step-by-step checklist with the redirect URIs verified against rclone v1.75.2 is `docs/oauth-registrations.md`.
    - **Left for the user:** create the five registrations following `docs/oauth-registrations.md` and paste the IDs and secrets into `OAuthRegistrations.builtIn`; publish a public homepage and privacy policy (the repository is private); Google verification of the restricted Drive scope with the yearly security assessment (until then at most 100 test users and refresh tokens that expire after 7 days in "Testing"); Microsoft publisher verification through the Microsoft AI Cloud Partner Program (some work tenants still need admin consent); Dropbox production approval before 500 users. Then check each service by hand as the guide's last section says.
    - **Depends on:** a public homepage and privacy policy URL for the consent screens · **Unblocks:** 56
55. ⬜ **[Medium] OneDrive drive choice:** preselect the account's default drive ("OneDrive (personal)"), list named drives first, move unnamed drives that rclone shows only as raw IDs under "Other drives" with a short explanation, and show the free-text drive ID field only when "Other…" is chosen.
56. ⬜ **[Low] First-page help link in the New Connection sheet:** for sign-in services the bottom-left link on the first page reads "Using your own client ID" and opens rclone's documentation; it looks like the link of the client ID step, so users click it instead of "Sign In". Rename it to a help label (for example "About signing in to Google Drive") or show it only at the client ID steps, and explain the Google shared client retirement on the first page too.
    - **Depends on:** 54 (the text depends on whether Descarcator's own client is used)
