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
| **Prism Download Manager** | https://github.com/FortoGraphy/prism-download-manager.git | `prism-download-manager-main/` | `main` | `1.3.2` (`c44230e`, reviewed 2026-12-08) | Segmented downloads with up to 32 connections and crash-safe resume (`crates/prism-engine`, `crates/prism-core`), torrents (`crates/prism-torrent`), video and audio saving (`crates/prism-video`), browser extension and its native-messaging host (`extension/`, `crates/prism-native-host`), test server (`crates/prism-testserver`), `ARCHITECTURE.md`, `SECURITY.md` |

**License boundary.** Prism Download Manager is MIT (`LICENSE`, checked 2026-12-07). It is still read for behaviour
and ideas only. No code, text, icons or other assets are copied or translated into Descarcator, and its name appears
nowhere in the app.

## Review Ledger

The review position — the last upstream commit whose changes were checked for Descarcator — is stored per project in
[`upstream-ledger.json`](upstream-ledger.json). `--check` lists every commit after it, and
`./Scripts/sync_upstream.sh --mark-reviewed prism <sha>` moves it once a review is finished; the sha is the "Full tip" that
`--check` printed, and the script refuses a commit that does not follow the previous one or is not on the upstream
branch. The local copy's own position (what was last downloaded) is separate, so pulling never hides changes that were
not reviewed. After a review, `--clean` deletes the local copy; the next `--check` downloads it again as a partial
clone (`--filter=blob:none`: the complete commit history plus the current files, about 229 MB), so the list is always
exact. A missing or unreadable ledger stops the script.
Agents follow [`.agents/skills/upstream_sync_skill.md`](../.agents/skills/upstream_sync_skill.md) when asked to check.

### Pending (approved, not yet implemented)

_None._

### Review history

- **2026-12-07** — Tracking started with Pelican Down (`myominnoo/pelican-down`). Baseline set to `43965b7`
  (2026-12-06, release `1.4.3`, 64 commits on `main`).
- **2026-12-07** — Prism Download Manager added. Baseline set to `fb99f7c` (2026-12-04, release `1.3.1`, 116 commits
  on `main`). The code that already existed at the baseline has **not** been studied or compared with Descarcator
  yet.
- **2026-12-08** — Pelican Down removed from tracking at the developer's request. Nothing of it was studied or applied;
  its ledger entry, script entry and ignore rules are deleted.
- **2026-12-08** — Prism Download Manager reviewed up to `c44230e` (release `1.3.2`), including a first comparison of
  the baseline's features with Descarcator. Written again from behaviour, in Swift, with tests and `tr` / `en` / `ro`
  strings (roadmap items 513–518): extra trackers for every torrent, numbered link patterns, recent folders, shut down
  or quit when done, Resume Later, and a source page (Referer) for links. Not taken: custom headers and cookies
  (roadmap item 519), video and audio saving (it needs engines downloaded at first use, which invariant 2 does not
  allow today; left to the developer's decision), and the segmented engine itself (aria2 already does this).

## Developer Workflow

1. See what is new upstream since the last review, without changing any file:
   ```bash
   ./Scripts/sync_upstream.sh --check
   ```
   It lists every commit after the ledger's last reviewed commit (merges with their pull-request titles), the changed
   areas and a diff summary.
2. Update the local copy when the files themselves are needed, or to a tag or commit:
   ```bash
   ./Scripts/sync_upstream.sh --pull
   ./Scripts/sync_upstream.sh --pull prism v1.3.1
   ```
3. Write what was approved in Swift from the behaviour alone, with tests and `tr` / `en` / `ro` strings.
4. Record the review and free the disk space:
   ```bash
   ./Scripts/sync_upstream.sh --mark-reviewed prism <full tip from step 1>
   ./Scripts/sync_upstream.sh --clean
   ```
