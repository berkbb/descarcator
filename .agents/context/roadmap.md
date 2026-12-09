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
5. **Distribution:** item 10 (legacy non-Apple-Silicon hardware verification) was cancelled on 2026-10-27 (see `user_rejected_spec.md`), and non-`arm64` support was retired on 2026-12-02. Item 11 (Developer ID signing and notarization) stays open below on its own, after 12; it still unblocks 9, 46 and 8.
6. **Torrent inspector and adding (Medium):** items 4, 13, 23 and 5 shipped on 2026-10-26.
7. **Torrent queue, seeding and network (Medium):** items 16, 18, 17, 15, 20 and 22 shipped on 2026-10-26.
8. **Remote browser navigation and sync (Medium):** items 29, 30, 40, 31 and 34 shipped on 2026-10-26, and 37 (multiple browser windows, `domain_wiki.md` §6) on 2026-10-30. Its follow-ups 158 and 161 shipped on 2026-11-06 (159 and 160 on 2026-10-31).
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

519. ⬜ **[Low] Custom request headers and cookies for links:** item 518 shipped only the source page (Referer). A general header or cookie field (as in the tracked reference project, reviewed 2026-12-08) carries secrets, so it needs: values kept out of every log line and diagnostic export (invariant 4 — the log scrubber would have to learn the values of the running downloads), a decision on whether they are stored with the transfer for Retry or asked again, and no export in settings. The browser extension's cookie hand-over is a separate decision.
    - **Depends on:** none open

### Audit of 2026-12-09 (eight reviewers over the whole app; what was fixed is in the CHANGELOG, these stay open)

520. ⬜ **[High] Engine sandbox: what is left after the grants, the program locks and the reported paths:** needs an engine that is already taken over. Done on 2026-12-09: folder grants, rclone's write and read items asked once, private places closed inside a grant, programs and the folders leading to them locked (profile rule 4c), one-shot runs sandboxed, aria2 paths confined to the record's folder (`ReportedPath`). Open: (c) the rclone and mount profiles may run `/usr/bin/security` with any arguments (SBPL cannot limit arguments), so a taken-over rclone can read other keychain items that trust `security`; a tiny bundled helper for the one item would close it (needs the owner's decision: a new signed helper binary). (e) Transmission's `downloadDir` is still trusted: `localPath` is `downloadDir/name` and the Trash anchors on the engine's folder for torrents, so a taken-over Transmission could report `downloadDir = ~/Documents` with `name = thesis.docx`; the same confinement with the allowed folders {`directory`, `finalDirectory`, `moveTarget`} would close it, and it touches staging, the incomplete folder, moves and disk relocation (`adoptFinishedMove`, `TrashedData`, `SetLocation`), so it needs live tests. Smaller gaps for a symbolic link planted in the download folder: the quarantine after a checksum mismatch (sets an extended attribute only), `FileChecksum` (reads only), Reveal from the history window, `MoveLinkData` (needs a `.aria2` file beside the target, which a sandboxed engine cannot write outside its folders). (f) Small: `CreatorSandbox` (the profile of `transmission-create`) does not carry the program locks (it writes only its `.torrent` target in a private staging folder); the live suites approve the whole fixture root (`AppModelTests.Fixture`), so the questions for configuration targets and read items are exercised only by `SandboxGrantTests`; aria2 rows without a record folder are confined to the folder the engine reports only while the engine runs sandboxed (sandbox off: unrestricted, as before), and their actions are not re-checked against a planted link at the moment of the action (`actionFolder` is nil for them).
    - **Depends on:** none open
528. ⬜ **[Low] Folder Trash-after-verified-upload on servers with blank per-file hashes: confirm on a real server.** Fixed in code on 2026-12-09: `UploadFolderTrash.decision` needs a non-empty server checksum for every uploaded file (`RcloneClient.uploadedHashes`, one recursive `operations/list` with checksums), and rclone's `"hashType": "none"` is no longer a checksum; reproduced and tested with a chunker object whose md5 was removed (`rclone rc --loopback`, v1.75.2). Open: confirm against a real backend with blank checksums (multipart objects on Swift or S3, a WebDAV server without checksums), and measure the extra listing on servers that compute checksums on request.
    - **Depends on:** none open
529. ⬜ **[Low] Smaller findings of the 2026-12-09 audit and of the review of its fixes (what is left):** `TorrentNames.conflict` still runs on the main actor (one `lstat` per name since 2026-12-09, but a dead network disk can still block; `PendingTorrent.checkNames()` is a synchronous `mutating` method of the add-torrent sheet's state, so moving it needs asynchronous state in the sheet); `Scripts/verify_bundle.sh` does not check the app's entitlements (`Support/Descarcator.entitlements` should hold only `com.apple.security.automation.apple-events`), and Shut Down When Done was not tried with a real Developer ID build; when the Trash call fails after some items already moved, history records no `dataTrashed` (it counts as a failure); after a move wait ends for a torrent that was not running and that Transmission still reports as failed, the row stays failed until the user presses Resume (a manual start is said to switch off the seed ratio limit: confirm with a live test, then decide whether to start it); the two full runs after the sandbox work of 2026-12-09 each had one rclone live test fail under load only, right after a new alias connection made rclone restart for its folder (`z701ChangedMissingAndLinkedFoldersStayInPlace`: `uploadFromOtherApp` did not start; `serverBackupsAreListedReadOnlyAndRestoredThroughTheSameNameFlow`: "rclone is stopped"); `serverSyncBackups` and `serverUndoPlan` now wait for the restart, the browser session behind `uploadFromOtherApp` does not, and how much the sandboxed probe and the program locks lengthened an engine start was not measured; missing live coverage: the upload side of the target re-check (`recheckUploadTarget`), the Undo allow-list from rclone's transfer list (`SyncRunUndo.received`), adoption of a move that outlasted the one-hour wait (`adoptFinishedMove` from `merge` and `prepareMoveData`), Download to Another Folder clearing a stale `moveTarget`, the duplicate re-add after a failed removal (`addTorrentChecked`) and the re-ask on Resume (`resumeTransfers(byUser:)`) are tested at model level only.
    - **Depends on:** none open
530. ⬜ **[Low] Performance: what two measured rounds left (2026-12-09; debug probe at 500 / 2,000 / 8,000 records unless noted):** the fixes are in the CHANGELOG. Left, with numbers: (a) launch decodes `transfers.json` and `history.json` on the main actor (`loadRecords` 37 ms at 2,000 and 186 ms at 10,000 records, `loadHistory` 29 / 143 ms, the first `rebuildTransfers` 29 / 144 ms); decoding off the main actor needs everything that inserts or saves records before the load finishes (opens, Services, Shortcuts, `insertRecord`) to queue behind it. (b) `checkDisks` is the largest cost of an idle refresh (13.7 ms at 2,000, linear): keep an index of disk-relevant records (waiting, or unfinished with a folder) maintained where records change; a pre-filter inside the pass is not equivalent because records change at its await points. (c) `saveHistory` runs on the main actor whenever an entry changes (16 ms at 2,000, 73 ms at 10,000 entries): route it and the statistics file through the serial writer of the records file (`saveQueue`), with forced saves draining it. (d) `removedTransfers` only grows (10,000 ids after 10,000 removals in one session): drop an id once a refresh that started after the removal has read that engine without it. (e) The selected torrent's detail is fetched and mapped on every refresh while the inspector shows one torrent, whichever tab is open (mapping 1.2 ms at 5,000 and 16.6 ms at 50,000 files in a release build; published only when changed). (f) `missingGrants` resolves each folder's real path twice and `folderGrant` once more per refresh (`EngineSandbox.resolved`, about 32 µs each with one `getfsstat`): a core entry point that takes an already resolved path would share them. (g) `LogScrubber` costs 84 to 100 µs per line (16 regular expressions; reader threads, not the main actor): a per-rule literal prefilter must be proven unable to skip a line a rule would change (ICU folds U+212A and U+017F to ASCII letters). (h) The Message Log filter with a rare query takes 49 ms per keystroke at 15,000 lines (could use the ASCII fast path of `TransferHistory.matches`); `Retention.removals` 25 ms for 5,000 names; `whenDoneActivities` and `sleepVerdict` 6.3 ms each at 2,000 while a when-done action is armed. (i) Not measured: whether the main-menu commands body runs on every refresh (Commands cannot be hosted in the test process; its model work is 6.6 to 14.6 ms at 2,000), and everything above in a release build of the app (only the core was measured in release). (j) Test gap: no test proves a forced save overlapping a background write (the order rests on the serial queue). (k) Third round (2026-12-09, after the fixes of items 520, 528 and 529; debug unless noted): the first sight of a new folder costs about 5 ms on the main actor, because `EngineSandbox.isProtectedPlace` (from `folderGrant`) and `protectedItem` (from `readGrant`) resolve about sixty personal-data places on every call (200 new folders: 0.9 s once; cached per real path afterwards); a snapshot like `EngineSandbox.PersonalPlaces` that lives for one pass would share it, but must never outlive the pass (a place may become a link). `accessNotes()` costs 14 ms per refresh while 200 rows wait for folder access in 200 different folders (`folderGrant` per record; a per-pass memo by folder would help when folders repeat). `missingGrants` with warm verdicts takes 28 ms at 200 folders, and `EngineSandbox.make` 128 ms once per engine start at 200 folders. `TorrentNames.conflict` still takes about 71 ms for 5,000 files on a local disk (CPU: one `URL.appendingPathComponent` per name; the 2026-12-09 change cut the file-system checks, not this) and 143 ms when every subfolder exists. `AppModel.mappedAria2` in a debug build costs twice the plain mapping (76 against 36 ms at 2,000 rows; in a release build the containment check itself is 0.09 ms for 2,000 paths, the rest was not measured in release).
    - **Depends on:** none open

### Engines & Distribution

9. ⬜ **[High] Engine updates and the rest of app updates:** the app update checker shipped on 2026-12-01 as in Verificator (GitHub release check restricted to this repository's release pages, Ed25519-signed `.dmg` required, `SHA256SUMS.txt` as an extra check, menu item and Settings › General section, launch check off by default, `package.sh` signing, `release.sh` and `Yayimla.command`; see `domain_wiki.md` › Application updates). Still open: an engine updater that runs the build scripts with verified checksums; asking once at first launch before any update request (as Arhivar and Copiator do with `askUpdateConsent`, deferred until no sheet or alert is showing; changing the setting counts as an answer; today the launch check is simply off until the user turns it on and `updateConsentAsked` only records that the user changed it); an update banner on the welcome screen and the menu bar window; and engine updates written only to `~/Library/Application Support/Descarcator/engine` (never into the bundle, which breaks signing), where `EngineLocator` must look and the newest copy wins, readable and runnable by every engine's sandbox but never writable (Arhivar 7fcd3ec). Curatare ships its checker ad-hoc signed, so this item need not wait for item 11.
    - **Depends on:** a public repository, which the user will open; the user will start this item, so do not propose or ask about it

### Finishing at quit (follow-ups found while fixing item 59, 2026-10-30)


### FAT32 and exFAT destinations (follow-ups found while building item 82, 2026-10-31)


### FAT32 and exFAT names (follow-ups found while fixing items 200 and 201, 2026-10-31)


### Layout tests (follow-up found while extending Make Default, 2026-10-27)


### Flaky tests (follow-up found while building item 68, 2026-10-28)


### Failed downloads in aria2's session (follow-up found while building item 75, 2026-10-31)


### Waiting for the destination disk (follow-up found while building item 67, 2026-10-27)


### Waiting for the destination disk (follow-ups found while fixing the first half of item 73, 2026-10-31)


### Folder sync and its disk (follow-ups found while building item 99, 2026-10-31)

    - **Depends on:** none open

### Keyboard shortcuts (follow-ups found while building item 121, 2026-10-31)

240. ⬜ **[Low] Align the default shortcuts with Arhivar (decision for the user):** item 121 kept every default as it was. The exact differences: **⌘Y** is Quick Look in Arhivar (its Quick Look setting offers Space and ⌘Y, Space only or ⌘Y only; Space and ⌘Y by default) but **Disconnect** here (as in Cyberduck), and Descarcator's Quick Look is Space only and fixed; **⌥⌘L** opens Arhivar's log window (Window › Show Log, the counterpart of Descarcator's App Log) but the **Message Log** (the engines' output) here, where the **App Log** is ⌥⇧⌘L; Arhivar's Show in Finder is ⇧⌘R while Descarcator's Show in Finder has no shortcut. The same in all three apps: ⌘I (Show/Hide Details, Info), ⌘↑ (Enclosing Folder, Arhivar's parent folder), ⌘⌫ (remove or delete the selection); Copiator's ⌘R, ⌘., ⌥⌘R, ⌥⌘. and ⌘⌫ match Descarcator's Resume, Pause, Resume All, Pause All and Remove from List. Choices: keep them; give Quick Look ⌘Y too and move Disconnect to another free key; swap the two logs (App Log ⌥⌘L, Message Log ⌥⇧⌘L). A changed default reaches only users who did not change that shortcut; a stored change stays.
    - **Depends on:** the user's decision

### Retention (follow-ups found while building item 100, 2026-10-31)

    - **Depends on:** none open

### Archives (follow-ups found while building item 70, 2026-10-28)


### Download folder rules (follow-up found while building item 71, 2026-10-29)


### Transfer history (follow-up found while building item 72, 2026-10-29)


### More ideas from Copiator (compared again with Arhivar and Copiator on 2026-10-29; 82 to 84 from a closer look at its details)



### Bugs found by comparing with Arhivar and Copiator (2026-10-29)




### Disk errors (follow-ups found while fixing item 137, 2026-10-31)


### Quick Look panel (follow-ups found while fixing item 89, 2026-10-30)

154. ⬜ **[Low] Quick Look in an active app under test:** the in-process tests cannot make the test process the active app (that would take the user's focus), so there `QLPreviewPanel` never finishes opening, ignores `close` and `orderOut` and swallows every key while visible (domain wiki, "The Quick Look panel"). `QuickLookPanelTests` therefore checks the data source, reloads, index stepping and the model, and stands in for Space in the panel with the menu item's action; the panel's opening and closing animations under fast Space presses, its own Space and Esc handling (`previewPanel(_:handle:)`), its close button (`windowWillClose`) and focus after closing are checked only by hand (item 12). Option: add Quick Look to `Scripts/dev/stress-test.sh` (Space many times quickly on finished downloads and on a server file, arrows, Esc, switching the sidebar while open, through the installed app's accessibility) and report crashes and whether the panel and the row selection stay in step.
    - **Depends on:** none open

### Upload names across case (follow-ups found while fixing item 136, 2026-10-30)


### Tracker addresses (follow-ups found while building item 123, 2026-10-29)


### Browser integration (follow-ups found while building item 8, 2026-10-29)


### More ideas from Copiator (full comparison, 2026-10-29)

103. ⬜ **[Low] Symbolic links: Follow against a real server:** links are skipped and counted by default; uploads, the Upload… and Upload with Descarcator windows and Mac → server pairs can transfer them as links or follow them, and Follow checks for loops first (all shipped 2026-11-06); left: Follow against a real server. Two-way and server → Mac pairs stay at skip by design (measured).
    - **Depends on:** none open
    - **Depends on:** none open
120. ⬜ **[Low] Widget and Control Center control:** speeds, active transfers and Pause All in a widget and a control (Copiator roadmap 9f); needs an app extension and proper signing.
    - **Depends on:** a signed app extension; only ad-hoc signing is available (user-rejected spec 12)

### More ideas from Arhivar (full comparison, 2026-10-29)


### Robustness test tooling (follow-ups found while building item 135, 2026-10-29)

    - **Depends on:** none open

### Full-run load (follow-ups found while working on item 146, 2026-10-30)


### Browser windows (follow-ups found while building item 37, 2026-10-30)


### Agent tooling (follow-ups found while adding Graphify and refreshing the rules, 2026-11-04)

    - **Depends on:** none open

### Comparison with Arhivar, Copiator and Curatare (2026-11-05; bugs 440–449 first, decided with the user)

489. ⬜ **[Low] Drag-out to other apps: verify the Finder probe and prefetch:** whether the drop-point window probe really sees Finder is unverified (if it misses, Finder drops take the waiting path, which still works); the 512 MiB prefetch is not built (measured 2026-11-06: it needs its own rclone job per drag, cancelled only when the drag ends without a drop and reused or discarded by where the drop lands, and it would download for drags never dropped outside the app).
    - **Depends on:** none open
497. ⬜ **[Medium] Hands-on checks for the work after 2026-11-06:** (item 12 was closed after the user's check.) Item 73: with the built app downloading to a USB stick or disk image, `diskutil eject` and `hdiutil detach` (no force) succeed on the first try and leave the transfers waiting for the disk. Item 493: the Settings disk list follows plugging in and out while Settings is open; "Stop seeding, then eject" with a seeding torrent on the disk stops it and ejects. Item 211: a pair set to run when its disk is connected runs once after the disk was attached while Descarcator was closed. Items 484 and 400: with Dock progress on, turn off badges for Descarcator in System Settings › Notifications: the banner and the Permissions line appear; eject a USB disk that holds a finished download and click Show in Finder: the message names the disk. Items 482, 483 and 485: add a real redirect-to-Metalink link (for example a MirrorBrain mirror) into a folder that already has a same-named folder: it lands under a free name; Retry on a failed file from a Metalink shows its own message; an aria2 code-16 failure in a protected folder shows the blocked note. Items 105, 106 and 112: add more links than the active limit and turn on Hold Queue: running ones continue, queued ones pause with the note, Start Queue resumes only those; set Pause Later for 1 minute: the notification arrives; set 100 KB/s on one link and on an SFTP upload and watch their speeds. Items 79, 81, 103 and 380: add the Developer folders list in Settings › Transfers › Skipped Files; make an upload pair whose folder holds a symlink, Compare (the skipped-names line), Sync: the row says "Symbolic links skipped: 1"; Sync Now again: no new Transfer History entry; set Transfer as links and sync: the server gets `<name>.rclonelink`. Items 107–109: start a large server transfer, quit, turn on Settings › Transfers › Resume interrupted server transfers at launch and relaunch: it starts again with a message and Details › Timeline reads Started, Interrupted, Resumed at launch, Started; right-click a finished server download › Verify Against the Server Again. Items 122–134: copy a finished download with ⌘C and paste it in Finder; copy a file in Finder, open a server and press ⌘V; drop a file on a parent folder in the path bar with the drop confirmation on; hover a Recent row and press ⌫. Items 280 and 340: on a real Mac or NAS SFTP share rename `b.txt` → `B.txt` (succeeds) and `a.txt` → `b.txt` next to `B.txt` (asks Replace naming `B.txt`); on a case-sensitive local disk Rename, New File and Duplicate onto a case variant keep both. Items 475, 129 and 132: `tccutil reset` Desktop for Descarcator, then a blocked download and switching back to the app raise no prompt; choose an NTFS or locked folder: the alert explains; set an unsigned, quarantined custom aria2c: the Gatekeeper hint appears. Items 230–232: make an alias connection, turn on keep versions, replace a folder upload twice, set Keep the newest to 1: the preview count shows; Apply Rule; on the next replace the older versions land in Finder's Trash. Items 83–139: add a large .torrent to a nearly full USB stick: the orange warning shows; turn on a rule's year/month option and add a matching link; use Checksum… on a finished download and paste the published SHA-256; select a folder on an SFTP connection and click Calculate Size. Items 125–242: in Chrome, Edge and Safari reload the extension and accept the new `activeTab` and `scripting` permissions, select text with links and use Download Links in Selection with Descarcator; in Add Links paste `https://bank.example@evil.example/x`: the warning shows the real host; in Settings › Shortcuts give Statistics a shortcut, press ⌫ on Reveal, press ⌘Q while recording; Finder › Services on a `.meta4` file; Help › Descarcator Help; check whether Open Settings switches an already open Settings window to its pane and whether all eight tab labels fit. Items 110, 111 and 114: upload two files whose names exist on the server, turn on Choose for each item and press 1, 2, 3 on the rows; pause a queued link or server download and use Download to Another Folder…; Duplicate… on a link download and Duplicate Sync… on a pair; turn on the Trash-after-verified-upload setting, upload a file to SFTP (it lands in the Trash) and to FTP (it stays). Items 77 and 78: download a multi-part `.part1.rar`/`.part2.rar` set with Extract archives on: Arhivar extracts once, only after the last part finishes; right-click a finished multi-file torrent that contains zips: the folder Extract item appears; add a link with no file name in it whose server names a video: it lands in the Videos rule folder. Items 152, 155, 158 and 161: finish a download with Download finished notifications on and quit within a second: the notification appears; open two browser windows on different folders, quit and relaunch: both reopen behind the main window; in one of them click Unmount on a mounted connection with pending uploads: the question appears in that window; Quick Look still opens and closes from the list and the browser (responder chain). Items 454–494: sync a two-way pair where the server changed a file, use Undo Last Run, answer the put-back question, and Sync Now: the old version stays on the Mac and is uploaded; download the same link twice: an identical `name.1.ext` is offered for the Trash. Items 499 and 500: set Pause Later 30 min ahead, quit, reopen: the banner is back; hold the queue and Reset All Settings: the held transfers resume; Transfers › Verify Against the Server Again on a finished server download. Item 421: on a real FAT32 stick add a torrent whose only file is over 4 GiB, then Download to Another Folder… on the stopped row to an APFS folder: the torrent starts there and `kept-torrents` is empty afterwards. Items 115, 390 and 420: on a real FAT32 or exFAT stick Preview then download a server folder containing `a:b*c.txt` and open it on Windows; create a sync pair on the stick, Compare and run, check the names on Windows; copy a file named `x:y.txt` into the pair's folder in Finder: the next run refuses and names it. Items 103 and 113: open the Upload… window on a folder with a symlink and pick each option (a folder with a link loop refuses Follow and names the link); on a two-way pair choose Mac wins, edit a file on both sides and run: the server copy is in the server backups and no `.conflict` files appear. Items 501, 502 and 143: in Browse Backups use Replace and click Undo while the window is open; during a long Undo Last Run press Sync Now: the "already running" toast appears; with VoiceOver on, open Settings › Transfers and hear what the Add Rule menu announces. Item 360: with Transmission's sandbox on, Create Torrent on a folder holding a hard link to a file in `~/.ssh`: the toast says 1 item was left out, the torrent does not list it, and seeding still verifies. Items 103, 113 and 500: add a Mac → server pair with Only these kinds = Images and `pdf` in Only these extensions, Compare and sync: only images and PDFs, also from subfolders, reach the server; Finder › Services › Upload with Descarcator on a folder with a symlink, pick Transfer as links: the server gets `<name>.rclonelink`; a finished server download's Details show Verify Against the Server Again. Items 410 and 500: pair a two-way sync with a USB stick, start its first sync with a speed limit, eject the stick mid-run and plug it back in: the run ends with "compare the folders" and copies nothing until Compare is confirmed; with launch resume on, quit during a one-way sync and relaunch: it resumes, while a two-way run stays paused. Item 231: give one pair its own rule Keep the newest 1, Apply Rule after the count shows, sync it twice: its old Mac backups go to Finder's Trash and its server backups stay even with server deletion on for that connection. Item 502: on a real FAT32 or exFAT stick download a server folder holding `a:b.txt`, add a file on the server, download again and choose Resume: only the new file arrives, as a look-alike; in Browse Backups of a look-alike pair the names read `a:b.txt`. Items 111 and 498: pause a large link download partway, Move Data To… an external disk: `<name>` and `<name>.aria2` arrive together, the paused row shows the bytes already downloaded before Resume, and Resume finishes it there; with a Metalink whose files were paused at quit, relaunch: its rows stay paused (no extra plain row) and resuming one downloads only that file; quit while a Metalink link's files download, relaunch: the same rows continue and `list.1` went to the Trash. Item 501: in Browse Backups on a real SFTP or S3 upload pair, choose On the Server and restore a version over an existing file: it lands as "name 2" with today's date and is quarantined; restoring into a FAT or exFAT pair with portable names uses the download name rules. Item 501 (server undo): on a real SFTP upload pair add one file and change one, Sync Now, then Undo Last Run on the Server…: the counts match, the new file is in a new dated folder of `.descarcator-sync-backups` and the old version is back. Item 501 (Put Back): pause a large link download partway, Remove it with Move Data to Trash, press Undo in the toast: the row comes back paused and Resume finishes the same file with no `name.1`; the same with a small torrent comes back paused after Transmission verifies it. Item 143: with VoiceOver on, open Settings › Transfers › Folder rules and move to Add Rule: it announces "Add Rule, pop-up button" (also in Turkish and Romanian), VO-Space opens the rule kinds and choosing Videos shows the folder panel. Item 410 (plain uploads): on a real SFTP connection start a large single-file upload, force-quit Descarcator (or `kill -9` its rclone), relaunch and Resume after changing the source file: when the upload finishes, a toast counts the leftover `.partial`, and Remove Leftover Partial Files… asks first and removes only it. Item 512: a two-way pair whose two folder paths are very long shows "the folder path is too long" instead of a lock or Compare loop. Item 114 (folders): turn on "Move uploaded files to the Trash once verified", upload a real folder to an SFTP server: it lands in the Finder Trash as one item and Put Back returns it; a folder holding a symbolic link stays, and the toast names the link. Real-server checks that loopback tests cannot make: on a real SMB share, a killed rclone upload or sync leaves its `.partial` and the app reports it (item 410); on a large SFTP or S3 sync pair, the folder listing before each upload or two-way run does not delay the start noticeably (item 501's proof of new folders); on an FTP server without a common hash, Trash after a verified folder upload keeps the folder and says it could not verify (item 114). Items 513–518 (2026-12-08): arm Transfers › Shut Down When Done with one short download and let the countdown end: the Mac shuts down the way the Apple menu does (never run so far; note whether macOS asks for permission to control the system, and what happens when another app has an unsaved document); Quit When Done quits after the countdown; add two tracker addresses in Settings › Torrents › Extra Trackers and open a public torrent's Trackers tab; paste `https://example.com/f[01-03].bin` in Add Links and press Expand Pattern in Turkish and Romanian too; set Resume Later 1 minute ahead on paused transfers, also across a relaunch; add a link from a site that refuses downloads without its page as Referer, with the source page filled in.
    - **Depends on:** none open
    - **Depends on:** none open
    - **Depends on:** none open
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

