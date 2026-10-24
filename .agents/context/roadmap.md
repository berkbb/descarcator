# SOTA Roadmap & Project Enhancement Checklist

> **Memory Category:** TencentDB Context & SOTA Roadmap Asset
> **Single Canonical Roadmap:** the single source of truth for planned work. Shipped work goes to [`/CHANGELOG.md`](../../CHANGELOG.md) and is removed from this list.

**Status legend:** ⬜ Open · 🟡 Partially done.

---

## Open

### Security

1. ⬜ **[High] Engine sandbox profiles:** run each engine under `sandbox-exec` with networking allowed, writes limited to its state folder and the download folders it was given, and personal folders (`~/.ssh`, Keychains, browser profiles) read-denied, like Copiator's rsync profile. rclone uploads need read access to user-chosen items, so its profile must be rebuilt (or the engine restarted) when new folders are used.
2. ⬜ **[Medium] Keychain-backed rclone secrets:** store new connection passwords in the Keychain and use rclone's `--password-command` or config encryption instead of obscured values in `rclone.conf`.

### Features

3. ⬜ **[Medium] In-app browser sign-in for OAuth services** (Google Drive, Dropbox, OneDrive, Box, pCloud) through rclone's non-interactive config state machine; today they are added with `rclone config` in Terminal.
4. ⬜ **[Medium] Torrent file selection and priorities** before and during download (`files-wanted`, `priority-high/low`), and a peers/trackers tab in the inspector.
5. ⬜ **[Medium] Create torrents** from files and folders (needs `transmission-create` or an in-app bencoder).
6. ⬜ **[Low] Shortcuts and Siri actions** ("Add Link", "Pause All", "Resume All") like the sibling apps, and a Finder service "Download with Descarcator" for selected `.torrent` files.
7. ⬜ **[Low] Remote rename, move and drag-out** in the remote browser; download progress per folder item.
8. ⬜ **[Low] Browser integration** for `http(s)` links (a Safari extension that hands links to the app).

### Engines & Distribution

9. ⬜ **[High] App and engine updates:** a GitHub release checker with Ed25519-signed `.dmg` files (as in Copiator) and an engine updater that runs the build scripts with verified checksums.
10. ⬜ **[High] Intel verification:** run the universal app and all three engines on an Intel Mac (the x86_64 slices are built and linked but untested).
11. ⬜ **[Medium] Developer ID signing and notarization** (`SIGN_IDENTITY` is supported by `build_app.sh`) and `Scripts/release.sh` to publish GitHub releases.
12. ⬜ **[Medium] Hands-on check of the installed app:** Finder double-click on `.torrent`, a `magnet:` link from a browser, the menu bar window, Dock progress, notifications and the firewall prompt for the peer port (covered by tests and off-screen rendering only so far).

### Torrent Features (Transmission parity)

Features of the Transmission app that Descarcator lacks today (audited 2026-10-24; the app only sends session-wide `session-set` values and never `torrent-set`). The Transmission web interface and remote control stay out of scope (redline 4 in `user_rejected_spec.md`).

13. ⬜ **[Medium] Per-torrent settings** in the inspector: download/upload limits, seeding ratio and idle limit, bandwidth priority and "honor global limits" (`torrent-set`: `downloadLimit(ed)`, `uploadLimit(ed)`, `seedRatioMode/Limit`, `seedIdleMode/Limit`, `bandwidthPriority`, `honorsSessionLimits`).
14. ⬜ **[Medium] Alternative speed mode** ("turtle") with its own limits, a toolbar and menu bar toggle, and an optional schedule (`alt-speed-up/down`, `alt-speed-enabled`, `alt-speed-time-*`); it should also cap aria2 and rclone so the switch applies to every engine.
15. ⬜ **[Medium] Move a torrent's data** to another folder ("Set Location", `torrent-set-location` with `move: true`), with the same Trash and overwrite rules as removal.
16. ⬜ **[Low] Queue order:** move transfers to the top, up, down or bottom (`queue-move-*` for torrents, `aria2.changePosition` for links) and drag reordering in the list.
17. ⬜ **[Low] Watch folder:** add `.torrent` files that appear in a chosen folder, implemented in the app (FSEvents → `torrent-add`) so quarantine, size limits and duplicate checks still apply; the daemon's own `watch-dir` stays off.
18. ⬜ **[Low] Peer blocklist** from a user-supplied URL (`blocklist-url`, `blocklist-enabled`, `blocklist-update`), downloaded over HTTPS only.
19. ⬜ **[Low] Labels and groups:** tag transfers and filter the sidebar by tag (`labels` for torrents; stored in `TransferRecord` for aria2 and rclone).
20. ⬜ **[Low] Separate folder for incomplete downloads** (`incomplete-dir`), today partial files stay next to the final name as `.part`; must never point at `~/Downloads` by default (reflexion episode 8).

### Remote Browser Features (Cyberduck parity)

Features of Cyberduck that the remote browser lacks today (audited 2026-10-24; the app uses only `operations/list`, `copyfile`, `deletefile`, `mkdir`, `purge` and `sync/copy`).

21. ⬜ **[Medium] Search and filter in the current remote folder** and a "Show Hidden Files" toggle; the toolbar search box filters only the transfer list today.
22. ⬜ **[Medium] Info panel for remote items:** size, modification time, MIME type and checksums (`operations/stat` with hashes); permission and owner editing is not available through rclone, so show them read-only where the backend reports them.
23. ⬜ **[Medium] Edit with an external editor:** download to a private temporary folder, open with the chosen app, and upload on save after a one-time confirmation per editing session (never a silent overwrite, redline 7).
24. ⬜ **[Medium] Folder sync and compare** between a local folder and a remote folder: a dry-run comparison first, then a one-way copy with `sync/copy`; never `sync/sync` or `bisync`, which delete (redline 6).
25. ⬜ **[Low] Back/forward history** in the remote browser (today only Up and the path bar), with ⌘[ and ⌘].
26. ⬜ **[Low] Quick Look preview** of remote files: size-limited download to a quarantined temporary cache, shown with `QLPreviewPanel`.
27. ⬜ **[Low] Share links** for backends that support them (`operations/publiclink`: S3 presigned URLs, Dropbox, Google Drive, OneDrive), copied to the clipboard with the expiry shown.
28. ⬜ **[Low] Multiple browser windows or tabs** so two remotes can be open side by side; today the app has a single main window.
