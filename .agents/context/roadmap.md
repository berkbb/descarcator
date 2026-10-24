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
