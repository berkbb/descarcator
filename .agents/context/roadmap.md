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
8. **Remote browser navigation and sync (Medium):** items 29, 30, 40, 31 and 34 shipped on 2026-10-26, and 37 (multiple browser windows, `domain_wiki.md` §6) on 2026-10-30. Open follow-ups from 37, for later: 158 and 161 (159 and 160 shipped on 2026-10-31); their hands-on checks are in item 12.
9. **Speed and network settings for every engine (Medium):** items 14, 48 and 49 shipped on 2026-10-26.
10. **Logs and statistics (Low):** items 51 and 25 shipped on 2026-10-27.
11. **Transfer list and torrent files (Low):** items 21, 26, 19, 27 and 24 shipped on 2026-10-27.
12. **Independent (Low):** item 6 shipped on 2026-10-27.
13. **Ideas from Arhivar and Copiator (Medium):** all shipped (the user asked for all of them on 2026-10-27): items 66 and 67 on 2026-10-27, 68, 69 and 70 on 2026-10-28, 71 and 72 on 2026-10-29. Open follow-ups from this group, for later: 73 (from 67; its first half, following a disk that comes back under another mount path, shipped on 2026-10-31 with follow-up 330), 76 and 77 (from 70), 78 (from 71) and 79 (from 72); their hands-on checks are in item 12. Two more ideas found when comparing again on 2026-10-29 were added as 80 (eject when done) and 81 (ready-made exclude lists), and three more from a closer look as 82 (FAT32 and exFAT destinations; shipped on 2026-10-31, follow-ups 200 to 203), 83 (free space in the add sheets) and 84 (export and import settings), not yet scheduled.
14. **Bugs found by comparing with Arhivar and Copiator (High):** 85 to 88 shipped on 2026-10-29, and 96 (refresh Finder services at launch) with item 8 the same day; 89 (Quick Look with one AppKit panel instead of SwiftUI's `.quickLookPreview`) on 2026-10-30, with its follow-ups 154 and 155; 90 to 92 (hard links to private files, protected subfolders, special files in Create Torrent) on 2026-10-31, with their follow-ups 360 and 361; 93 to 95 later. Follow-ups from 85 to 88: 137 (from 87) shipped on 2026-10-31, with its follow-up 270; 136 (from 86) shipped on 2026-10-30, with its follow-ups 148 to 150 (all shipped on 2026-10-31); their hands-on checks are in item 12. The feature ideas 97 to 135 from the same comparison are open and not yet scheduled.
15. **Next, decided with the user on 2026-10-29 (Medium):** 123, 8 and 135 shipped on 2026-10-29 (8 for the Services menu and Chrome and Edge, with 96; its Safari extension stays open as item 8, after 11; 135 the robustness test tooling); 37 (multiple browser windows) shipped on 2026-10-30 (group 8). Open follow-ups from 123, for later: 139 (138 shipped on 2026-10-31); from 8: 141 and 142 (140 shipped on 2026-10-30; its follow-up 147 on 2026-10-31, and 147's follow-up 250 the same day); from 135: 143 and 144; their hands-on checks are in item 12.

---

## Open

### Features

### Engines & Distribution

9. ⬜ **[High] App and engine updates:** a GitHub release checker with Ed25519-signed `.dmg` files (as in Copiator) and an engine updater that runs the build scripts with verified checksums. Ask once at first launch before any update request (as Arhivar and Copiator do with `askUpdateConsent`, deferred until no sheet or alert is showing; changing the setting counts as an answer). Since the 2026-11-05 comparison: only ever open this repository's release pages (https on github.com, no user, password or other port, resolved path under `/<repo>/releases/`; a bad download address falls back to the release page; drafts and pre-releases ignored, a 404 means no releases; Arhivar `AppUpdate.isReleaseURL`), an update banner on the welcome screen and the menu bar window, Curatare's `release.sh` checks (main branch, clean tree equal to origin, new tag, CHANGELOG section, `--dry-run`, `--draft`), and engine updates written only to `~/Library/Application Support/Descarcator/engine` (never into the bundle, which breaks signing), where `EngineLocator` must look and the newest copy wins, readable and runnable by every engine's sandbox but never writable (Arhivar 7fcd3ec). Curatare ships its checker ad-hoc signed, so this item need not wait for item 11.
    - **Depends on:** a public repository, which the user will open; the user will start this item, so do not propose or ask about it

### Finishing at quit (follow-ups found while fixing item 59, 2026-10-30)

152. ⬜ **[Low] Notifications and opens during a real quit are not verified:** item 59's last aria2 read posts "Download finished" (and runs Open after download and Extract archives) while quitting; `postNotification` hands the request to `UNUserNotificationCenter` asynchronously and the process exits once the engines have stopped (0.1–1 s later for an idle quit). Only the `notificationSink` and `openDownloaded` seams were tested. Check it hands-on (item 12); if a notification is lost, await `add`'s completion handler (bounded) in `finishBeforeQuit`.
380. ⬜ **[Low] A sync run settled at quit leaves out the server's backup count:** since item 180 a one-way upload or two-way run that finished since the last refresh is settled at quit without listing `.descarcator-sync-backups` on the server (up to 120 s), so its summary (`SyncSummary.remoteBackupsListed == false`) counts only the Mac's backups and the row, the pair's status line and the "Synced" notification show that smaller number without saying so. Options: count the server's backups at the next launch for such a summary, or say "server backups not counted" (a new string in all three languages).

### FAT32 and exFAT destinations (follow-ups found while building item 82, 2026-10-31)

420. ⬜ **[Low] Map folder sync names to portable look-alikes on FAT and exFAT:** measured for item 203 on an exFAT image: rclone's local `encoding` round-trips cleanly in a new folder (one-way and two-way stable, edits in both directions), but in a folder that already holds plain non-portable names it creates second copies (`a：b.txt` next to `a:b.txt`) with hash errors, and a user's own `x：y.txt` would be renamed on the server. Turn it on only when the local folder is proven to hold neither plain non-portable names nor fullwidth look-alikes, checked before every run, with a new two-way baseline when switched on. Until then names stay as they are (fine on the Mac, unreadable on Windows).
    - **Depends on:** none open
421. ⬜ **[Low] Partial handling of files over 4 GiB on FAT32:** since item 202 a multi-file aria2 Metalink with one file over the limit is stopped as a whole (not just that file), and a torrent stopped because nothing selected fits can only be re-added from its link.
    - **Depends on:** none open

### FAT32 and exFAT names (follow-ups found while fixing items 200 and 201, 2026-10-31)

390. ⬜ **[Low] Names inside a downloaded server folder on FAT and exFAT:** item 200 renames the paths inside a torrent only; a server folder download still writes inner names such as `a:b*c.txt` as-is (private-use characters on the disk). rclone's local `encoding` on the destination does not give the app's portable names (measured with v1.75.2 on exFAT: fullwidth look-alikes `：？＊＜＞｜＂＼`, a trailing space as `␠`, the trailing dot kept before it), and renaming after the copy is not allowed. Copy such folders file by file with portable destination names (`operations/copyfile` per file after a listing, free names per folder, deepest names decided before any write).
    - **Depends on:** none open
391. ⬜ **[Low] `Content-Disposition` names that a HEAD request does not reveal:** item 201 sends a HEAD before adding a link to a FAT or exFAT folder; a server that refuses HEAD (405, 501), answers it without the header, or names the file only in the GET response (or after a redirect) still gets the server's name from aria2. Option: a `Range: bytes=0-0` GET when HEAD fails or has no name (aria2 itself cannot rename a download before it writes data).
    - **Depends on:** none open

### Layout tests (follow-up found while extending Make Default, 2026-10-27)

64. ⬜ **[Low] Settings layout tests draw an empty window:** `WindowLayoutHarness.fitsWidth` without a height puts a grouped `Form` (every Settings tab: `SpeedDisplayLayoutTests`, `NetworkLayoutTests`, `LogLayoutTests.runLogSettings` and others) into a window 0 pt tall, so only the width and the fitting height are checked and nothing is drawn (the snapshot is empty and SwiftUI exposes no accessibility children). Option: pass `height:` (as `DefaultAppLayoutTests` does) in those tests so their snapshots show the rows, then look at them in three languages.

### Flaky tests (follow-up found while building item 68, 2026-10-28)


### Failed downloads in aria2's session (follow-up found while building item 75, 2026-10-31)

320. ⬜ **[Low] A failure the app had not read before a crash still runs again at the next launch:** item 75 removes failed aria2 results once their record is saved as failed and filters the session by the GIDs of failed records, but aria2's session marks nothing as failed (measured), so when Descarcator is killed in the second between aria2's failure and the next refresh the record still says downloading or checking and the next launch runs the download again (one more request; for a checksum mismatch a new download over the mismatching file the user was never told about, checked again). Not measured whether aria2's own exit through `stop-with-process` writes the entry or only its 15 s save does. Options: accept it (the record was unfinished, so continuing it matches every other unfinished download), or at launch keep a record with an expected checksum whose full-size file has an all-zero `.aria2` control file out of the session and check it like item 59.
    - **Depends on:** none open

### Waiting for the destination disk (follow-up found while building item 67, 2026-10-27)

73. ⬜ **[Low] Pause a disk's transfers before any eject, not only Finder's:** only Finder's `willUnmount` pauses transfers before an eject; `diskutil eject`, `hdiutil detach` and other tools may meet "Resource busy" on the first try while aria2 or Transmission still holds a file open. Option: register a DiskArbitration unmount-approval callback that pauses the disk's transfers (as `volumeWillUnmount` does) and approves once their files are closed (bounded wait; dissent with a clear reason otherwise). The first half of this item (a waiting transfer whose disk comes back under another mount path follows it) shipped on 2026-10-31.

### Waiting for the destination disk (follow-ups found while fixing the first half of item 73, 2026-10-31)

400. ⬜ **[Low] Say "disk not connected" for a finished item on a missing disk:** since item 330, Show in Finder, Open, Quick Look, drag-out, the archive actions and Transfer History's Show in Finder find a finished download on its disk by UUID, also under another mount path; when the disk is not connected anywhere they show the generic "was moved or deleted" toast (`toastItemMissing`). Say the disk's name and that it is not connected instead (new string in tr/en/ro).
    - **Depends on:** none open

### Folder sync and its disk (follow-ups found while building item 99, 2026-10-31)

410. ⬜ **[Low] `.partial` files left on the server side by a forced disk detach:** item 370 leaves rclone's local `<name>.<8 hex>.partial` leftovers out of Compare and runs and offers to move them to the Trash; whether a two-way run interrupted by a forced detach also leaves partial files on the server (and whether the next Compare plans to download them) is not measured or handled.
    - **Depends on:** none open
211. ⬜ **[Low] Run when this disk is connected and a disk attached while Descarcator was closed:** the first look after launch only records whether the disk is there, so a disk attached while the app was closed (or between two refreshes without a mount notification) starts nothing until it is connected again. Option: store the last seen presence and the disk's last mount time per pair and run once at launch when the disk was mounted after the pair's last run.
    - **Depends on:** none open

### Keyboard shortcuts (follow-ups found while building item 121, 2026-10-31)

240. ⬜ **[Low] Align the default shortcuts with Arhivar (decision for the user):** item 121 kept every default as it was. The exact differences: **⌘Y** is Quick Look in Arhivar (its Quick Look setting offers Space and ⌘Y, Space only or ⌘Y only; Space and ⌘Y by default) but **Disconnect** here (as in Cyberduck), and Descarcator's Quick Look is Space only and fixed; **⌥⌘L** opens Arhivar's log window (Window › Show Log, the counterpart of Descarcator's App Log) but the **Message Log** (the engines' output) here, where the **App Log** is ⌥⇧⌘L; Arhivar's Show in Finder is ⇧⌘R while Descarcator's Show in Finder has no shortcut. The same in all three apps: ⌘I (Show/Hide Details, Info), ⌘↑ (Enclosing Folder, Arhivar's parent folder), ⌘⌫ (remove or delete the selection); Copiator's ⌘R, ⌘., ⌥⌘R, ⌥⌘. and ⌘⌫ match Descarcator's Resume, Pause, Resume All, Pause All and Remove from List. Choices: keep them; give Quick Look ⌘Y too and move Disconnect to another free key; swap the two logs (App Log ⌥⌘L, Message Log ⌥⇧⌘L). A changed default reaches only users who did not change that shortcut; a stored change stays.
    - **Depends on:** the user's decision
241. ⬜ **[Low] Shortcuts for commands that have none, and no shortcut at all:** Settings › Shortcuts lists only the 20 commands that had a shortcut; Create Torrent, Duplicate Connection, Mount and Unmount in Finder, Resume Now, Statistics, Show in Finder, Copy Source and the rest cannot get one, and a listed command cannot be left without one (⌫ restores the default). Arhivar has the same limits.
    - **Depends on:** none open
242. ⬜ **[Low] ⌘Q while a shortcut is being recorded:** the recorder's key monitor swallows every key, but the hold-⌘Q monitor (`QuitHold`) also watches `keyDown`; which one sees ⌘Q first was not measured. If the hold HUD appears, `QuitHold` should leave ⌘Q alone while a recorder is active so only the clash warning shows.
    - **Depends on:** none open

### Retention (follow-ups found while building item 100, 2026-10-31)

230. ⬜ **[Low] Retention for folder uploads that kept versions:** replacing a folder keeps the replaced files under `.descarcator-versions/<folder>/<path>-v…`, one level per subfolder; item 100 thins only single-file replacements (`pruneVersionsAfterUpload` skips `isDirectory`). Walk the folder's version tree after a successful folder replace and apply the rule per file path, with the same consent.
    - **Depends on:** none open
231. ⬜ **[Low] A preview before a rule first removes anything:** the rule applies after the next successful run or replacement without listing what will go (the Mac side is the Trash, the server side needs consent). Show "N backups and M versions would be removed" in Settings when a rule is lowered, and allow a rule per sync pair when one global rule is too coarse.
    - **Depends on:** none open
232. ⬜ **[Low] Retention on connections whose files are on this Mac:** since item 100's fix, `local`, `alias` and connections wrapping a local path (`RemoteLocality`) are never pruned and get no consent switch, so their `.descarcator-versions` and `.descarcator-sync-backups` folders still grow. Option: for those connections move the selected items to the Trash from the app (after resolving the alias or wrapper to a local path, `realpath`, and checking it stays inside the versions or backups folder) instead of `operations/deletefile` and `purge`; crypt names would first need decrypting through rclone.
    - **Depends on:** none open

### Archives (follow-ups found while building item 70, 2026-10-28)

76. ⬜ **[Low] An asynchronous "extract here" entry point in Arhivar:** Descarcator can reach Arhivar's Extract Here only through its Finder service (`NSPerformService`, synchronous: the main thread waits while Arhivar launches; how it behaves when the user turned the service off is not known). Arhivar is the user's own app: an App Intent or a URL scheme with an "extract here" action (archive paths in, no window unless asked) would let Descarcator hand archives over asynchronously, report Arhivar's result, and stop depending on the Services setting. Needs a change in Arhivar first, then `WorkspaceArchiveHandoff.extractHere` switches to it with the service as fallback.
77. ⬜ **[Low] Archives inside folders and split archives:** today only a download whose own item is an archive is offered or extracted; archives inside a multi-file torrent or a folder download are not, and the first part of a split archive (`.part1.rar`, `.7z.001`) is never extracted automatically because the other parts may still be downloading. Options: offer the top-level archives of a finished folder download in the row menu, and extract a split archive automatically once every part in its folder belongs to finished downloads.

### Download folder rules (follow-up found while building item 71, 2026-10-29)

78. ⬜ **[Low] Folder rules for links whose name only the server gives:** a rule is decided from the name in the link at add time, because aria2 1.37.0 learns a redirect target's name or a `Content-Disposition` name only from the first response, when it has already created the file (measured: `/get/video.mp4` redirected to `gercek.iso` was saved as `gercek.iso` in the Videos rule's folder; `/dl?id=7` with `filename="film.mkv"` went to the default folder). Options: for links without a name in them (or on request), probe first with aria2's per-download `dry-run=true` (not measured: whether it reports the final name in `files[0].path`, how it treats one-time and signed links, which a second request may break) and add the real download with the folder of the name it reports; or show the server's name in the row afterwards with a "the rule would have chosen …" hint and let the user move the finished file there. Never move data automatically after it was written.

### Transfer history (follow-up found while building item 72, 2026-10-29)

79. ⬜ **[Low] Folder sync runs fill the transfer history:** every sync run is an entry, so one pair on the 15-minute interval adds about 96 entries a day and pushes downloads out of the 10,000-entry history within months. Options: record only runs that copied, backed up or failed (a run with nothing to do adds nothing), or keep sync runs under a cap of their own.

### More ideas from Copiator (compared again with Arhivar and Copiator on 2026-10-29; 82 to 84 from a closer look at its details)

81. ⬜ **[Low] Ready-made exclude lists for folder sync and folder transfers (as in Copiator):** today folder transfers and syncs skip `.DS_Store`, `._*` and `.git` (editable). Add selectable presets: developer folders (`node_modules`, `DerivedData`, `.build`, `Pods`, Python and JavaScript caches), version control (`.git`, `.svn`, `.hg`), caches and temporary files, macOS system folders; shown with what each preset adds, merged into the existing editable list (`TransferExclusions`) and passed to rclone as filters. The compare-first preview must show what is excluded.
    - **Depends on:** none open

83. ⬜ **[Low] Free space in the add sheets (from Copiator's destination overview):** Add Links and Add Torrent show the free space of the chosen folder's disk next to the folder (and the disk's name), and warn before adding when the selected files do not fit with item 67's reserve; today free space appears only once a transfer is already waiting for it. Unknown sizes (links before the server answers) show the free space only.
    - **Depends on:** none open

### Bugs found by comparing with Arhivar and Copiator (2026-10-29)



94. ⬜ **[Low] Report reaped engines:** `performLaunch` (`AppModel.swift`) discards the result of `ChildProcessGuard.reapOrphans`; write a path-free App Log line for each engine left over from a killed session (Copiator logs the rsync it stopped).
    - **Depends on:** none open
95. ⬜ **[Low] Cache row icons:** `TransferIcon` (`TransferListView.swift`) calls `FileManager.fileExists` and `NSWorkspace.icon(forFile:)` in every render of every row, and the list refreshes every second while transfers run; `RemoteBrowserView` does the same per entry. Use a small bounded cache keyed by path and type (Arhivar `FileIcons`, 256 entries), invalidated when the file changes.
    - **Depends on:** none open
360. ⬜ **[Low] Create Torrent could leave protected items out instead of refusing:** since item 90/91 a Create Torrent source holding a hard link to a personal file or a personal-data folder (outside names starting with ".", which `transmission-create` 4.1.4 skips itself) is refused, because the tool has no exclude option and `CreatorSandbox` lets it read the whole chosen item. A private staging tree of folders and symbolic links to the source's other files (the tool follows links; measured with a link to a pipe) would let the torrent leave them out like uploads do.
    - **Depends on:** none open
361. ⬜ **[Low] Bounded scans behind items 90 and 91:** `PersonalDataLinks` reads at most 20 000 items of the personal-data folders (credential folders first) when it meets a file with more than one name, so a hard link to a file deep in a large `~/Library/Containers` is not recognized; `SourceCheck.scan` walks at most 200 000 items of an uploaded or synced folder at every start of the transfer or sync run. Measure on a large real home folder and consider caching the identities per session.
    - **Depends on:** none open

### Disk errors (follow-ups found while fixing item 137, 2026-10-31)

270. ⬜ **[Low] Say why a space wait with plenty of free space still waits:** since item 137 a wait made from the engine's "no space" error resumes only when the disk's free space has grown since the error by what the transfer still needs (at least half the reserve), so on a quota or a network volume the row can read "Waiting for free space (needs 2 GB, 50 GB free)". Show the growth it waits for (or "the disk reports free space but refused to write") in the row, its tooltip and the detail pane in tr/en/ro, with a layout check; and decide whether such a first failure (the disk reported the needed space and the reserve at the error) should fail at once with item 137's note instead of waiting.
    - **Depends on:** none open

### Quick Look panel (follow-ups found while fixing item 89, 2026-10-30)

154. ⬜ **[Low] Quick Look in an active app under test:** the in-process tests cannot make the test process the active app (that would take the user's focus), so there `QLPreviewPanel` never finishes opening, ignores `close` and `orderOut` and swallows every key while visible (domain wiki, "The Quick Look panel"). `QuickLookPanelTests` therefore checks the data source, reloads, index stepping and the model, and stands in for Space in the panel with the menu item's action; the panel's opening and closing animations under fast Space presses, its own Space and Esc handling (`previewPanel(_:handle:)`), its close button (`windowWillClose`) and focus after closing are checked only by hand (item 12). Option: add Quick Look to `Scripts/dev/stress-test.sh` (Space many times quickly on finished downloads and on a server file, arrows, Esc, switching the sidebar while open, through the installed app's accessibility) and report crashes and whether the panel and the row selection stay in step.
    - **Depends on:** none open
155. ⬜ **[Low] Another preview panel controller in the responder chain:** `QuickLookPanelController` sets the panel's data source and delegate directly (as SwiftUI did; the panel's `currentController` stays nil) and sets them again on every change of what is shown. When the key window changes while the panel is open, `QLPreviewPanel` looks for a controller in the responder chain (`acceptsPreviewPanelControl`); a responder that accepts (for example a text view with attachments) could take the open panel over until the next change. Not seen or measured. Option, as in Arhivar: implement `acceptsPreviewPanelControl`, `beginPreviewPanelControl` and `endPreviewPanelControl` on the app delegate and hand the panel to the controller there.
    - **Depends on:** none open

### Upload names across case (follow-ups found while fixing item 136, 2026-10-30)

280. ⬜ **[Low] Rename on a case-insensitive disk behind a case-sensitive protocol:** item 149 follows the connection's cached name rule, so on SFTP, WebDAV or FTP served from a Mac, Windows or NAS disk (rclone says `CaseInsensitive: false`, item 148) a case-only rename (`b.txt` → `B.txt`) is still refused as "exists" and renaming `a.txt` to `B.txt` next to `b.txt` ends in "exists" without the replace question: `requireFree`'s stat finds `b.txt` under the requested name. Nothing is overwritten. Option: when that stat finds a name the listing does not hold exactly, mark the connection case-insensitive as item 148's upload probe does and offer the question or the temporary-name rename.
    - **Depends on:** none open
340. ⬜ **[Low] Rename, Duplicate and New File onto a case variant in a local folder on a case-sensitive volume:** found while fixing item 150 (2026-10-31, rclone v1.75.2, "Case-sensitive APFS" image): rclone's local backend calls itself case-insensitive on macOS and its `operations/stat` folds case there too (`Rapor.pdf` returned `rapor.pdf`; an exact name wins), so `requireFree` refuses renaming `Rapor.pdf` to `RAPOR.pdf` next to `rapor.pdf`, and Duplicate or New File `B.txt` next to `b.txt`, as "exists", although the volume would keep both. Uploads and case-only renames of a single item already work (item 150). Nothing is overwritten. Option: for connections whose rule came from the volume, accept a stat result whose name differs from the requested one only in case as free (check the folder listing for the exact name first).
    - **Depends on:** none open

### Tracker addresses (follow-ups found while building item 123, 2026-10-29)

139. ⬜ **[Low] More torrent details in the add window:** since item 123 `TorrentMetainfo` also reads the comment, creator, creation date, piece size and count, web seeds and trackers; the add-torrent window shows only the name, files and private flag. Show them there as the Quick Look preview does (addresses through `AddressMask`, names through `OpenSafety.visibleName`), within the sheet's fixed width.
    - **Depends on:** none open

### Browser integration (follow-ups found while building item 8, 2026-10-29)

141. ⬜ **[Low] Links of a selection from the Chrome and Edge extension:** Chromium is expected to hand the Services menu plain text only (domain wiki §3, not verified), so selected link text without a visible address gives nothing there, and the extension's item exists only on single links. A "Download Links in Selection with Descarcator" item (`contexts: ["selection"]`) would need `activeTab` and `scripting` to read the selection's `href` values in the page, which the first version avoided on purpose (one permission, no code in pages); decide with the user whether the extra permissions are worth it.
    - **Depends on:** none open
142. ⬜ **[Low] Mark links with a user name or password in the Add Links sheet:** links from other apps that carry user info are refused (`IncomingLinks.Refusal.credentials`), but a typed or pasted `https://bank.example@evil.example/x` is shown as written, with the trusted-looking name first. Show such lines with a warning symbol and the real host in `.help` (or in the line itself), as browsers warn about user info.
    - **Depends on:** none open

### More ideas from Copiator (full comparison, 2026-10-29)

102. ⬜ **[Low] Server space and folder sizes:** show a connection's used and free space (rclone `operations/about`, where the backend supports it) in Get Info or the browser, and a folder's total size and file count (`operations/size`) on request (Copiator's destination overview).
    - **Depends on:** none open
103. ⬜ **[Low] Symbolic links in uploads and folder sync:** rclone's documented default skips local symlinks with only a notice, so uploading or syncing an `.app` bundle or a framework silently loses its links. Offer skip (default, reported in the result), upload as links (rclone `--links`) or follow (`--copy-links`), per transfer or pair; measure the bundled rclone first (Copiator symlink options, Arhivar "store symbolic links").
    - **Depends on:** none open
105. ⬜ **[Low] Hold the queue:** a persisted Hold Queue switch (toolbar, Transfers menu, a banner) that keeps queued transfers from starting while running ones continue (Copiator `queueHeld`).
    - **Depends on:** none open
106. ⬜ **[Low] Pause at a time or after a while:** pause all or the selected transfers at a chosen time or after N minutes, resumable, with a notification (Copiator `--stop-at`/`--stop-after` and its "stopped at the time limit" notice).
    - **Depends on:** none open
107. ⬜ **[Low] A timeline per transfer:** a Details section listing when the transfer was added, started, paused, waited for a disk, was verified, failed or restarted with its engine, stored in the record without paths (Copiator's per-job log).
    - **Depends on:** none open
108. ⬜ **[Low] Resume interrupted server transfers at launch:** an opt-in setting; today launch marks every active rclone transfer paused and interrupted (`AppModel.performLaunch`), while aria2 and Transmission resume on their own (Copiator `resumeInterruptedAtLaunch`).
    - **Depends on:** none open
109. ⬜ **[Low] Verify a finished server download again:** a row action that checks a finished rclone download against the server on demand with `TransferVerification` (today it runs once, automatically after the download); torrents already have Verify Local Data (Copiator Verify).
    - **Depends on:** none open
110. ⬜ **[Low] Same-name defaults and per-item choices:** a default choice for the same-name sheet in Settings, and choosing per item (keys 1/2/3) instead of one choice for all (Copiator `defaultConflictPolicy` and its conflict sheet).
    - **Depends on:** none open
111. ⬜ **[Low] Change and duplicate transfers:** change the folder of a queued or paused link or server download (today only while it waits for its disk, `canDownloadElsewhere`), and duplicate a transfer or a sync pair into a prefilled sheet (Copiator Edit… and Duplicate…).
    - **Depends on:** none open
112. ⬜ **[Low] Speed limits per link and per server transfer:** per-download aria2 `max-download-limit` and per-job rclone limits, as the torrent Options tab already offers for torrents (Copiator per-job `--bwlimit`).
    - **Depends on:** none open
113. ⬜ **[Low] More folder sync rules:** include rules by kind or extension (reusing item 71's `FileKind`), minimum and maximum file sizes, and an optional newer-wins, Mac-wins or server-wins policy for two-way conflicts that keeps the losing file in the backups (Copiator routes and `ConflictPolicy`; today conflicts always keep both, AGENTS invariant 5).
    - **Depends on:** none open
114. ⬜ **[Low] Move uploaded files to the Trash after a verified upload:** opt-in and confirmed, only after the server copy is verified, Trash only (redline 6) (Copiator `SourceTrash.moveVerified`).
    - **Depends on:** none open
115. ⬜ **[Low] Preview a folder upload or download:** before starting, list what will be transferred, what Skipped Files leaves out and what clashes (Copiator's preview sheet; sync pairs already have Compare).
    - **Depends on:** none open
117. ⬜ **[Low] Date subfolders in folder rules:** an optional `{year}/{month}` subfolder under a rule's folder (Copiator `Placement.folderTemplate`).
    - **Depends on:** none open
120. ⬜ **[Low] Widget and Control Center control:** speeds, active transfers and Pause All in a widget and a control (Copiator roadmap 9f); needs an app extension and proper signing.
    - **Depends on:** a signed app extension; only ad-hoc signing is available (user-rejected spec 12)

### More ideas from Arhivar (full comparison, 2026-10-29)

122. ⬜ **[Low] Finder-style keys:** ⌘C copies the selected finished downloads as files to paste in Finder, ⌘V uploads files copied in Finder while a server is open (today ⌘V opens Add Links), ⌘↓ opens the selection or enters a server folder, and Show in Finder gets a shortcut (Arhivar `copyCommand`/`pasteCommand`, ⇧⌘R); text fields keep their own behaviour.
    - **Depends on:** none open
124. ⬜ **[Low] Checksum of a finished download:** a row action that computes the SHA-256 of a finished file, copies it and compares it with a pasted value, for downloads added without an expected checksum (Arhivar Checksums…; complements item 69).
    - **Depends on:** none open
125. ⬜ **[Low] The Finder service for Metalink files:** "Download with Descarcator" accepts only `org.bittorrent.torrent` (`NSSendFileTypes`); add `.metalink` and `.meta4` (Arhivar's service accepts every type it opens).
    - **Depends on:** none open
126. ⬜ **[Low] Dropping ordinary files:** files that are not torrents or Metalinks are ignored silently when dropped on the window outside a server; offer Create Torrent (or an upload) instead (Arhivar opens New Archive with them).
    - **Depends on:** none open
127. ⬜ **[Low] Show in Finder when a download finishes:** an option to reveal finished links and torrents in Finder (Arhivar `revealAfterOperation`; today there are only the notification buttons and Open after download).
    - **Depends on:** none open
128. ⬜ **[Low] Confirm uploads by drop:** an optional "Upload N items to <server>/<folder>?" step, since an accidental drop onto a public server cannot be undone (Arhivar's add confirmation).
    - **Depends on:** none open
129. ⬜ **[Low] Unwritable download folders:** check the chosen folder when adding and say why before the first write for read-only disks (such as NTFS), locked folders and POSIX "no permission"; a folder macOS blocks is explained after the failure since item 447 ("macOS blocked access to this folder", Open Privacy Settings, re-check on activation), and a check before starting in protected places is optional.
    - **Depends on:** none open
130. ⬜ **[Low] Open Settings buttons in alerts:** alerts that name a Settings pane (sandbox failure, missing rclone password, verbose logs) get a button that opens that pane (Arhivar `SettingsLink`).
    - **Depends on:** none open
131. ⬜ **[Low] Drop on the path bar:** dropping files on a folder in the browser's path bar uploads into that folder (Arhivar's path bar drop targets).
    - **Depends on:** none open
132. ⬜ **[Low] Gatekeeper hint for chosen engine files:** when a user-chosen engine file does not answer in time, say that macOS may be blocking it and point to Privacy & Security (Arhivar `engineBlockedMessage`).
    - **Depends on:** none open
133. ⬜ **[Low] A help page:** a short bundled help page in the Help menu next to the websites (Arhivar's offline manual).
    - **Depends on:** none open
134. ⬜ **[Low] Remove a Recent item with ⌫:** hover a Recent row and press ⌫, never while typing or with a sheet open (Arhivar `RecentRemovalKey`).
    - **Depends on:** none open

### Robustness test tooling (follow-ups found while building item 135, 2026-10-29)

143. ⬜ **[Low] A SwiftUI `Menu` button's title is empty in the accessibility tree:** the **Add Rule** menu of the folder rules (`FolderRulesSection`) is announced without a name in the off-screen enhanced-accessibility snapshot the audit uses, even built with the title initializer and given an explicit `.accessibilityLabel` and carrying an identifier; the kind `Picker` next to it (also `labelsHidden` + `.accessibilityLabel`) is named correctly, so the gap is specific to `Menu`. `AccessibilityAuditTests` tolerates an `AXMenuButton` that carries an identifier. Confirm in a real VoiceOver pass whether the title is announced (snapshots can under-report); if it is not, give the menu a labelled wrapper or a plain-title form. Found by the accessibility audit; not checked with VoiceOver.
    - **Depends on:** none open
144. ⬜ **[Low] A window-root accessibility identifier shadows its toolbar buttons' own identifiers:** on the App Log, Message Log, Transfer History and the transfer list, the identifier on the root view (`descarcator.appLog`, `descarcator.log`, `descarcator.history`, `descarcator.transfers`) appears on the window's toolbar buttons (Copy, Clear, Show in Finder…) in the accessibility tree instead of their own identifiers (`descarcator.appLog.copy`…), so the stress driver and a VoiceOver user cannot address those buttons by their documented identifier. `AccessibilityAuditTests` tolerates the four known container identifiers. Fix by moving the container identifier off the root (onto a non-interactive element) or dropping it where the children carry their own; then verify the child identifiers resolve. Found by the accessibility audit; affects four views and the stress driver, so kept separate.
    - **Depends on:** none open
145. ⬜ **[Low] A layout exit test that fails shows only its exit code:** `#expect(processExitsWith:)` returns `nil` when the exit test fails, so `NetworkLayoutTests.report(result)` (24 calls in 15 layout test files) never runs on a failure and the child's standard-error lines (which layout check failed, at which width) are lost; only "expected .success, got .exitCode(N)" shows, and the cause has to be found by rerunning the child by hand. Measured on 2026-10-29 while building item 135: with a label removed, the accessibility audit's child wrote its gap and exited 1, and nothing but the exit code reached the parent. Fix as `AccessibilityAudit.report` does (and since item 89 `QuickLookPanelHarness.check`): the child prints its findings and a completion line and exits 0 when it finished, crashes and the watchdog (97) still fail the exit status, and the parent records the findings and requires the completion line; keep the distinct codes the harness documents as the findings' text. Verify by breaking one layout check and seeing its detail in the failure.
    - **Depends on:** none open

### Full-run load (follow-ups found while working on item 146, 2026-10-30)


### Browser windows (follow-ups found while building item 37, 2026-10-30)

158. ⬜ **[Low] Questions a browser window starts but the main window shows:** the browser toolbar's Unmount confirmation (`requestUnmount`), mount errors and the re-authorize sheet of the shared-client notice (`beginReauthorization`) still use the main window's `alert` and sheets, so from a browser window they appear in the main window (which may be behind or closed; folder sync and New Connection bring it forward first). Options: route them through `showAlert(_:in:)` and the session, or call `presentMainWindow()` first as `beginSyncPair` does.
    - **Depends on:** none open
161. ⬜ **[Low] Browser windows are not part of the workspace:** only the main window's browser reopens at launch (item 41, kept that way on purpose in item 37); Cyberduck reopens every browser. Options: save each browser window's connection and folder and reopen them after the main one, with the setting that already controls the last connection.
    - **Depends on:** none open

### Agent tooling (follow-ups found while adding Graphify and refreshing the rules, 2026-11-04)

431. ⬜ **[Low] Re-check the standard files at their upstream sources:** the 2026-11-04 rewrite carried the upstream summaries of the 2026-11-03 review over without a new fetch, and five files (`constitutional_principles.md`, `openai_agents_sdk_safety.md`, `meta_purple_llama_safety.md`, `owasp_agentic_security.md`, `apple_app_intents_agent.md`) still have no upstream summary. The next quarterly review (by 2027-02-04) fetches each canonical source listed in the global `CLAUDE.md`, adds the missing summaries and updates `about_rules.md` Section 5.
    - **Depends on:** none open

### Comparison with Arhivar, Copiator and Curatare (2026-11-05; bugs 440–449 first, decided with the user)

473. ⬜ **[Low] Calendars and Contacts folders in the personal-data walk:** since item 442 the walk stops at the top level of `~/Library/Containers` and Group Containers (measured on macOS 27.0.1: listing and `lstat` of their entries raised no TCC request); `~/Library/Calendars` and `Library/Application Support/AddressBook` are still walked. Check with the built app whether that raises a Calendars or Contacts prompt; if so, read only their top level too.
    - **Depends on:** none open
475. ⬜ **[Low] The blocked-folder re-check could raise a prompt:** since item 447 the app writes and deletes a hidden probe file in each blocked folder when it becomes active; if the user reset the permission to "not decided", that write may raise macOS's prompt. Check with the built app; if so, only offer Retry instead of probing.
    - **Depends on:** none open
482. ⬜ **[Low] Metalinks aria2 still opens itself:** since item 470 a link whose path ends in `.meta4`/`.metalink` is fetched by the app, but a link that only redirects to one, serves a Metalink by its Content-Type or through Accept negotiation (aria2 always sends `Accept: …application/metalink4+xml`), or an `ftp://…/x.meta4` is still opened by aria2 itself and can write into an existing folder. Possible fix: `pause-metadata=true`, then check the paused follow-up downloads and re-add the saved document through `MetalinkNames.prepare`.
    - **Depends on:** none open
483. ⬜ **[Low] Retry of a file from a Metalink link says only "invalid response":** since item 470 Retry refuses a Metalink link (re-adding it would let aria2 open it again); give it a dedicated message.
    - **Depends on:** none open
484. ⬜ **[Low] Dock progress hidden by badges off:** since item 450 the banner counts Dock progress only when badges are off and the app is registered, but when alerts are allowed and badges are off the Dock progress silently disappears with no banner. Mention it in the Permissions row (and the banner if Dock progress is on).
    - **Depends on:** none open
485. ⬜ **[Low] aria2's code 16 into an existing folder it cannot write:** since item 474 code 18 (the folder cannot be created) is classified, but a folder that exists and cannot be written fails with code 16 and the same bare "Download aborted." (measured with aria2 1.37.0). Classify it the same way (item 447's blocked check, else "cannot write to the folder").
    - **Depends on:** none open
486. ⬜ **[Low] Skip display-only fetches while the main window shows a server:** since item 459 piece bitfields, the Details torrent and a server folder transfer's files are fetched only while the main window is visible; also skip them while it shows a server instead of the transfer list.
    - **Depends on:** none open
487. ⬜ **[Low] A transfer folder placed inside the marked incomplete folder later:** since item 458 such a folder stays out of Time Machine until the next launch or add re-applies the check; re-check when a transfer's folder changes (Move Data To…, folder rules). Also not covered by item 461's leak test: the real `AppModel.quickLook` path and Finder volume mounts.
    - **Depends on:** none open
488. ⬜ **[Low] Undo Last Run: the server side and large runs:** since item 455 Undo Last Run moves only what a Server → Mac or two-way run created on the Mac to the Trash, and since item 104 Browse Backups can put back a file a run replaced from the local backups. Left: undo on the server side (into the server's backup folder), offering the replaced files' put back from Undo Last Run itself, and running the undo off the main thread (thousands of items can stall the app for seconds).
    - **Depends on:** none open
489. ⬜ **[Low] Drag-out to other apps: verify the Finder probe and prefetch:** since item 457 a server file dropped into another app is handed over only when complete; whether the drop-point window probe (`CGWindowListCopyWindowInfo`) really sees Finder is unverified (if it misses, Finder drops take the waiting path, which still works). Left: the 512 MiB prefetch when the drag begins (the download starts at the drop), and adding `FilePromiseDelivery.timeout` (1800 s) and `filePromisePoll` (250 ms) to the AGENTS.md L1 list.
    - **Depends on:** none open
490. ⬜ **[Low] Shortcuts files without an on-disk URL:** since item 97 the Upload Files action drops an `IntentFile` whose `fileURL` is nil, so a file handed over only as data may make the action answer "no files"; write such data to a temporary file first (quarantined, removed afterwards).
    - **Depends on:** none open
491. ⬜ **[Low] Does background priority make the Mac more responsive?** Since item 119 the engines can run at task priority 4 instead of 31 (measured through `sandbox-exec`), but nothing measures whether a large transfer at that priority actually leaves the Mac more responsive or slows the transfer; macOS has no read-only way to read another process's I/O tier.
    - **Depends on:** none open
492. ⬜ **[Low] Settings export: sync pairs, watch folder and folder privacy in the report:** since item 84 sync pairs and the watch folder are not exported (Copiator also exports its routines; the watch and incomplete-downloads folders are on the never-export list as Mac-specific), and since item 118 the diagnostic report has no folder-privacy (TCC) or Full Disk Access state because the app does not track one. Reconsider if users ask.
    - **Depends on:** none open
493. ⬜ **[Low] Eject when done: the remaining cases:** since item 80 a chosen removable disk is ejected once its work is done. Left: offer "stop seeding, then eject" (seeding always keeps the disk mounted today), check other partitions of the same physical disk (only the volumes of one APFS container are checked), hold the disk during an Arhivar extraction, and refresh the disk list while Settings stays open.
    - **Depends on:** none open
494. ⬜ **[Low] Browse Backups: the remaining parts:** since item 104 the local dated backups can be browsed, searched, compared and restored. Left: browsing the server's backups (`.descarcator-sync-backups`); a restored file keeps its old date, so a Server → Mac run may replace it again (backing it up first) and a Mac → Server run does not upload it; the file Replace moves to the Trash is not offered for Put Back (item 454); add the sheet to the accessibility audit.
    - **Depends on:** none open
496. ⬜ **[Low] The last synchronous main-actor wait in the app tests:** since item 495 (the full `package.sh` run went green on 2026-11-05: 524 core and 380 app tests, no reruns) `IncomingLinksAppTests.stage` still runs a bash script synchronously on the main actor (2 calls).
    - **Depends on:** none open
454. ⬜ **[Low] Put Back: the remaining parts:** since item 454's first part (2026-11-05) Remove and Stop with the Trash store where each item landed, the toast offers Undo for 8 s and Transfer History offers Put Back (never overwriting: a taken name gets "name 2"; a missing folder or disk leaves the item in the Trash). Left: Undo after the checksum Retry and after Replace, the size in the Remove-with-Trash question, and re-adding the transfer after Put Back (history keeps only the host, not the full link or torrent).
    - **Depends on:** none open
456. ⬜ **[Low] Identical copies after an auto-renamed download:** since item 456's first part (2026-11-05) Add Links marks links already in the list or downloaded with the file still present (Skip Duplicates), and Details notes an aria2 auto-rename (`name.1.ext`). Left: after an auto-renamed download finishes, compare it with the original (size, then SHA-256; APFS clones and hard links count as one) and offer to move the identical copy to the Trash (Copiator Find Duplicate Files, Curatare `DuplicateFinder`). Optional: a salted URL digest in history so it matches by exact URL instead of host and file name (changes the history schema and invariant 11).
    - **Depends on:** none open

### Torrent Features (Transmission parity)

Features of the Transmission app that Descarcator lacks today (audited 2026-10-24 against the code and the user's Transmission screenshots). File selection and priorities, the Files, Peers, Trackers and Options tabs (`torrent-set`), the add-torrent window and Create Torrent shipped on 2026-10-26 (items 4, 13, 23 and 5), and so did seeding and queue controls, queue order, peer port status and limits, Move Data To…, the peer blocklist and the folder for unfinished downloads (items 16, 18, 17, 15, 20 and 22; see the CHANGELOG). Labels and groups, sorting, compact rows and the piece bar, the watch folder, saving and sharing `.torrent` files with the Trash option, and verification and the finish sound shipped on 2026-10-27 (items 21, 26, 19, 27 and 24). No Transmission-parity item is open. Not planned: the web interface and remote control (redline 4 in `user_rejected_spec.md`) and running a script when a download finishes (`script-torrent-done-*`, arbitrary code execution).

### Remote Browser Features (Cyberduck parity)

Features of Cyberduck that the remote browser lacks today (audited 2026-10-24 against the code and the user's Cyberduck screenshots; editing, versions, rename, move, duplicate, drag-out, new file, copy address, Quick Look, Download To/As and the same-name choice shipped on 2026-10-25; search and hidden files, the info panel, the transfer filter, folder sync and Back/Forward shipped on 2026-10-26, items 29, 30, 40, 31 and 34; multiple browser windows and tabs on 2026-10-30, item 37). Not possible through rclone: changing permissions or owners, sending server commands or opening an SSH terminal, creating or expanding archives on the server, Cryptomator vaults and DRACOON. rclone's own `crypt` remotes already work. No item is open in this section.

### Finder Mount (Mountain Duck parity)

Finder volumes ("Mount in Finder", `rclone nfsmount`), start at login, remounting at launch, the last connection at launch and the connection history shipped on 2026-10-25 (items 44, 45, 41 and 52, see the CHANGELOG). rclone's NFS server has no per-user access control (unlike the engine RPC endpoints it has no secret), so other user accounts on the same Mac can reach a remote while it is mounted; Settings › Volumes says so. Finder stores extended attributes in AppleDouble `._` files and view settings in `.DS_Store` files on NFS volumes, and they are uploaded: rclone's `--noappledouble` only works for FUSE mounts. Two-way folder sync with backups of deleted and overwritten files shipped on 2026-10-26 (item 31).

46. ⬜ **[Medium] Integrated mode with Apple File Provider** (like Mountain Duck's "Integrated" mode and the OneDrive app): online-only placeholders, "Always keep offline", cloud status badges in Finder, browsing indexed folders while offline, sync conflicts resolved by renaming, optional file locking. Needs a File Provider app extension, an App Group and Developer ID signing, so it is blocked by item 11.
    - **Depends on:** a signed File Provider extension; only ad-hoc signing is available (user-rejected spec 12) (44 shipped). Do not propose or develop this item until the user says ad-hoc signing has been dropped.

### Connection & Diagnostics Settings (Cyberduck, Mountain Duck and Transmission parity)

Settings seen in the user's screenshots of the three apps (2026-10-24) that Descarcator has no equivalent for yet; every option named below exists in the bundled aria2 1.37.0 and rclone v1.75.2. The system proxy and timeouts and retries shipped on 2026-10-26 (items 48 and 49), and so did the alternative speed mode (item 14); the verbose engine log shipped on 2026-10-27 (item 51), together with the statistics window and the message log (item 25).


### Cloud Accounts (follow-ups to the in-app sign-in)

Found while testing the in-app sign-in with real Google Drive and OneDrive accounts on 2026-10-24. The bundled rclone stays the engine; these items remove the dependency on rclone's own OAuth app registrations and fix two confusing steps in the sign-in sheet.

