# SOTA Roadmap & Project Enhancement Checklist

> **Memory Category:** TencentDB Context & SOTA Roadmap Asset
> **Single Canonical Roadmap:** the single source of truth for planned work. Shipped work goes to [`/CHANGELOG.md`](../../CHANGELOG.md) and is removed from this list.

**Status legend:** ⬜ Open · 🟡 Partially done.

---

## Work Order

Dependency groups in priority order, decided with the user on 2026-10-24. Inside a group, an arrow means the item on the left comes first. Item numbers are stable IDs; the sections below keep the topic order.

1. **Cloud accounts and the connection sheet (High):** 54 (code shipped; waiting for the user's registrations).
2. **Editing files on servers (High):** 47 (code shipped; hands-on check of S3 and B2 server versions left). Items 28, 7, 43, 42, 35, 38 and 39 shipped on 2026-10-25.
3. **Finder mount (High):** 46 after 11. Items 44, 45, 41 and 52 shipped on 2026-10-25.
4. **Security (High):** item 1 (engine sandbox profiles) shipped on 2026-10-25.
5. **Distribution:** cancelled on 2026-10-27 as a group: the user has no Intel Mac, so item 10 (Intel verification) was dropped (see `user_rejected_spec.md`). Item 11 (Developer ID signing and notarization) stays open below on its own, after 12; it still unblocks 9, 46 and 8.
6. **Torrent inspector and adding (Medium):** items 4, 13, 23 and 5 shipped on 2026-10-26.
7. **Torrent queue, seeding and network (Medium):** items 16, 18, 17, 15, 20 and 22 shipped on 2026-10-26.
8. **Remote browser navigation and sync (Medium):** 37 (assessed 2026-10-26 and deferred: it needs per-window browser state; design note in `domain_wiki.md` §6). Items 29, 30, 40, 31 and 34 shipped on 2026-10-26.
9. **Speed and network settings for every engine (Medium):** items 14, 48 and 49 shipped on 2026-10-26.
10. **Logs and statistics (Low):** items 51 and 25 shipped on 2026-10-27.
11. **Transfer list and torrent files (Low):** items 21, 26, 19, 27 and 24 shipped on 2026-10-27.
12. **Independent (Low):** item 6 shipped on 2026-10-27.
13. **Ideas from Arhivar and Copiator (Medium):** 69 → 70 → 71 → 72, one subagent each, verified and merged before the next starts (the user asked for all of them on 2026-10-27). Items 66, 67 and 68 shipped (66 and 67 on 2026-10-27, 68 on 2026-10-28); follow-up 73 (from 67) stays open for later.

---

## Open

### Features

8. ⬜ **[Low] Browser integration** for `http(s)` links (a Safari extension that hands links to the app).
    - **Depends on:** 11 (a Safari extension needs a properly signed app)

### Engines & Distribution

9. ⬜ **[High] App and engine updates:** a GitHub release checker with Ed25519-signed `.dmg` files (as in Copiator) and an engine updater that runs the build scripts with verified checksums.
    - **Depends on:** 11, and releases the app can read without credentials (the repository is private, so a public repository or another release host is needed)
11. ⬜ **[High] Developer ID signing and notarization** (`SIGN_IDENTITY` is supported by `build_app.sh`) and `Scripts/release.sh` to publish GitHub releases. Raised from Medium on 2026-10-24: it unblocks items 9, 46 and 8.
    - **Depends on:** 12, so the first signed release has been checked by hand (the Intel check, item 10, was cancelled on 2026-10-27; the x86_64 slices stay built but untested) · **Unblocks:** 9, 46 and 8
12. ⬜ **[Medium] Hands-on check of the installed app:** Finder double-click on `.torrent`, a `magnet:` link from a browser, the menu bar window, Dock progress, notifications and the firewall prompt for the peer port (covered by tests and off-screen rendering only so far); since 2026-10-27 also the App Log window and Console (subsystem `com.babadogantech.descarcator`), the hold-⌘Q HUD, ⌘Q with the add-torrent sheet open, and that the windows, the menu bar icon and the Dock icon disappear at once on quit, and the TORRENT and METALINK document icons in Finder after Settings › General › Make Default for Torrents, Metalinks and Magnets (toast, then a `.torrent`, `.metalink` and `.meta4` file and a magnet link open with Descarcator); since the sleep and power port also the status bar cup and its tooltip, the menu bar window line, the "stays awake" and "released" toasts, "Descarcator: transfers in progress" (and its "(display)" entry) in `pmset -g assertions` during a download and gone 30 s after it, and the battery and Low Power Mode warnings on a laptop (only injected snapshots so far; the agent's Mac is a desktop); since item 66 also Quick Look in the transfer list (Space and View › Quick Look on finished downloads, stepping through several with the arrow keys, Space closing the panel, Space pressed quickly many times in a row, Space typed into the search field, a moved file's toast) and dragging finished downloads to Finder, the Desktop and another app (one row and a selection, a copy on the same and on another disk, the copy's quarantine flag with `xattr -l`, a seeding torrent still seeding, reordering by drag, double-click and the row menu unchanged, a row dropped back onto the window not added again; only the drag writers, the copy-only source mask and synthesized key events were tested); since item 67 also waiting for the destination disk with a real USB stick or a disk image as the download folder (Finder's Eject during an aria2 download, a torrent and a server download: the rows say "Waiting for disk", the eject goes through on the first or second try, reconnecting continues all three; pulling the stick without ejecting; a full stick; one notification per wait and one on resume; relaunching with the stick out; Download to Another Folder…; the App Log entries) (only `hdiutil` images and a fake mount table were tested; Finder's `willUnmount` was simulated); since item 68 also the notification buttons: **Open** and **Show in Finder** on "Download finished" and **Retry** on "Transfer failed" as banners and as alerts (System Settings › Notifications › Descarcator), their titles in Turkish, English and Romanian, Open on a file (it opens in its app and Gatekeeper asks about the quarantined download), on a torrent folder and on a risky file such as a `.command` (not opened, toast with Show in Finder), Show in Finder selecting the item, Retry on a 404 link after the file was put on the server, a button after the file was moved or the transfer removed (toast, nothing opened), a button on a notification from before a relaunch (Descarcator launches and the click works after the engines start), the body click still selecting the transfer, and no buttons on upload, seeding, sync and disk-wait notifications (only the category objects, the click parsing and the model were tested; no real notification was posted) (the real bundle could not be launched from the agent's sandbox: it shares the user's support folder).

### Quitting and the app log (follow-ups found while building the App Log, hold ⌘Q and fast quit, 2026-10-27)

59. ⬜ **[Medium] A download that finishes in aria2 just before quitting is marked failed at the next launch:** aria2 never saves finished downloads in `aria2.session`, the record still says downloading (no refresh ran between the finish and the quit), and `merge` marks a non-done aria2 record that aria2 does not list as failed (`missingInEngine`) although the file is complete. Fix idea: at the next launch treat such a record as completed when its file exists at `totalBytes` with no `<name>.aria2` control file (quarantine and notification as on a normal finish), or read aria2's statuses once more in `prepareForTermination` before stopping it.
60. ⬜ **[Low] Quitting from the mouse while a sheet is open:** AppKit refuses `terminate:` while a sheet is attached (domain wiki, App log and quitting); keyboard ⌘Q now ends the sheets first, but the Quit menu item, the menu bar window's Quit, Dock › Quit, AppleScript and logout are still refused silently. Options: replace the app menu's Quit command (`CommandGroup(replacing: .appTermination)`) and the menu bar Quit with the same `requestQuit` path, and for Dock/AppleScript/logout an `NSApplication` subclass (`NSPrincipalClass`) whose `terminate:` ends sheets after the confirmation.
61. ⬜ **[Low] Reopening Descarcator while it is still stopping its engines shows nothing:** after a confirmed quit the windows and the Dock icon are hidden at once, but the process lives until the engines stop (about 1 s, up to 8 s with an unresponsive tracker); launching the app again in that window activates the stopping process. Option: on `applicationShouldHandleReopen`/`application(_:open:)` during that phase, remember the request and relaunch the bundle (`NSWorkspace.openApplication` with `createsNewApplicationInstance` after the reply) or show a short notice.
62. ⬜ **[Low] Transmission's `stats.json` is not written when its "stopped" announce outlasts 8 s:** the daemon writes `stats.json` only at the very end of `tr_sessionClose`, after the announces; the second SIGTERM after `announceWait` (like the old `session-close` + 8 s + SIGTERM) ends it before that, so that session's cumulative statistics are lost when a tracker does not answer. Option: send `session-stats` before quitting and keep the delta in `statistics.json`, or let the daemon finish in the background up to its own 16 s now that the interface is hidden (then 61 matters more).

### Layout tests (follow-up found while extending Make Default, 2026-10-27)

64. ⬜ **[Low] Settings layout tests draw an empty window:** `WindowLayoutHarness.fitsWidth` without a height puts a grouped `Form` (every Settings tab: `SpeedDisplayLayoutTests`, `NetworkLayoutTests`, `LogLayoutTests.runLogSettings` and others) into a window 0 pt tall, so only the width and the fitting height are checked and nothing is drawn (the snapshot is empty and SwiftUI exposes no accessibility children). Option: pass `height:` (as `DefaultAppLayoutTests` does) in those tests so their snapshots show the rows, then look at them in three languages.

### Flaky tests (follow-up found while building item 68, 2026-10-28)

74. ⬜ **[Low] `AppModelTests.plainConfigIsEncryptedOnlyAfterConsent` sometimes finds the config encrypted again after Remove Encryption:** in one of two full package runs, and once in twelve runs of the test alone, `applyRcloneEncryption(false)` returned nil (so `RcloneConfigVault.decrypt` had seen a plain file right after `rclone config encryption remove`), but the file was encrypted again when the test checked it (`AppModelTests.swift:621`). The base commit 23989dc passed 15 of 15 runs alone, which does not rule it out at that rate; nothing in item 68 touches the rclone configuration. Suspects: a process that still holds the config key writes the file after the decrypt (the stopping `rclone rcd`, or the new rcd started with `--password-command`), or the debounced `FileChangeWatcher` → `rcloneConfigChanged` from the Terminal `config create` step. Next step: log the file state and the rclone processes around `stopEngine(.rclone)`, `decrypt` and `startEngine(.rclone)` while looping the test, then decide whether it is a real way for a user's configuration to be encrypted again behind their back. The sorting test failed in three full package runs in a row because it read the list right after the `.torrent` add; since 2026-10-28 it checks the add result and waits for the torrent (green in the next two full runs). Also seen once each under full-suite load on 2026-10-28 and green 5 of 5 alone: `EngineStopTests.aProcessIgnoringTermIsKilledAfterTheGracePeriod` (elapsed above the 3 s bound) and `LiveEngineTests.aria2ErrorShapesOnAnEjectedAndAFullDisk` (an unforced `hdiutil detach` succeeded while aria2 was downloading at 200 KB/s, then `forcePause` said "cannot be paused now"; with `disk-cache=0` aria2 may briefly have no file open, so the "disk is busy" observation is timing-dependent; the app does not rely on it, Finder's `willUnmount` pauses first).

### Status bar (follow-up found while porting sleep and power, 2026-10-27)

65. ⬜ **[Low] The status bar truncates the speeds at the narrowest content width:** at 290 pt (860 pt window with Details and the sidebar at their widest) the download and upload speeds already shrink to an arrow and an ellipsis while the three engine names take the room, with or without the new sleep badge (`PowerLayoutTests` snapshots `*-statusbar-sleep-*-290.png`). Option: give the speeds `layoutPriority(1)` and show only the engine dots (names in `.help`) below a width, keeping the line limit and no `fixedSize`.

### Waiting for the destination disk (follow-up found while building item 67, 2026-10-27)

73. ⬜ **[Low] A waiting transfer whose disk comes back under another mount path:** when a disk named "USB" returns while another disk named "USB" is attached, macOS mounts it as `/Volumes/USB 1`; the transfer recognises its disk by UUID but keeps waiting at the old path (Download to Another Folder… is the way out today). Also only Finder's `willUnmount` pauses transfers before an eject; `diskutil eject` and other tools may meet "Resource busy" on the first try. Options: re-point the transfer (aria2 re-add, Transmission `torrent-set-location` `move: false` plus verify, rclone spec) when the same UUID is mounted elsewhere; register a DiskArbitration unmount-approval callback that pauses the disk's transfers and approves once their files are closed.

### Ideas from Arhivar and Copiator (compared with both apps' features on 2026-10-27)

69. ⬜ **[Low] SHA-256 check for plain links:** paste a checksum when adding a link; aria2 checks the finished file (`--checksum`) and the row shows it was verified. Metalink files already carry their own hashes.
    - **Depends on:** none open (68 shipped on 2026-10-28; one subagent at a time, in this order)
70. ⬜ **[Low] Hand finished archives to an archive app:** Open or Extract Here for finished archives, optionally extracting automatically when the download finishes. Arhivar is used when it is installed; otherwise the Mac's default app for that archive type (for example Archive Utility) opens it (decided with the user on 2026-10-27), and the menu names the app that will be used.
    - **Depends on:** 69 (one subagent at a time, in this order)
71. ⬜ **[Low] Download folder rules by file kind (a small version of Copiator's routines):** choose the download folder automatically by extension or file kind, such as videos to Movies and disk images to a folder of their own.
    - **Depends on:** 70 (one subagent at a time, in this order)
72. ⬜ **[Low] Transfer history:** keep a record of finished and removed transfers (when, size, duration, result) that can be searched and cleared.
    - **Depends on:** 71 (one subagent at a time, in this order)

### Torrent Features (Transmission parity)

Features of the Transmission app that Descarcator lacks today (audited 2026-10-24 against the code and the user's Transmission screenshots). File selection and priorities, the Files, Peers, Trackers and Options tabs (`torrent-set`), the add-torrent window and Create Torrent shipped on 2026-10-26 (items 4, 13, 23 and 5), and so did seeding and queue controls, queue order, peer port status and limits, Move Data To…, the peer blocklist and the folder for unfinished downloads (items 16, 18, 17, 15, 20 and 22; see the CHANGELOG). Labels and groups, sorting, compact rows and the piece bar, the watch folder, saving and sharing `.torrent` files with the Trash option, and verification and the finish sound shipped on 2026-10-27 (items 21, 26, 19, 27 and 24). No Transmission-parity item is open. Not planned: the web interface and remote control (redline 4 in `user_rejected_spec.md`) and running a script when a download finishes (`script-torrent-done-*`, arbitrary code execution).

### Remote Browser Features (Cyberduck parity)

Features of Cyberduck that the remote browser lacks today (audited 2026-10-24 against the code and the user's Cyberduck screenshots; editing, versions, rename, move, duplicate, drag-out, new file, copy address, Quick Look, Download To/As and the same-name choice shipped on 2026-10-25; search and hidden files, the info panel, the transfer filter, folder sync and Back/Forward shipped on 2026-10-26, items 29, 30, 40, 31 and 34). Not possible through rclone: changing permissions or owners, sending server commands or opening an SSH terminal, creating or expanding archives on the server, Cryptomator vaults and DRACOON. rclone's own `crypt` remotes already work.

37. ⬜ **[Low] Multiple browser windows or tabs** so two remotes can be open side by side; today the app has a single main window.
    - **Assessed 2026-10-26:** the browser state, the selection and every browser sheet and alert live once in `AppModel`; a clean version moves them into a per-window `BrowserSession` first (plan in `domain_wiki.md` §6).

### Finder Mount (Mountain Duck parity)

Finder volumes ("Mount in Finder", `rclone nfsmount`), start at login, remounting at launch, the last connection at launch and the connection history shipped on 2026-10-25 (items 44, 45, 41 and 52, see the CHANGELOG). rclone's NFS server has no per-user access control (unlike the engine RPC endpoints it has no secret), so other user accounts on the same Mac can reach a remote while it is mounted; Settings › Volumes says so. Finder stores extended attributes in AppleDouble `._` files and view settings in `.DS_Store` files on NFS volumes, and they are uploaded: rclone's `--noappledouble` only works for FUSE mounts. Two-way folder sync with backups of deleted and overwritten files shipped on 2026-10-26 (item 31).

46. ⬜ **[Medium] Integrated mode with Apple File Provider** (like Mountain Duck's "Integrated" mode and the OneDrive app): online-only placeholders, "Always keep offline", cloud status badges in Finder, browsing indexed folders while offline, sync conflicts resolved by renaming, optional file locking. Needs a File Provider app extension, an App Group and Developer ID signing, so it is blocked by item 11.
    - **Depends on:** 11 (44 shipped)

### Connection & Diagnostics Settings (Cyberduck, Mountain Duck and Transmission parity)

Settings seen in the user's screenshots of the three apps (2026-10-24) that Descarcator has no equivalent for yet; every option named below exists in the bundled aria2 1.37.0 and rclone v1.75.2. The system proxy and timeouts and retries shipped on 2026-10-26 (items 48 and 49), and so did the alternative speed mode (item 14); the verbose engine log shipped on 2026-10-27 (item 51), together with the statistics window and the message log (item 25).

47. 🟡 **[High] Previous versions on overwrite:** matches Cyberduck's and Mountain Duck's "track versions" option.
    - **Done:** every replacing write (confirmed uploads, editing sessions, rename onto a file, restore) moves the old file into `.descarcator-versions` next to it with rclone's version name (`BackupDir` + dated `Suffix` through `_config`); **Previous Versions…** lists and restores them, plus S3 and B2 server versions through `remote,versions=true:`; a Settings switch, off by default since 2026-10-25 (decided with the user): on web hosting the `.descarcator-versions` folder may be reachable from the web, where old PHP files stay runnable and other files downloadable. Keeping versions on the Mac instead of the server for file servers (FTP, SFTP, WebDAV, SMB) was considered and not needed for now.
    - **Left:** a hands-on check of server versions against a real versioned S3 bucket and B2 (the local `rclone serve s3` has no `ListObjectVersions`, so only the listing format is tested); browsing a folder as it was at a date (`version_at`) is not offered.

### Cloud Accounts (follow-ups to the in-app sign-in)

Found while testing the in-app sign-in with real Google Drive and OneDrive accounts on 2026-10-24. The bundled rclone stays the engine; these items remove the dependency on rclone's own OAuth app registrations and fix two confusing steps in the sign-in sheet.

54. 🟡 **[High] Descarcator's own OAuth app registrations for every browser sign-in service:** Google (Drive and Google Cloud Storage), Microsoft (one Entra app for OneDrive personal, OneDrive for Business and SharePoint), Dropbox, Box and pCloud, passed to rclone as each remote's `client_id`/`client_secret`, so the consent screens name Descarcator. Rule decided with the user on 2026-10-24: Descarcator never relies on rclone's shared registrations, and every OAuth service added later ships with Descarcator's own registration.
    - **Done (code side):** one source of truth (`OAuthRegistrations.builtIn` in `Sources/DescarcatorCore/OAuthRegistrations.swift`, every entry empty); a filled-in entry is passed to rclone, skips the shared-client question, hides the client ID fields behind "Use my own client ID (advanced)", and remotes on rclone's shared client get a one-click "Sign In Again" (cancel or a failed check restores the old section); the step-by-step checklist with the redirect URIs verified against rclone v1.75.2 is `docs/oauth-registrations.md`.
    - **Left for the user:** create the five registrations following `docs/oauth-registrations.md` and paste the IDs and secrets into `OAuthRegistrations.builtIn`; publish a public homepage and privacy policy (the repository is private); Google verification of the restricted Drive scope with the yearly security assessment (until then at most 100 test users and refresh tokens that expire after 7 days in "Testing"); Microsoft publisher verification through the Microsoft AI Cloud Partner Program (some work tenants still need admin consent); Dropbox production approval before 500 users. Then check each service by hand as the guide's last section says.
    - **Depends on:** a public homepage and privacy policy URL for the consent screens
