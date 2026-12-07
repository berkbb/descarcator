# Tracked Reference Code Base (Developer-Only)

Descarcator is written from scratch in Swift and SwiftUI around three unmodified engines (aria2, Transmission, rclone).
Besides those engines it follows one outside project as a **study reference**: what it adds or fixes is reviewed, and
what is useful for Descarcator is written again from the observable behaviour. End-user builds contain none of its
files.

The local copy lives in a git-ignored folder. `Scripts/sync_upstream.sh` downloads it on demand and `--clean` deletes
it after each review; the ledger below is the record, so the folder does not need to be kept.

## Tracked Upstream

| Project | Repository URL | Local Clone | Default Branch | Last Inspected Version | Focus Areas |
| :--- | :--- | :--- | :--- | :--- | :--- |
| **Pelican Down** (Parallel Download Manager) | https://github.com/myominnoo/pelican-down.git | `pelican-down-main/` | `main` | `1.4.3` (`43965b7`, 2026-12-06), baseline only | Parallel parts, resume and queues (`src/engine.rs`, `src/net.rs`), link grabber (`src/grabber.rs`), browser add-on and its local server (`browser-addon/`, `src/server.rs`, `MECHANICS.md`), video saving (`src/video.rs`), program defaults (`mechanics.json`), update check (`src/update.rs`) |

**License boundary.** The repository has no license file and its `Cargo.toml` names no license (checked 2026-12-07), so
its code is all rights reserved. It is read for behaviour and ideas only: no code, text, icons or other assets are
copied or translated into Descarcator, and its name appears nowhere in the app.

## Review Ledger

The review position — the last upstream commit whose changes were checked for Descarcator — is stored in
[`upstream-ledger.json`](upstream-ledger.json). `--check` lists every commit after it, and
`./Scripts/sync_upstream.sh --mark-reviewed <sha>` moves it once a review is finished; the sha is the "Full tip" that
`--check` printed, and the script refuses a commit that does not follow the previous one or is not on the upstream
branch. The local copy's own position (what was last downloaded) is separate, so pulling never hides changes that were
not reviewed. After a review, `--clean` deletes the local copy; the next `--check` downloads it again as a partial
clone (`--filter=blob:none`: the complete commit history plus the current files, about 44 MB), so the list is always
exact. A missing or unreadable ledger stops the script.
Agents follow [`.agents/skills/upstream_sync_skill.md`](../.agents/skills/upstream_sync_skill.md) when asked to check.

### Pending (approved, not yet implemented)

_None._

### Review history

- **2026-12-07** — Tracking started. Baseline set to `43965b7` (2026-12-06, release `1.4.3`, 64 commits on `main`), so
  `--check` lists what comes after it. The code that already existed at the baseline has **not** been studied or
  compared with Descarcator yet.

## Developer Workflow

1. See what is new upstream since the last review, without changing any file:
   ```bash
   ./Scripts/sync_upstream.sh --check
   ```
   It lists every commit after the ledger's last reviewed commit (merges with their pull-request titles), the changed
   areas and a diff summary.
2. Update the local copy when the files themselves are needed, optionally at a tag or commit:
   ```bash
   ./Scripts/sync_upstream.sh --pull
   ./Scripts/sync_upstream.sh --pull v1.4.3
   ```
3. Write what was approved in Swift from the behaviour alone, with tests and `tr` / `en` / `ro` strings.
4. Record the review and free the disk space:
   ```bash
   ./Scripts/sync_upstream.sh --mark-reviewed <full tip from step 1>
   ./Scripts/sync_upstream.sh --clean
   ```
