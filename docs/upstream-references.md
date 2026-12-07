# Tracked Reference Code Bases (Developer-Only)

Descarcator is written from scratch in Swift and SwiftUI around three unmodified engines (aria2, Transmission, rclone).
Besides those engines it follows two outside projects as **study references**: what they add or fix is reviewed, and
what is useful for Descarcator is written again from the observable behaviour. End-user builds contain none of their
files.

The local copies live in git-ignored folders. `Scripts/sync_upstream.sh` downloads them on demand and `--clean` deletes
them after each review; the ledger below is the record, so the folders do not need to be kept.

## Tracked Upstreams

| Project | Repository URL | Local Clone | Default Branch | Last Inspected Version | Focus Areas |
| :--- | :--- | :--- | :--- | :--- | :--- |
| **Pelican Down** (Parallel Download Manager) | https://github.com/myominnoo/pelican-down.git | `pelican-down-main/` | `main` | `1.4.3` (`43965b7`, 2026-12-06), baseline only | Parallel parts, resume and queues (`src/engine.rs`, `src/net.rs`), link grabber (`src/grabber.rs`), browser add-on and its local server (`browser-addon/`, `src/server.rs`, `MECHANICS.md`), video saving (`src/video.rs`), program defaults (`mechanics.json`), update check (`src/update.rs`) |
| **Prism Download Manager** | https://github.com/FortoGraphy/prism-download-manager.git | `prism-download-manager-main/` | `main` | `1.3.1` (`fb99f7c`, 2026-12-04), baseline only | Segmented downloads with up to 32 connections and crash-safe resume (`crates/prism-engine`, `crates/prism-core`), torrents (`crates/prism-torrent`), video and audio saving (`crates/prism-video`), browser extension and its native-messaging host (`extension/`, `crates/prism-native-host`), test server (`crates/prism-testserver`), `ARCHITECTURE.md`, `SECURITY.md` |

**License boundary.** Pelican Down has no license file and its `Cargo.toml` names no license (checked 2026-12-07), so
its code is all rights reserved. Prism Download Manager is MIT (`LICENSE`, checked 2026-12-07). One rule covers both:
they are read for behaviour and ideas only. No code, text, icons or other assets are copied or translated into
Descarcator, and their names appear nowhere in the app.

## Review Ledger

The review position — the last upstream commit whose changes were checked for Descarcator — is stored per project in
[`upstream-ledger.json`](upstream-ledger.json). `--check` lists every commit after it, and
`./Scripts/sync_upstream.sh --mark-reviewed <pelicandown|prism> <sha>` moves it once a review is finished; the sha is the "Full tip" that
`--check` printed, and the script refuses a commit that does not follow the previous one or is not on the upstream
branch. The local copies' own position (what was last downloaded) is separate, so pulling never hides changes that were
not reviewed. After a review, `--clean` deletes the local copies; the next `--check` downloads them again as partial
clones (`--filter=blob:none`: the complete commit history plus the current files, about 44 MB for Pelican Down and
229 MB for Prism), so the list is always exact. A missing or unreadable ledger stops the script.
Agents follow [`.agents/skills/upstream_sync_skill.md`](../.agents/skills/upstream_sync_skill.md) when asked to check.

### Pending (approved, not yet implemented)

_None._

### Review history

- **2026-12-07** — Tracking started. Baseline set to `43965b7` (2026-12-06, release `1.4.3`, 64 commits on `main`), so
  `--check` lists what comes after it. The code that already existed at the baseline has **not** been studied or
  compared with Descarcator yet.
- **2026-12-07** — Prism Download Manager added. Baseline set to `fb99f7c` (2026-12-04, release `1.3.1`, 116 commits
  on `main`). The code that already existed at the baseline has **not** been studied or compared with Descarcator
  yet.

## Developer Workflow

1. See what is new upstream since the last review, without changing any file:
   ```bash
   ./Scripts/sync_upstream.sh --check            # both
   ./Scripts/sync_upstream.sh --check prism      # or pelicandown
   ```
   It lists every commit after the ledger's last reviewed commit (merges with their pull-request titles), the changed
   areas and a diff summary.
2. Update the local copies when the files themselves are needed, or one project at a tag or commit:
   ```bash
   ./Scripts/sync_upstream.sh --pull
   ./Scripts/sync_upstream.sh --pull pelicandown v1.4.3
   ```
3. Write what was approved in Swift from the behaviour alone, with tests and `tr` / `en` / `ro` strings.
4. Record the review and free the disk space:
   ```bash
   ./Scripts/sync_upstream.sh --mark-reviewed <pelicandown|prism> <full tip from step 1>
   ./Scripts/sync_upstream.sh --clean
   ```
