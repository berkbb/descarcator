# Reflexion Memory Log — Self-Correction & Episodic Memory

> **Memory Category:** Google DeepMind Reflexion Asset (Episodic Memory & Self-Correction)
> **Scope:** Non-obvious root causes and verified lessons discovered while building Descarcator 1.0 (2026-10-24).

---

## Episode 1: aria2 `--continue=true` Appends to Unrelated Files
- **Context:** A second download of the same URL "completed" instantly instead of being saved under a new name.
- **Root Cause:** With `continue=true`, aria2 resumes any same-named file even without a `.aria2` control file; a smaller unrelated file would be extended with the server's remaining bytes.
- **Guardrail:** `continue=false` (aria2 still resumes its own downloads through the control file); `LiveEngineTests` expects `sample.1.bin` next to `sample.bin`.

## Episode 2: Re-entrant Refresh Started rclone Jobs Twice
- **Context:** rclone downloads failed with `couldn't copy … .partial: errno -1`.
- **Root Cause:** The periodic refresh and explicit `refresh()` calls interleaved at `await` points on the main actor; both saw the same queued record and started two copies to the same destination.
- **Guardrail:** `refreshInFlight` single-flight guard; queued rclone records are marked active before `RcloneSpec.start` is awaited; job results are applied only if the record still points at the same job.

## Episode 3: rclone Bandwidth Format
- **Root Cause:** `core/bwlimit` expects `UP:DOWN` (not `DOWN|UP`), and a number without a suffix means KiB/s.
- **Guardrail:** `RcloneClient.bandwidthRate` sends `"<bytes>B"` or `off` in `UP:DOWN` order; `bandwidthRates` test.

## Episode 4: Local Clones Ignore Limits and Collide on Resume
- **Root Cause:** rclone clones local→local copies on APFS; clones finish instantly, ignore bandwidth limits, and a restarted copy could fail against the partial clone of a stopped job.
- **Guardrail:** `rclone rcd --local-no-clone`; pausing waits until the stopped job reports `finished` (`stopRcloneJob`).

## Episode 5: Launch Services Writes an Empty Agent Name Outside the Bundle
- **Context:** The quarantine value written through `URLResourceValues.quarantineProperties` from a test process has an empty agent field.
- **Root Cause:** Launch Services takes the agent from the calling bundle, not from `kLSQuarantineAgentNameKey`.
- **Guardrail:** Tests assert that the attribute exists (`00…` flags), not the agent name.

## Episode 6: Test Bundles Have No Localization Tables
- **Root Cause:** `Bundle.main` in `swift test` is the test runner, so `AppSettings` showed raw keys in snapshots and error texts.
- **Guardrail:** App test fixtures pass `Bundle(url: packageRoot/Resources)`.

## Episode 7: Off-Screen Rendering Artifacts
- **Context:** Snapshots showed a large gap under the first transfer row, black sidebar selection and plain glass buttons.
- **Root Cause:** Rendering artifacts of `NSHostingView` in an off-screen window before automatic row heights settle.
- **Guardrail:** Several layout passes settle the rows; judge layout from settled renders, not the first pass (`rules/ui_rules.md` §2).

## Episode 8: Transmission Defaults Point Partial Files at `~/Downloads`
- **Root Cause:** A fresh `settings.json` has `incomplete-dir` = `~/Downloads`.
- **Guardrail:** `incomplete-dir-enabled=false` is forced on every launch; partial files stay in the chosen folder with `.part`.

## Episode 9: `security -w` Prints Some Passwords as Hex
- **Context:** A Keychain password with Turkish letters read back as `c3a7c49fc4b1c59f` instead of the typed text.
- **Root Cause:** `security find-generic-password -w` prints the password data as hex when it is not printable ASCII (non-ASCII letters, tabs); rclone's `--password-command` would then use the hex string as the password.
- **Guardrail:** Generated passwords are base64url; passwords typed in Settings must be printable ASCII (`RcloneKeychain.isUsablePassword`, `RcloneConfigError.unsupportedPassword`); `store` reads the value back and compares it.

## Episode 10: rclone's OAuth Wait Never Ends on Its Own
- **Context:** Over rc, the `config/update` call that starts a browser sign-in returns only when the browser sends a code.
- **Root Cause:** `oauthutil.configSetup` waits on the auth server without a timeout; a closed browser tab leaves the call pending and port 53682 bound.
- **Guardrail:** `RemoteSetup` stops the wait with `config/oauthstop` on Cancel and after `signInTimeout`, then deletes the half-made remote; tests cover success, cancel and timeout against a local fake provider.

## Episode 11: Swift Compiler Assertion on `try #require(x)()`
- **Context:** Calling an optional closure unwrapped with `#require` in one expression crashed `swift-frontend` (Swift 6.4, `recordArgumentList` assertion).
- **Guardrail:** Unwrap into a local first (`let action = try #require(alert.action); action()`).

## Episode 12: Pause and Quick Resume Deleted the New Partial File
- **Context:** `remoteBrowserListsDownloadsAndUploads` failed under the full parallel run with "chtimes …/buyuk.bin.<hex>.partial: no such file or directory"; it passed alone.
- **Root Cause:** rclone derives the partial name from the target and the source fingerprint (`copy.checkPartial`, crc32), so a restarted copy uses the same `.partial` name. `pause` marked the record paused before the stopped job had finished; a resume in between started the new job, and the old job's `removeFailedPartialCopy` then unlinked the new job's file.
- **Guardrail:** `stoppingRcloneTransfers` keeps a transfer out of `startQueuedRcloneTransfers` until its stopped job reports finished (`stopRcloneJob(_:for:)`, up to 30 s). `rclonePauseAndImmediateResumeKeepThePartialFile` reproduces the race (2 of 3 runs failed without the fix).

## Episode 13: A OneDrive Sign-In Left a Remote Without `drive_id`
- **Context:** Hands-on testing with a real OneDrive account left a remote that failed with "unable to get drive_id and drive_type".
- **Root Cause:** rclone saves the remote and its token before the drive type and drive are chosen. When a later step fails, rclone answers with `Option: null`, a non-empty `State` and an `Error` (its `ConfigError`: show the error, then continue at that state); `RcloneConfigStep.isFinished` only checked `Option == nil`, so the sheet reported success and kept the half-made remote. Reproduced offline: a `rcd` whose `HTTPS_PROXY` points at a closed loopback port makes every Google/Microsoft call fail at once.
- **Guardrail:** `isFinished` needs an empty state; `isJump` steps are continued with an empty result and their error is shown above the next question; a finished remote's root is listed once (`RemoteSetup.verify`) and removed if that fails. `unfinishedSignInsLeaveNoRemote` runs against such an offline `rcd`.

## Episode 14: A Crash Became a 100% CPU Hang
- **Context:** An exception during AppKit layout froze the app instead of crashing it; `sample` showed `+[NSApplication _crashOnException:]` → `_sigtramp` → `childProcessGuardSignalHandler` → `raise` → `_sigtramp` … and no crash report was written.
- **Root Cause:** The handler sent SIGTERM to the engines and re-raised the signal, relying on `SA_RESETHAND`. POSIX lets systems ignore `SA_RESETHAND` for SIGILL and SIGTRAP and macOS does, so the handler stayed installed: the re-raised SIGTRAP and the `brk` instruction re-executed on return kept calling it.
- **Guardrail:** `ChildProcessGuard.dieFromSignalHandler` restores `SIG_DFL` with `sigaction`, unblocks the signal with `pthread_sigmask`, raises it and falls back to `_exit(128 + signal)`; it never returns. `CrashHandlerTests` crashes a child process (exit tests) with `abort()`, `fatalError` (`brk`), a bad access, SIGTERM and a layout exception under `NSApplication`; before the fix the `brk` and AppKit cases hung until the probe's watchdog ended them.

## Episode 15: A Wrapped Notice Put the Main Window Into a Layout Loop
- **Context:** Selecting a Drive remote without `client_id` froze the app; the notice added above the remote browser was the only change.
- **Root Cause:** The notice's `Text` used `.fixedSize(horizontal: false, vertical: true)` in an `HStack` that grows with the window. Its height depends on the proposed width and becomes enormous when SwiftUI computes the minimum size, which feeds the window's minimum-size constraints; AppKit throws "more Update Constraints in Window passes than there are views". `ViewRenderTests` missed it: an `NSHostingView` in a plain window without the bridged toolbar laid out once and never hit the loop.
- **Guardrail:** Text that grows with the window wraps with a line limit and `.frame(maxWidth: .infinity, alignment: .leading)`, never vertical `fixedSize`; vertical `fixedSize` is only for fixed-width containers (the 560 pt sign-in sheet). `WindowLayoutTests` hosts `ContentView` in an `NSHostingController` with `sceneBridgingOptions = [.toolbars, .title]` in an offscreen but ordered-in window (so sheets attach), at several widths, inside exit tests; it fails on the old notice in every language.

## Episode 16: Pausing During the Start Call Left the rclone Job Running
- **Context:** The Disconnect test's "Pause and Disconnect" step failed about one run in three; the paused download's FTP connection stayed open for over a minute.
- **Root Cause:** `startQueuedRcloneTransfers` marks a record downloading before `spec.start` returns the job ID (to avoid double starts, episode 2). A pause in that window found no job to stop; when the start call returned, the job ID was written into the now-paused record and the job kept running, holding its connection until it finished plus rclone's idle timeout.
- **Guardrail:** After `spec.start` returns, a record that is no longer active gets its job stopped. The stop is registered synchronously in `stoppingRcloneTransfers`, so a quick resume cannot restart the transfer before the old job is gone (episode 12). Disconnect also treats starting, stopping and stop-timed-out (`lingeringJobs`) transfers as busy.

## Episode 17: `fscache/clear` Breaks Running Jobs
- **Context:** Choosing how Disconnect makes rclone close idle FTP connections.
- **Root Cause:** `fscache/clear` empties the whole backend cache and shuts the backends down. A copy running on another FTP remote then failed with "object not found".
- **Guardrail:** Drop only the remote's own entries through a config write: `config/unset` of a key that never exists (`dropCachedBackend`). Probes and `disconnectClosesOnlyThatRemotesConnections` count the server-side connections with `lsof`.
- **Also learned:** global backend flags such as `--ftp-idle-timeout` on `rcd` make rclone cache backends under a canonical name with a config suffix, and the per-remote drop then misses them (tried as an idle-timeout backstop; the first disconnect stopped closing anything). Keep backend defaults off the `rcd` command line.

## Episode 18: rclone Treats Same-Size Files as Identical on FTP
- **Context:** Probing rename and replace for the editing work order against `rclone serve ftp`.
- **Root Cause:** FTP reports no hashes and its modification times cannot be set (`Precision` 100 years), so rclone's equality check uses size alone. `operations/movefile` from `new.php` onto an existing same-size `old.php` deleted `new.php` and left `old.php` unchanged; `operations/copyfile` skipped a same-size edited file, so a confirmed upload replacing such a file did nothing.
- **Guardrail:** Confirmed replacements send `_config: {"IgnoreTimes": true}`; moves and copies go only to a free name (`operations/stat` first, `RemoteFileError.exists`); a confirmed rename onto a file first moves that file into `.descarcator-versions`. `RemoteFileLiveTests` and `remoteItemsAreRenamedMovedDuplicatedAndDraggedOut` reproduce both cases.

## Episode 19: `FileHandle.read(upToCount:)` Returns nil at the End of a File
- **Context:** Saves in the editing session test never triggered an upload.
- **Root Cause:** The digest loop treated `nil` from `read(upToCount:)` as an error, but it means end of file, so every digest was nil and every change looked "unreadable".
- **Guardrail:** `FileDigest.sha256` loops `while let chunk = try handle.read(upToCount:), !chunk.isEmpty` and fails only on a thrown error; `RemoteEditingTests.digestsReadWholeFiles` checks known SHA-256 values.

## Episode 20: SwiftUI Table Cells Do Not Inherit the Observable Model
- **Context:** The inline rename field (a view with `@Environment(AppModel.self)`) crashed the window with "No Observable object of type AppModel found" as soon as it appeared in a `Table` cell; only the new `WindowLayoutTests` scenario caught it.
- **Root Cause:** On macOS 26 a SwiftUI `Table` is an `NSOutlineView` subclass whose cells are hosted separately; environment objects set on the window's root view do not reach views created inside the cells.
- **Guardrail:** Views inside table cells get the model as a parameter (`RenameField(entry:model:)`). The AppKit table has no accessibility identifier from SwiftUI either, so `RemoteDragOut` finds it by its column titles; `WindowLayoutTests` fails (exit 5) if it cannot.

## Episode 21: Copying a Quarantined File to an NFS Volume Left an Empty File
- **Context:** Probing `rclone nfsmount` for Finder volumes (item 44): `cp` of a downloaded file into the volume failed with "fcopyfile failed: Operation not permitted" and left a 0-byte file; `xattr -w` on the volume failed the same way.
- **Root Cause:** macOS stores extended attributes on NFSv3 in AppleDouble `._` files and locks them first. Without `locallocks` the NFS client sends the lock to the server, rclone's NFS server has no lock manager, and the attribute write fails with EPERM, which makes `copyfile` give up after creating the file.
- **Guardrail:** `-o locallocks` on every volume (`RcloneMountCommand`); `LiveMountTests.mountWritesReadsCopiesWithAttributesAndUnmounts` copies a quarantined file with `cp` and checks `nfsstat -m`. The `._` sidecars are uploaded; rclone's `--noappledouble` only works for FUSE mounts, so the Settings note says so.

## Episode 22: The Kernel Unmounted a Slow but Working Volume
- **Context:** Considering `-o soft` / `-o deadtimeout` so that a dead NFS volume would clear itself.
- **Root Cause:** with `deadtimeout=10` and a server limited to 25 kB/s, a read waited for rclone, the mount was marked unresponsive and the kernel force-unmounted the live volume after about 45 s ("Device not configured"); rclone did not notice and kept running.
- **Guardrail:** hard mounts without `soft` or `deadtimeout`; the app force-unmounts its own dead volumes (on unexpected exit and at launch). `MountModelTests.mountArgumentsStayLocalAndCarryNoSecret` and the live test reject both options.

## Episode 23: A Dead NFS Volume Hung Finder
- **Context:** After SIGKILL of a mount's rclone, `ls` on the mount point blocked for 95 s, and Finder and SystemUIServer sat in uninterruptible waits until `umount -f` removed the mount.
- **Root Cause:** hard NFS mounts wait for the server forever; any `stat` of the mount point (including `realpath`, `FileManager.fileExists`, `mkdir -p`) hangs the calling thread.
- **Guardrail:** mounts are found only with `getfsstat(MNT_NOWAIT)` (`MountTable`); `MountPaths.canonical` resolves only the parent folder; unmounting runs `umount -f` and `diskutil unmount force` in child processes with time limits (`MountRecovery`); before reusing a mount folder the table is checked and a dead mount is removed first. Tests mount with `-o nobrowse` so Finder never sees test volumes, and `staleMountIsRecoveredWithinTheTimeLimit` never touches the dead mount.

## Episode 24: A Modal Panel Opened Inside a Task Never Closed
- **Context:** The quit-uploads window was first shown with `NSApp.runModal(for:)` from the task that handles `applicationShouldTerminate`; a probe hung with the panel open: neither the polling task's `stopModal` nor a `DispatchQueue.main.asyncAfter` timer ever ran.
- **Root Cause:** a main-actor task runs as a block on GCD's main queue, and GCD does not drain the main queue re-entrantly; the nested modal run loop therefore runs no other main-actor job.
- **Guardrail:** `QuitUploadsPanel.run` starts the modal session from `RunLoop.main.perform(inModes: [.default, .modalPanel])` and returns through a continuation; a probe confirmed it works inside `.terminateLater`. `NSApp.terminate` itself must not be called from a GCD block (the existing quit flow already depends on that).

## Episode 25: `NSApp` Is Nil in Model Tests
- **Context:** `openRemote` (history, restored workspace) called `presentMainWindow`, and the test process crashed with "Unexpectedly found nil while implicitly unwrapping an Optional value"; the crashed runs left two `rclone rcd` processes orphaned (test processes have no crash handlers).
- **Guardrail:** `presentMainWindow` returns when `NSApp` is nil. After a crashed test run, check `pgrep -fl <worktree>/Vendor` and stop leftovers.

## Episode 26: Every Filter Showed the Welcome Screen
- **Context:** "The list doesn't respond when a filter is clicked" (user, 2026-10-25).
- **Root Cause:** `ContentView` chose the Welcome screen from `model.transfers.isEmpty`, independent of the selected filter. With no transfers, Active, Seeding, Paused, Completed and Failed all showed the same Welcome screen; only the sidebar highlight changed. With transfers, an empty filter showed a generic "No transfers here." and an unmatched search looked the same.
- **Guardrail:** `AppModel.transferListEmptyState` decides: `welcome` only for All, otherwise the filter's own state, or `search`. `sidebarFiltersChangeTheContentWhenClicked` selects each filter through the sidebar's `NSTableView` and requires the selection, the highlight and the drawn detail area to change; with the old condition it fails (exit 13). Synthesized mouse events do not work there: the test process is not the active app, so the offscreen window never becomes key and the first click is spent on activation; `selectRowIndexes` drives the same SwiftUI binding as a click.

## Episode 27: The Details Inspector Below ~960 pt Loops AppKit's Layout
- **Context:** Laying out the transfer rows with the inspector open at the existing seven widths.
- **Root Cause:** With the inspector open the split view needs about 954 pt (sidebar, detail and inspector minimums), but the window's minimum stays at the root view's 860 pt. Setting the window to 860–940 pt then throws "more Update Constraints in Window passes than there are views" — also with no transfers (Welcome screen) and with the original rows, so it predates the row buttons. Opening the inspector at 860 pt does not loop.
- **Guardrail:** fixed by episode 32 (the 954 pt are 2 × sidebar + status bar + the current Details width, not the column minimums, and "opening at 860 pt does not loop" was an artifact of the offscreen window, see there). Measure view minimums with `NSHostingController.sizeThatFits(in:)` at width 1 before blaming a view: the rows, list, status bar and Welcome screen need at most 185 pt.

## Episode 28: rclone's `job/list` Counts Itself
- **Context:** Checking that a stopped rclone transfer left no job running.
- **Root Cause:** every rc call is a job, so `runningIds` from `job/list` always contains the `job/list` call itself.
- **Guardrail:** tests check `core/stats` → `transferring` (empty when no file is copied) and poll, because `stopRcloneJob` finishes asynchronously after the record already shows Stopped.

## Episode 29: A Refresh in Flight Could Revive a Removed Transfer
- **Context:** Making Remove one click away on every row.
- **Root Cause:** `merge` created a record for any live engine transfer. A refresh that read aria2 before a removal and merged after it brought the transfer back; the next refresh no longer found it in aria2 and marked it failed ("missing in engine"). Stop had the same race in the other direction (live status overwriting `stopped`).
- **Guardrail:** `remove` records the ids in `removedTransfers` before awaiting the engine and `stop` writes `stopped` first; `merge` skips both (`insertRecord` clears an id that is added again).

## Episode 30: A Running Upload Was Reported as Failed
- **Context:** Hands-on test (2026-10-25): `test.rtf` saved with TextEdit on the mounted OneDrive connection `test1-omnedrive` raised the notification "Upload failed: test1-omnedrive / test.rtf (rclone keeps retrying)" 6 s after the save; the user ejected the volume, yet `test.rtf` (391 bytes) and `._test.rtf` were on OneDrive and the volume cache marked both clean. The unified log showed three notifications: mounted (14:15:31), the false failure (14:16:16, about 1.4 s into the uploads that started after the 5 s write-back) and the eject (14:16:31).
- **Root Cause:** `VFSQueueItem.hasFailed` was `tries > 0`, but rclone's write-back queue increments `tries` when an attempt **starts**, and also counts attempts it cancels ("upload canceled" when the file is written again or renamed during the upload, which NSDocument safe saves and slow NFS writes cause). Any upload still running at a refresh was reported; local test backends upload in milliseconds, so no test saw it. The reason line came from `core/stats` `lastError`, which is global and keeps "context canceled" after the retried upload succeeds.
- **Guardrail:** failures are read from `delay` (doubles per failed attempt, returns to the write-back delay after a cancel) and reported after `VFSQueueItem.reportedFailureAttempts` (3) in a row, once per file; the reason is the file's own "failed to upload try #N" line from the mount's output (`MountUploadLog`). `runningAndRestartedUploadsAreNotReportedAsFailed` slows the volume's uploads through its own rc (`core/bwlimit`; a throttled FTP server made every NFS write slow too) and renames the file mid-upload; it and `repeatedUploadFailuresAreReportedOnceNamingTheFile` (`rclone serve ftp --read-only`) failed with the old rule.

## Episode 31: Metadata Files Are Held in the Queue, Never Deleted
- **Context:** The user decided (2026-10-25) that `._*`, `.DS_Store` and other macOS metadata, and `$*` / `~$*` lock copies must never be uploaded from a volume; every other `.` name only with an opt-in switch (web hosting needs `.htaccess`, `.well-known/`, `.user.ini`, `.env`).
- **Root Cause:** nfsmount offers no way to skip them: `--noappledouble`, `--noapplexattr` and `--exclude` work only for FUSE mounts or not at all, `-o noappledouble` never reaches the mount, and the only `vfs/*` rc calls are refresh, forget, poll-interval, list, stats, queue and queue-set-expiry. Unlinking queued files through the mount was rejected: NSDocument's safe save writes inside a temporary folder and renames, deleting a file that is still open makes the NFS client silly-rename it to `.nfs…`, and unlinking a `._` file that exists on the server deletes the server copy.
- **Guardrail:** `VolumeUploadFilter` is the single source of names; `RcloneMount` polls `vfs/queue` every 0.5 s from process start and holds blocked items with `vfs/queue-set-expiry` (ten years; renewed because rclone resets the expiry on every write or rename), releases allowed items it held, and `uploads()` leaves held items out of counts, failures and the quit wait. `--vfs-write-back 10s` gives the poll room. `metadataNamesNeverReachTheServer` (core, local alias) and `metadataNamesStayOffTheServerAndDotFilesFollowTheSetting` (app) fail without the hold; held items survive a remount without uploading. The "." switch is pushed to running mounts at once (`AppModel.applyVolumeUploadFilter`): leaving it to the next refresh let a `.env` written right after turning it on upload in a loaded full test run (`refresh()` returns at once while another refresh is in flight).

## Episode 32: SwiftUI Counts the Sidebar Twice When the Detail Column Has an Inspector
- **Context:** Roadmap item 58 (episode 27): the main window with Details open threw "more Update Constraints in Window passes than there are views" at 860–940 pt.
- **Root Cause (measured, `NSSplitView` arranged subviews and the `NSHostingView` minimum-width constraints in the offscreen window):** on macOS 26 the detail column extends under the floating sidebar and the content under the inspector, so each `NSHostingView` minimum includes its safe-area insets. The content's hosting view asks for content + sidebar + **current** inspector width (182.5 + 230 + 320 = 732.5 pt with the Welcome screen), and the `NavigationSplitView` detail column's hosting view adds the sidebar again (962.5 pt = 2 × 230 + 182.5 + 320; with transfer rows the status bar's 174 pt sets the content minimum, hence episode 27's 954 pt). Neither the toolbar nor the search field is involved (removing both changed nothing); without `.inspector` the sidebar is counted once (412.5 pt); moving `.inspector` onto the `NavigationSplitView` counts the inspector twice instead (1052.5 pt). Because the requirement follows the current column widths, dragging the sidebar to 320 pt in the default 1120 pt window, or Details to 460 pt in a 1000 pt window, crashed the same way in the offscreen window (set with `NSSplitView.setPosition`; a mouse drag in the real app was not tested), and with both at their widest the window needed 1282.5 pt. The window minimum (860 pt, from SwiftUI) never included any of this. Opening Details at 860 pt only looked safe: in the offscreen window the open animation never finishes (no screen, no display link) and an unanimated open makes AppKit grow the window first (by 551 pt).
- **Guardrail:** `MainWindowLayout` is the single source of the window minimum and the column limits. The detail content reports only `contentMinWidth` = 40 pt to AppKit (`.frame(minWidth:maxWidth:)` after `.safeAreaInset`, before `.inspector`), so AppKit needs 2 × sidebar + 40 + inspector, and the limits (sidebar 200–240, Details 270–330) keep that at most 850 ≤ 860 pt for any column widths and any window frame, including frames set with `setFrame` (state restoration), which ignore `minSize`; at 860 pt the content keeps 290 pt (it needs about 185). Reporting 0 (or anything below about 20 pt; measured cliff between 17 and 20 pt) is not safe: after a window jump of a few hundred points (1800 → 1300 pt) with Details open, the list's `NSTableView` kept its old width, so its rows ran under Details. `WindowLayoutTests.inspectorNeverLoopsTheWindowLayout` (Details opened at 860 pt without animation, an 860 pt frame restored with Details open, dividers dragged past their limits) and the inspector rows at every width fail before the fix with SIGABRT; the first row must lie inside the list's visible area (code 9) and left of Details (code 18), which also fails with a 0 pt content minimum; `columnLimitsLeaveRoomForTheContent` checks the arithmetic and that every transfer-side view fits the narrowest content area. Keep `widestColumnsRequirement <= minWidth` when changing any of these values.

## Episode 33: `security` Reads the Keychain File Itself
- **Context:** Designing rclone's sandbox (item 1): the deny list contains `~/Library/Keychains`, but `--password-command` runs `/usr/bin/security` inside rclone's sandbox.
- **Root Cause:** `security find-generic-password` opens the keychain database in its own process and only asks securityd (`com.apple.SecurityServer`) to decrypt; with the folder denied it exits 44 as if the item did not exist. Denying the securityd lookup also gives 44.
- **Guardrail:** rclone's and the volumes' profiles allow reading exactly the keychain files from `RcloneKeychain.keychainFiles()` (the given keychain, else the default keychain and `login.keychain-db`); the rest of the folder stays closed. `EngineSandboxLiveTests` puts a temporary keychain in a fake `<home>/Library/Keychains/` and proves both directions.

## Episode 34: A Blocked Password Command Left rcd Running With No Remotes
- **Context:** The live test expected `rclone rcd` to fail without the keychain exception; it started and answered `core/version`.
- **Root Cause:** rcd opens an encrypted configuration lazily; the failure ("password command failed: exit status 44") appeared only in `config/dump`, and the app's `refreshRemotes` (`try?`) would have shown an empty connection list without any error.
- **Guardrail:** `RcloneService.start` calls `config/dump` once when a password command is set and throws `EngineError.sandboxFailed` (sandboxed) or `launchFailed`; the app then offers Run Without Sandbox.

## Episode 35: A Sandboxed rclone Left a Dead Volume Behind
- **Context:** `busyVolumeIsOnlyForcedOnRequest` hung until its 10-minute limit; `mount` showed the volume, no rclone was running.
- **Root Cause:** on SIGTERM rclone unmounts a busy volume with `umount` and then `/usr/sbin/diskutil unmount force`; the sandbox log showed `deny(1) process-exec* /usr/sbin/diskutil`, rclone exited and the NFS mount stayed dead (the test's open file handle then blocked).
- **Guardrail:** `diskutil` is not allowed (it can erase disks); `RcloneMount.unmount(force: true)` runs `MountRecovery.forceUnmount` from the app before stopping rclone. After a test run hangs on a volume, `umount -f` the leftover mount point.

## Episode 36: aria2 Could Not Create the Chosen Folder
- **Context:** A paused aria2 download into a new folder never finished after the restart that granted the folder.
- **Root Cause:** the folder's parent did not exist; aria2 creates missing parents, which is a write outside its grants. The RPC error message was only "Download aborted." (error code 16).
- **Guardrail:** `prepareFolderAccess` creates the chosen folder in the app before granting it; tests check aria2's `errorCode` (16), not the message.

## Episode 37: Sandbox Rules That Compile but Do Nothing
- **Context:** Hardening ideas for the profiles: only loopback listeners for aria2 and rclone, no signals to other processes.
- **Root Cause:** `(deny network-bind)` + `(allow network-bind (local ip "localhost:*"))` still let rclone listen on `0.0.0.0`, and `(deny signal (target others))` still allowed `kill -0` of another process; both compile without complaint.
- **Guardrail:** only rules whose effect was observed on this Mac are shipped (each documented in `EngineSandbox.swift` and the domain wiki); `EngineSandboxKernelTests` checks the generated profile against the kernel, not just its text.

## Episode 38: A Sandbox Restart Racing the Shutdown Orphaned rcd
- **Context:** After a full `swift test` run two `rclone rcd` processes of app fixtures were still running with launchd as parent.
- **Root Cause:** a configuration change (`FileChangeWatcher` → `refreshRemotes` → `reconcileSandboxGrants`) restarted rcd while the fixture's cleanup was stopping the engines: the restart's `startEngine` began after `prepareForTermination` had already stopped rclone, so nobody stopped the new process. Two reconciles could also both pass the idle check (each awaits it) and start rcd twice; the services' actors are re-entrant, so the first started process was overwritten.
- **Guardrail:** `startEngine` does nothing while terminating and stops an engine that finished starting after termination began; `restartForSandbox` claims `sandboxRestarts` atomically (`insert(_:).inserted`) and never runs while terminating; `EngineProcess.replace` stops a process that a concurrent start of the same service replaced. After a test run, `pgrep -fl "<worktree>/Vendor"` must print nothing.

## Episode 39: Verifying Existing Data Looked Like a Download
- **Context:** `torrentLifecycleThroughTheModel` failed whenever it ran next to `ViewRenderTests` on the sandbox branch and passed alone; main passed in the same pairing. The torrent's existing `seed.bin` had been quarantined.
- **Root Cause:** `TransferRecord.update` set `sawIncomplete` for every status that is not done, including Transmission's verification (`checking`, about 20 ms for the test file, measured with and without the sandbox). The sandbox changed only the interleaving: `add()`'s own refresh now ran while the torrent was still being verified, instead of being skipped because another refresh was in flight.
- **Guardrail:** `checking` no longer counts as incomplete; `Transfer.receivedBytes` (Transmission `downloadedEver`) > 0 always does, so data that came from peers is quarantined even when it finished between two refreshes. `updateKeepsCompletionAndTracksIncompleteness` covers both cases. When a test fails only in the suite, compare with main in the same pairing before calling it load.

## Episode 40: The Local FTP Test Server Crashed During Folder Renames
- **Context:** `remoteItemsAreRenamedMovedDuplicatedAndDraggedOut` failed about one run in four (3/15 on `75f02c0`, also at low load): after `rename(css, to: "stil")` the browser never showed the new listing. A stale-listing race in `reloadBrowser` was suspected.
- **Root Cause:** not the app. Logging showed the rename failing with `DirMove Rename("public_html/css","public_html/stil") failed: EOF`, the reload after it with `error in ListJSON: EOF` (empty list, error shown, no further reload), and the test's `rclone serve ftp` process dead with `fatal error: concurrent map iteration and map write` in `vfs.(*Dir).ForgetAll` ← `cacheCleanup` (6/6 failures). With `--dir-cache-time 0s`, rclone v1.75.2's VFS resets each folder's cleanup timer to 0 on every read, so cleanups run right after every listing and iterate the folder's item map; `Dir.rename` writes the *parent's* map holding only the renamed folder's lock. The rename is done on disk before the crash. File renames take the parent lock and are safe. Reproduced without the app (the test's rc call sequence, fresh `serve ftp` + `rcd` per round): 4/30 and 6/30 crashes with `0s`, 0/40 with `1h`. rcd has no listing cache for `operations/list` (only `fscache`, the backend object cache).
- **Guardrail:** test FTP servers that rename or move folders use `keepsFolderCache: true` (`Fixture.serveFTP`, `hosting`, `RemoteFileLiveTests.FTPFixture`): `--dir-cache-time 1h` plus the server's own authenticated rc, and the test calls `forgetFTPFolderCaches()` / `forgetFolderCache()` (`vfs/forget`) after writing to the served folder behind the server's back, never while a folder rename runs. A missing forget then fails every time instead of sometimes. When a test server stops answering, check `EngineProcess.isRunning` and `outputTail` before blaming the app.
- **Also fixed:** `reloadBrowser` had a real (separate) race: overlapping listings applied in completion order, so an older one could replace a newer result and clear `isLoading` early. Only the newest listing (`browserListing`) is applied now, and the state is read after `await rclone.client`. `olderBrowserListingsNeverReplaceNewerOnes` holds listings through `AppModel.listFolder` and fails without the check.
- **User impact:** the browser talks to users' own servers through rcd (no VFS), so the crash cannot happen there. Finder volumes use the same VFS with the default 5 min cache; the cleanup fires only 10 min after a folder's last read and any access re-reads it first, so a folder rename would need to coincide with it within microseconds.

## Episode 41: Transmission Renamed the User's Changed File to `.part`
- **Context:** Item 5, "Start seeding when created": a test changed one byte of the source after the torrent was created and expected the paused torrent to stay paused with the file untouched. Reading the file failed: it no longer existed.
- **Root Cause:** the folder held only `değişen.bin.part`. Transmission verifies existing data on `torrent-add` and `torrent-verify`, and with `rename-partial-files` (on) it renames the files of an incomplete torrent to `.part`, even while the torrent is paused. Starting it would also have written pieces from peers into the user's changed file. The same happens when a `.torrent` is added into a folder that holds different files with the same names (standard Transmission behaviour for every add path).
- **Guardrail:** seeding compares a size and modification-date snapshot of the source taken before `transmission-create` runs with one taken just before `torrent-add` (`SourceSnapshot`); a change means the torrent is only saved. After the add, the app calls `torrent-verify` and starts the torrent only when it left the check with `leftUntilDone == 0` and no error; otherwise the torrent is removed (`delete-local-data: false`) and `restorePartialNames` moves `<name>.part` back when `<name>` is free. `CreateTorrentAppTests.changedDataIsNeverSeeded` covers both paths.

## Episode 42: Passkeys Stay Off the Command Line by Rewriting the Finished File
- **Context:** Item 5 needs tracker URLs in created torrents; private trackers put a passkey in the URL, and command lines are visible to other users of the Mac through `ps` (invariant 4).
- **Root Cause:** `transmission-create` only takes trackers and the comment as `-t`/`-c` arguments, and it refuses `-p` without a tracker. `announce`, `announce-list` and `comment` are top-level keys, while the private flag is inside the info dictionary.
- **Guardrail:** the tool gets `-p -t http://127.0.0.1/descarcator-placeholder` for private torrents and no tracker otherwise; `TorrentMetainfo.rewritingTopLevel` replaces the top-level keys (sorted bencode keys) and copies the info dictionary byte range unchanged, so the info hash stays the same. `argumentsCarryNoTrackersOrComment` and `rewritingKeepsTheInfoHash` check both; the live test reads the tracker back from the daemon.

## Episode 43: transmission-create Replaces Its Output Silently
- **Context:** Choosing where to save a created torrent.
- **Root Cause:** the tool writes `<file>.tmp.XXXXXX` and renames it onto `-o <file>`; an existing file is replaced without a question. Letting it write to the user's chosen path would also have needed write access outside a private folder in its profile.
- **Guardrail:** the tool writes only into a new `<support>/torrent-creation/<uuid>/` folder (its profile allows exactly the target and the `.tmp.` regex); the app writes the result to the chosen path with `.withoutOverwriting` after a confirmed replacement moved the old file to the Trash (`saveCreatedTorrent`, the injectable `moveToTrash` in tests). The staging folder is removed after every run and is private to every engine.

## Episode 44: Empty File Lists and Inherited Speed Limits in `torrent-set`
- **Context:** Items 4 and 13: unchecking files and per-torrent limits.
- **Root Cause:** an empty `files-wanted` or `files-unwanted` array means "all files" in Transmission's RPC, so unchecking the last chosen file by sending the remaining (empty) wanted list would have selected everything again. New torrents inherit the session's speed limit value: while the session is unlimited the app writes 1 KB/s there, so turning on a torrent's limit showed 1 KB/s, and a 0 KB/s limit stalls a torrent completely.
- **Guardrail:** `TorrentFileChoice.arguments` never emits an empty list and `setFiles` refuses to uncheck the last chosen file (`fileChoiceNeverSendsEmptyLists`); `TorrentOptions.clamped` keeps limits at 1 KB/s or more and turning a limit on suggests `suggestedSpeedLimitKB` (100). The live test changes the file choice while a throttled local seeder is still sending, so the choice really matters.

## Episode 45: Unbounded Exit Tests Pushed Every Layout Child Past Its Watchdog
- **Context:** Group 6 added the torrent inspector tabs, the add-torrent window and the Create Torrent window to `WindowLayoutTests`. The full suite then failed with 113 to 123 watchdog exits (97) spread over every layout test, in the package run and with `--filter WindowLayoutTests` alone, three times in a row; main's same suite passed twice in a row on the same machine at the same time (about 65 s).
- **Root Cause:** each `@Test(arguments:)` case starts its `#expect(processExitsWith:)` child at once, so the suite ran well over a hundred AppKit child processes concurrently (1-minute load averages above 400). Main's children already finished close to the 60 s watchdog; the new cases added enough CPU work that every child crossed it. Not machine load from outside the suite: idle machine, same result.
- **Guardrail:** every layout exit test takes a slot from `LayoutProcessSlots` (at most `activeProcessorCount` children at a time) before starting its child; the 60 s watchdog is unchanged and now measures one child's own work. The new sheet and tab tests also run one child per language that tries every height and state (`WindowLayoutHarness.firstFailure` names the failing case). The suite passed in 97 s. When adding layout cases, wrap them the same way; when 97 appears everywhere at once, compare with main in the same run before blaming load.

## Episode 46: Adding a Torrent Renamed and Overwrote the User's Same-Named Files
- **Context:** Episode 41 showed Transmission renaming a changed file to `.part`; the Create Torrent seeding flow was guarded, but every other add path (the add window, direct adds with the window off, Add Links with `.torrent` files and URLs, magnets, info hashes) added the torrent straight into the user's folder.
- **Root Cause:** Transmission 4.1.4 checks whatever it finds at the torrent's paths as soon as the torrent is added, paused or not, and renames an incomplete file to `<name>.part`; a running torrent then writes peers' pieces into it. A magnet does the same the moment its metadata arrives. Probed against the bundled daemon (now `TorrentLiveTests.transmissionTouchesSameNamedFilesUnlessAddedElsewhere`): `torrent-rename-path` also renames the file on disk at the old path (it would have moved the user's file to `name 2`), a paused magnet fetches no metadata, and `torrent-stop` is deferred, so a `torrent-start` sent right after it is undone (the first version of the staging test stayed stopped).
- **`rename-partial-files` ruled out:** with it off the user's file keeps its name, but a started torrent still overwrites its content byte for byte (verified to completion). It would also hide partial downloads from the user. The setting stays on.
- **Guardrail:** `AppModel.addTorrentChecked` adds every torrent into `<transmission state>/adding/<uuid>`, a folder that does not exist and that Transmission creates only if a magnet receives data. Once the file list is known, `performNameCheck` stops the torrent (`stopAndWait`), compares the top-level item and every file path (also with `.part`) with the destination (`TorrentNames.conflict`), renames the torrent there if needed (keep both is the default, the same as server transfers), moves it with `torrent-set-location` `move: false`, discards and re-verifies any staged data, and only then starts it. Use existing data and replace (Trash first, second confirmation) are explicit choices in the add window; direct adds and Add Links keep both and say so, because a question cannot block a batch or a magnet whose metadata arrives later. Duplicates are never touched or rechecked. Records waiting in staging keep their destination, are not marked incomplete or finished there, survive a relaunch, and unused staging folders are removed at launch. Tests that seed existing data now choose use existing data (`addSeeding`), as a user must.

## Episode 47: Transmission's Own Random Peer Port Is Lost on the Next Settings Change
- **Context:** Item 17, "a random port on every launch". The first version wrote `peer-port-random-on-start: true` and left `peer-port` out of `session-set`; the live test saw the random port (59838) change to 51413 after the app sent µTP and peer limits.
- **Root Cause:** Transmission 4.1.4 picks the random port only for the socket it binds at start (`setSettings(force)` → `randomPort()`) and keeps `settings_.peer_port` as configured. The µTP, DHT, LPD and peer-port setters copy `settings_` and call `setSettings(…, false)`, which compares `settings_.peer_port` with the bound port and rebinds. Sending the bound port back does not help: `tr_sessionSetPeerPort` returns early when the port equals the bound one, so `settings_.peer_port` never changes (session.cc 841, 1067).
- **Guardrail:** `peer-port-random-on-start` is written as `false` in settings.json; the app picks a free port (`PeerPort.random`, 49152–65535, TCP and UDP on all addresses) when it starts Transmission, keeps it in `activePeerPort` for the whole app session (sandbox restarts reuse it) and always sends it as `peer-port`. `TorrentLiveTests.peerPortAndLimitsReachTheDaemon` changes µTP and checks the port stays.

## Episode 48: Transmission's `incomplete-dir` Touches Same-Named Files Twice
- **Context:** Item 22, a separate folder for unfinished downloads, with the staged add flow of episode 46.
- **Root Cause:** with `incomplete-dir` on, `tr_torrent::find_file` searches the download folder and then the incomplete folder for every torrent, so a paused add into the private staging folder verified a different same-named file in the incomplete folder and renamed it to `.part` (now `TorrentLiveTests.transmissionIncompleteDirTouchesSameNamedFiles`). On completion Transmission calls `set_location(download_dir, move: true)`, the `rename(2)`-based move that replaces a same-named file at the target (`movingDataOverwritesSameNamedFilesAtTheTarget`). The staging folder cannot protect the incomplete folder because it is session-wide.
- **Guardrail:** Transmission's `incomplete-dir-enabled` stays false. The app places each torrent in its own folder for unfinished downloads after checking names there and at the destination, records the destination in `TransferRecord.finalDirectory`, and moves the finished torrent with the Move Data rules (target granted, names checked again, keep both). Quarantine and the finished notification wait for the move. The folder is off until the user picks one.

## Episode 49: Starting a Torrent at Its Ratio Limit Turns the Limit Off
- **Context:** Item 16's live test set a per-torrent ratio limit of 0 right after adding a torrent with existing data and waited 60 s for Transmission to stop it; it kept seeding.
- **Root Cause:** the torrent was still being verified when the limit arrived. When verification finished and the torrent started, `tr_torrent::start` found the limit already reached and switched `seedRatioMode` to unlimited ("Restarted manually -- disabling its seed ratio"; probed with a script against the bundled daemon). Limits are checked only in the rechoke pulse, about every 10 s.
- **Guardrail:** tests set seed limits while the torrent seeds. The same rule explains a user-visible behaviour: resuming a torrent that already reached its ratio seeds it without a ratio limit. "Remove from the list when seeding finishes" acts only on torrents seen unfinished in this session that then report `isFinished`.

## Episode 50: Moving a Torrent's Data Overwrites and Runs After the Reply
- **Context:** Item 15, Move Data To….
- **Root Cause:** `torrent-set-location` with `move: true` queues `set_location_in_session_thread`: the RPC returns at once, files are moved one by one with `rename(2)` (or `copyfile` `COPYFILE_ALL` and removal across volumes) and a same-named file at the target is replaced; `downloadDir` changes only when the move is done, a failure leaves a local error and stops the torrent, and the daemon does not answer RPC while it copies.
- **Guardrail:** `AppModel.moveTorrentData` grants the target first (a busy Transmission is never restarted; the user is told to retry), checks names with `TorrentNames.conflict`, renames the torrent to a name free in both folders for keep both (only when the item at its current path is its own verified data, or nothing is there) or moves the old item to the Trash after a second confirmation, then waits for `downloadDir` (up to an hour, tolerating unanswered calls) and reports local errors.

## Episode 51: Loopback Speed Limits Did Not Slow a Test Download
- **Context:** The first live test for the incomplete folder wrote a same-named file into the destination while a 300 KB torrent was still downloading from a local seeder limited to 40 KB/s (session limit), then 10 KB/s per torrent with µTP off on both daemons. Every attempt found the download already finished and moved before the first 200 ms poll.
- **Root Cause:** not traced. Transmission 4.1.4 has no exemption for local peers in `bandwidth.cc`/`peer-io.cc`, yet the limits did not slow 127.0.0.1 transfers in this setup; the existing tests that throttle the seeder only check progress, so they pass either way.
- **Guardrail:** live tests never depend on a download being slow. A state "during the download" is created deterministically: the torrent is added paused, the test changes the disk, then resumes it (`incompleteFolderHoldsDownloadsUntilTheyFinish`). Overwrite evidence comes from paths that do not need timing (`movingDataOverwritesSameNamedFilesAtTheTarget`).

## Episode 52: rclone's rc bisync Treats a Missing `maxDelete` as Zero Percent
- **Context:** Item 31. The first bisync probe over rc without `maxDelete` aborted a run that deleted one file of four: "Safety abort: too many deletes (>0%, 1 of 4)".
- **Root Cause:** the `rclone bisync` command defaults `--max-delete` to 50 %, but `sync/bisync` over rc builds its options from the call's parameters only, so a missing `maxDelete` is 0. The rc help does not list the parameter; the binary contains "maxDelete must be a percentage between 0 and 100".
- **Guardrail:** `SyncRun.call` always sends the pair's `maxDeletePercent` (default 50, 1–100) and never `force`; `runsCarryEverySafeguard` checks it, and the live test proves that 20 % stops a run without changing anything.

## Episode 53: bisync's Work File Name Came From the Resolved Paths
- **Context:** Item 31's first live test failed with "stat …/bisync/local{Qmlrs}__var_folders…_server-yerel_site.path1.lst: file name too long", although the pair's paths were "<short link>" and "yerel:site".
- **Root Cause:** bisync names its listings and lock from both paths as rclone resolves them: the app's `--local-no-clone` turns local roots into "local{Qmlrs}_<path>", and an `alias` remote resolves to its target's local path. Long temporary or project paths pass 255 bytes.
- **Guardrail:** path1 is a short symlink in rclone's state folder (`FolderSync.linkURL`; the local backend follows a symlinked root and keeps the link path in the name), and `prepareSyncFolders` measures the real name with `operations/fsinfo` (`sessionNameLength`) before every compare and run, refusing too long pairs with a clear message. Two-way live tests use a short test root (`shortFixture`); the one-way test proves the refusal.

## Episode 54: The First Baseline Ended "Out of Sync" After Doing Its Work
- **Context:** Probing `--resync` with a file of equal content but different modification times on both sides.
- **Root Cause:** rclone v1.75.2 copies and sets the modification time ("Updated modification time in destination"), then validates against listings that still hold the old time: "Modtime not equal in listing … path1 and path2 are out of sync, run --resync to recover". A second `--resync` succeeds and changes nothing.
- **Guardrail:** `finishSyncRun` requeues a failed baseline once when the failure is `outOfSyncAfterResync` (`SyncRun.retried`) and carries the first attempt's copies into the summary (`carriedCopies`); any other failure makes the pair wait for a new comparison. The baseline is still shown as a dry run first and never deletes; replaced server files go to `backupDir2`.

## Episode 55: Markers Placed on Every Run Would Defeat `--check-access`
- **Context:** The first version of `prepareSyncFolders` created missing `.descarcator-sync` markers before every run; the live test that removes the server's marker expected the run to stop.
- **Root Cause:** a missing marker is exactly the signal that a folder is empty or wrong (a remount, a renamed server folder); re-creating it would let bisync sync against that folder.
- **Guardrail:** markers are placed only while a baseline is being set up (`needsBaseline`), with `withoutOverwriting` locally and a `stat` first on the server; a `markerMissing` failure clears `hasBaseline`, so the pair runs again only after the user compares and confirms a new baseline.

## Episode 56: Quarantine by Path Flagged the User's Own Renamed File, and Two Runs Shared a Backup Folder
- **Context:** Item 31's two-way test checked that only files from the server get the quarantine flag, and counted backups per run.
- **Root Cause:** the local conflict copy (`name.local-conflict1.ext`) is the user's own file renamed by bisync; comparing snapshots by path called it new. The baseline and the next run started within the same second, so both used one backup folder ("yyyy-MM-dd HH.mm.ss") and the second summary counted the first run's backup.
- **Guardrail:** `LocalFolderSnapshot.changedFiles` ignores files whose inode, size and time match a file from before the run; backup folder names carry milliseconds. The rclone client is also fetched after `prepareFolderAccess`, which can restart rclone (a client captured before it answered "engine unreachable").

## Episode 57: A Sync's Log Is Only as Detailed as rcd's Log Level
- **Context:** Item 31 needed a per-file plan for the dry run and a summary for real runs.
- **Root Cause:** the `output` of a `sync/bisync` job is the log text at rcd's level (NOTICE in the app), with ANSI colour codes; `_config` `LogLevel` does not change it. Dry runs print every planned file at NOTICE, real runs only conflicts and renames; `core/transferred` keeps only 100 entries and has no direction.
- **Guardrail:** two-way plans are parsed from the dry run's NOTICE lines (colours stripped, direction from the section headers); one-way plans use `core/transferred` with counts from `core/stats`; run summaries use `core/stats` (each conflict is two renamed transfers), the conflict lines and a listing of this run's backup folders. Fixtures are the captured rclone v1.75.2 output, colour codes included.


## Episode 58: Loopback Speed Limits Do Work; the Tests Timed the Wrong Interval
- **Context:** Item 14 had to prove speed limits live; episode 51 had seen a 127.0.0.1 torrent download finish "before the first 200 ms poll" despite seeder limits.
- **Root Cause:** Not a local-peer exemption: Transmission 4.1.4 clamps every read and write against budgets refilled every 500 ms (`tr_bandwidth::allocate`, `clamp`), with no address check. Probes with two bundled daemons on 127.0.0.1 measured a 40 KB/s seeder session limit, a 50 KB/s leecher limit and the alternative limit, over TCP and µTP, all holding (300 KB in about 7.5 s after the first byte). What misleads tests: the seeder sends nothing to a new peer until its next rechoke (about 10 s after the connection), so a test that waits for "downloading" and then polls sees either a long idle wait or, without a limit, the whole small torrent inside one bandwidth pulse; `session-set`/`torrent-set` take KB/s while `TransmissionConfiguration.Settings` takes bytes/s; and rclone's token bucket refills up to 4 MiB while idle, so a small file after an idle period is never throttled. The original failing test was never committed, so its exact cause cannot be replayed.
- **Guardrail:** throttled transfers are timed from the first byte and asserted only from below (a slower machine can never make them pass wrongly): `SpeedModeLiveTests` (aria2 and rclone 600 KB at 100 KB/s at least 3 s, a Transmission leecher in alternative mode 400 KB at 40 KB/s at least 5 s after the first byte) plus each engine's reported option values (`getGlobalOption`, `session-get`, `core/bwlimit`). For rclone the limit is set right before the transfer.

## Episode 59: aria2 Writes RPC-Changed Options, Passwords Included, into aria2.session
- **Context:** Item 48 planned to pass aria2 proxy credentials over the authenticated RPC (`changeGlobalOption`), as the brief suggested.
- **Root Cause:** In aria2 1.37.0 `changeGlobalOption` makes the option local to the global option set; every `addUri` copies that set (`std::make_shared<Option>(*e->getOption())`) and `SessionSerializer::writeOption` writes all local input-file options of each download. A probe showed `http-proxy-passwd=…` in plain text in aria2.session (saved every 15 s), together with `max-tries` and `connect-timeout`; options from the configuration file live in a parent set and were not written. Copies also mean existing downloads never see later global changes.
- **Guardrail:** proxy, exceptions and timeouts go only into `aria2.conf`; the password is written there only while aria2 starts and removed by `Aria2Configuration.scrubCredentials` as soon as the RPC answers (also on a failed start); a change restarts aria2 when it is idle. `ProxyAppTests` checks argv, the environment, `aria2.conf` and `aria2.session` after `saveSession`. Speed limits stay on `changeGlobalOption` (engine-wide, never copied into downloads).

## Episode 60: rclone's rc Cannot Change the HTTP Transport It Already Built
- **Context:** Item 49 asked whether rclone's timeouts could be changed live with `options/set`, and item 48 needed a password channel for rclone.
- **Root Cause:** rclone v1.75.2 builds one shared HTTP transport per process (`fshttp.NewTransport` behind `sync.Once`; `ResetTransport` only in tests) with the connect, TLS and response-header timeouts and the proxy of that moment; `options/set` changes the global config but not that transport. `--retries` is used only by the command-line runner and bisync's resilient queue, so rc jobs retry per request (`--low-level-retries`). `HTTPProxy` has no exception list; Go never proxies loopback addresses.
- **Guardrail:** timeouts are rcd flags and a change restarts rcd when idle; a password-protected proxy is sent as `HTTPProxy` through `options/set` right after start, before any HTTP request; the Settings labels say which retries apply where. `NetworkTimeoutsTests.rcloneReportsItsTimeouts` reads `options/get`. Proxy tests use `.invalid` hosts through a local proxy, because loopback targets would bypass it.

## Episode 61: A State-Only Schedule Missed Two Boundaries Crossed During Sleep
- **Context:** The first `updateSpeedSchedule` switched the turtle mode only when the scheduled state differed from the last computed one; the app test turned the mode off by hand at 12:00 Monday and jumped to 09:30 Tuesday.
- **Root Cause:** both moments are inside the range, so the state looked unchanged, although the range had ended at 17:00 and started again at 09:00 (Mac asleep or clock moved forward): the hand-made "off" survived into a new day.
- **Guardrail:** `SpeedSchedule.changes(between:and:)` checks every minute boundary since the last check (the start included; at most one step per normal refresh, seven days at most); a backwards clock applies the current scheduled state. Wake, clock and time-zone notifications re-evaluate at once (`SpeedModeAppTests.scheduleSwitchesAtItsBoundariesAndAfterSleepOrClockChanges`).

## Episode 62: Transmission 4.1 Persists `proxy_url` to Disk
- **Context:** Item 48 looked for an RPC channel for Transmission's proxy.
- **Root Cause:** 4.1 has a `proxy_url` setting that replaces libcurl's environment variables; it is not in the RPC and the daemon writes it back to settings.json on exit (also on the SIGTERM sent when the app crashes), so a password in it would stay on disk.
- **Guardrail:** the app removes `proxy_url` before every launch and gives Transmission only a password-free proxy through lowercase environment variables; with a password Transmission connects directly and Settings says so. Environment variables are never used for passwords: the same user can read them (`ps -E`).

## Episode 63: Toolbar Overflow Was Already Normal in the Browser
- **Context:** The turtle toggle had to fit the toolbar at 860 pt; the first layout test failed in the remote browser.
- **Root Cause:** at 860 pt the browser's navigation and secondary buttons already push the transfer buttons (Resume, Pause, Remove, Details) into the overflow menu; the same happened before group 9. In the transfer list every item, the toggle included, fits in all three languages.
- **Guardrail:** `NetworkLayoutTests.alternativeSpeedToggleStaysInTheToolbar` requires no overflow in the transfer list at 860 pt and the toggle visible in the browser at 1120 pt; the toggle is also in the Transfers menu and the menu bar.

## Episode 64: The Roadmap Said "Writable Log Folder"; Pipes Made It Unnecessary
- **Context:** Item 51 as written in the roadmap asked for rclone `--log-file` and a log folder writable in each engine's sandbox profile.
- **Root Cause:** an engine that writes its own debug file writes it raw: aria2 debug prints URIs with `user:pass@` and query keys and every header it sends except `Authorization` and `Cookie`, Transmission debug prints the salted RPC password and `trace` prints full announce URLs with passkeys, rclone DEBUG prints `RCLONE_RC_PASS` and every rc call's parameters and replies (plain passwords given to `config/create`, the whole `config/dump`, OAuth tokens, `core/obscure`'s input). A raw file would hold all of that until the app scrubbed it, in a folder every engine could read.
- **Guardrail:** probes showed all three engines can log to their pipes (aria2 `log=-` works even with `quiet=true`; Transmission `--foreground` and rclone write to standard error), so no engine ever gets a log file and the log folder is in every engine's `privateItems`. `EngineProcess` scrubs every line before the tail, the log book or a file sees it; `EngineLogLiveTests` runs each engine at debug level and searches every file of the fake support tree for each planted secret.

## Episode 65: Scrubbing per Chunk Would Have Split Secrets
- **Context:** `EngineProcess` used to append raw pipe chunks to its tail; scrubbing those chunks directly was the obvious first step.
- **Root Cause:** a read can end in the middle of a line, and a secret split across two chunks matches no rule and no known value. Truncating an overlong line has the same effect: the kept half of a token is no longer recognisable.
- **Guardrail:** `LineSplitter` buffers until `\n` or `\r` and scrubs whole lines only; a line longer than 64 KiB is dropped whole with a note. The partial line shown in the tail is scrubbed on its own and replaced when the line completes. `processOutputIsScrubbedBeforeItIsKept` splits a secret across two writes.

## Episode 66: Per-Engine Line Numbers Collided in the Merged Message Log
- **Context:** The first render of the Message Log showed the same Transmission line three times and no rclone line, although each engine had one or three lines.
- **Root Cause:** `EngineLogLine.id` was each book's own counter (1, 2, 3…), so the merged `List` saw duplicate identities across engines and reused rows. Layout tests passed because they counted rows, not their content.
- **Guardrail:** the counter is `sequence` and `id` is `"<engine>:<sequence>"`; `bookKeepsTheNewestLinesAndWritesOnlyWithAFile` checks that merged lines have unique ids, and `ViewRenderTests` renders the log with lines from all three engines.

## Episode 67: aria2 and rclone Have No All-Time Totals to Show
- **Context:** Item 25 asked for session and cumulative totals from `session-stats`, `getGlobalStat` and `core/stats`.
- **Root Cause:** only Transmission keeps totals (current and cumulative). aria2 1.37.0 `getGlobalStat` returns speeds and counts only; rclone v1.75.2 `core/stats` sums jobs since rcd started, resets with every restart (sandbox, network or log-level restarts) and has no direction. Showing their numbers as "all time" would be wrong.
- **Guardrail:** the window labels every block with its source ("reported by …", "counted by Descarcator since …"); the app counts aria2 and rclone bytes from transfer progress (`TransferByteCounter`: new transfers from zero, earlier ones from their first-seen value, restarted rclone files counted again) into `statistics.json`, which keeps unknown keys and defaults missing ones. `StatisticsAppTests` checks the counts against real downloads and a relaunch.

## Episode 68: One Bad Label Rejects the Whole Request
- **Context:** Item 21 needed to know what Transmission 4.1.4 really stores in `labels` before the app could promise labels on torrents.
- **Root Cause:** a probe of the bundled daemon showed that a label with a comma or an empty label makes `torrent-set` (and `torrent-add`) fail as a whole ("labels cannot contain comma (,) character", "labels cannot be empty"), while whitespace is trimmed and duplicates are dropped silently. Sending the user's text as typed would either lose every other change in the request or show a label the daemon then stored differently.
- **Guardrail:** every label goes through `TransferLabels.normalized` (same rules plus no control characters, 64 characters, 32 labels) before it reaches the daemon or a record; the label field explains a comma. `TorrentLiveTests.labelsRoundTripThroughTheDaemon` sends the refused values directly to prove the daemon's behaviour, and the app test checks that a comma label is never sent.

## Episode 69: Queue Moves Would Have Followed the Sorted Display
- **Context:** Item 26 made `visibleTransfers` sorted by name, progress and so on.
- **Root Cause:** `moveInQueue`, `canMove` and drag reordering computed the new order from `visibleTransfers`, so with a name sort "Move Up" would have merged the name order into `TransferRecord.queueOrder` and rewritten every engine queue from it.
- **Guardrail:** sorting is display only. Queue operations use `visibleTransfersInQueueOrder`, drag reordering is offered only while `TransferSort.allowsManualOrder` (ascending queue order), and `sortingAndPieceBarThroughTheModel` moves a transfer to the top while sorted by name and checks both orders.

## Episode 70: The Compact Row Passed Its Width Check With an Unreadable Status
- **Context:** The first compact row gave the name `layoutPriority(1)` so long names would use the room.
- **Root Cause:** with long names the short status (percent, speed) was squeezed to a single character. The row still fitted its cell, so the width check passed; only the off-screen snapshot showed it.
- **Guardrail:** the status has the layout priority and the name is truncated in the middle; failed compact rows show only "Failed" with the error in `.help`. Snapshots of new rows are inspected, not only measured (ui_rules §2).

## Episode 71: A File Event Does Not Mean the File Is Finished
- **Context:** Item 19 adds `.torrent` files that appear in a folder.
- **Root Cause:** FSEvents reports a file as soon as it is created; a browser or a slow copy keeps writing it, and a writer that pauses produces no further event. Parsing on the first event would report half-written files as broken, and a plain set of seen paths would add files left in the folder again at every launch.
- **Guardrail:** events only trigger a scan; `WatchFolderTracker` waits until size, modification time and inode stay the same for 2 s (rescanning every second while a file is pending, and retrying a file that changed while it was read), and keeps handled identities in a 0600 `watch-folder.json`. The app test writes a torrent in six chunks over three seconds and checks that it is added once, after the last chunk.

## Episode 72: rclone Can Check Folders but Not a Single Renamed File
- **Context:** Item 24 asked for an honest "verify after download" for rclone.
- **Root Cause:** `operations/check` refuses an `Fs` that points at a file ("is a file not a directory"), a filter applies the same name on both sides, and a downloaded file can have another name than its source (keep both). Comparing sizes and calling it "verified" would also have been a fake check on servers without checksums.
- **Guardrail:** folders use `operations/check` (`oneWay`), single files `operations/hashsum` on both sides with the first common type from `operations/fsinfo`; without a common checksum only sizes are compared and the result says so (`sizesMatched`); aria2 is shown as not verifiable. Results are typed (`TransferVerification`) and tested against a local alias (MD5), a hash-less HTTP remote and a damaged copy.

## Episode 73: A Re-check Re-runs Completion
- **Context:** Verification starts in `complete()`, which runs when a transfer turns done.
- **Root Cause:** `torrent-verify` puts a seeding torrent into `checking`, the record leaves the done state, and the torrent becomes "done" again when the check ends, so `complete()` runs again and would start another verification, forever. Damaged pieces downloaded again cause the same loop with a real reason to verify once more.
- **Guardrail:** `shouldVerify` allows a new verification only when none ran or the last one found damage, at most `maxVerificationAttempts` (2) per transfer, and never while one runs; `notified` and `quarantined` already keep the other completion side effects single. The app test checks `verificationAttempts == 1` after a clean verification.

## Episode 74: Test-Only Timing: an Alias Remote Restarts rclone
- **Context:** The finish-actions app test created an `alias` remote and then an `http` remote and failed with "Could not connect to the server".
- **Root Cause:** an alias target becomes a folder rclone must be able to write, so the sandbox reconciliation restarts the idle rcd right after the configuration changes; the second `config/create` hit the restarting process. Separately, `rclone serve http` caches its folder listing, so files written after it started were "not found" for aria2.
- **Guardrail:** tests create remotes that need no grant first, reconcile and wait for rclone to run again, fetch the rclone client afterwards (as in episode 56), and write every served file before `serve http` starts. The restart itself is existing, intended behaviour (invariant 14); group 11 did not change it, and whether a user action in that short window needs a retry was not examined here.

## Episode 75: Passing Alone Is Not Passing Under the Package Run
- **Context:** Every group 11 test passed on its own, yet the full `package.sh` run failed three times on test timing.
- **Root Cause:** three test-side assumptions broke under load: `#require` inside `eventually` records an issue on every early miss although the loop then succeeds (a restarted daemon lists its torrent a little later); a single `await model.refresh()` returns at once while the background refresh is running, so the check saw the state from before the change; and the new live suite started daemons beside the serialized `TorrentLiveTests`, which starved the poller of the Transmission alternative-limit test (it times a 40 KB/s download from the first byte seen in a 200 ms poll) so it finished "below" its 5 s bound, as in 2e72c33.
- **Guardrail:** helpers used inside `eventually` return optionals instead of `#require`; checks that follow a settings or engine change wait with `waitUntil` rather than one `refresh()`; live tests that start transmission-daemons belong in `TorrentLiveTests` (extensions keep them serialized). Run the full package before reporting, not only the new suites.

## Episode 76: SwiftPM Already Extracts the Constants Xcode Needs
- **Context:** Item 6 needed `Metadata.appintents`, which only Xcode's `appintentsmetadataprocessor` writes; the plan was a second `swiftc -typecheck -emit-const-values` pass over the app module in `build_app.sh`.
- **Root Cause:** a verbose `swift build` showed that SwiftPM 6.4 builds through Swift Build, which already writes `Descarcator_const_extract_protocols.json`, `*.swiftconstvalues` and `Descarcator.SwiftFileList` for every architecture; the processor's `--help` also omits options Xcode passes (`--bundle-identifier`, `--binary-file`, `--compile-time-extraction`). A second compiler pass would have duplicated work and could drift from the real build flags (`-default-isolation MainActor`, Swift 6).
- **Guardrail:** read the build system's own intermediates and Xcode's `AppIntentsMetadata.xcspec`/`AppIntentsNLTraining.xcspec` before inventing a pipeline; `build_app.sh` uses the build's files (one primary file in release, per-file in debug, filtered by the source list), fails on any processor warning, and `verify_bundle.sh` checks that the metadata's mangled type names exist in both slices of the binary, so metadata and binary cannot come from different builds unnoticed.

## Episode 77: Shortcut Input Is Untrusted, Its Answer Is Visible
- **Context:** Add Link can be run by any local automation, with any text and any folder, and its answer is shown in Shortcuts, Siri and notification history.
- **Root Cause:** routing the text through the Add Links classifier alone would have accepted local paths and bare info hashes (`LinkClassifier` does), a folder parameter would have let a shortcut drop downloads into `~/Library/LaunchAgents` (the engine sandbox reallows a folder it is given), and echoing the link would repeat `user:pass@`, signed query strings or tracker passkeys.
- **Guardrail:** `ShortcutInput.link` accepts one `http`/`https`/`ftp`/`magnet` link without whitespace or format characters; `folderIsAcceptable` refuses protected and personal-data places unless the user chose that folder in the app; answers use `displayName` (file, host or `dn` only, scrubbed and truncated). Tests check every refusal adds nothing and the answers never contain the planted secrets.

## Episode 78: Fire-and-Forget Menu Actions Cannot Answer a Shortcut
- **Context:** Pause All and Resume All were `Task { … }` wrappers, and `add` returned only the failed lines.
- **Root Cause:** an intent must report what happened after it happened; calling the old functions would have answered before the engines acted (and before rclone's stopped job ended), and a duplicate torrent was indistinguishable from an added one.
- **Guardrail:** awaitable `pauseAllNow`/`resumeAllNow`/`resumeTransfers` and `addCounting` carry the work; the menu actions wrap them unchanged. Intent tests in the serialized `TransferActionsAppTests` (no extra daemon suite, episode 75) check the engines' states and the counts after each call.

## Episode 79: The Dock Hid Everything Because the App Never Asked to Badge
- **Context:** item 12 hands-on check on 2026-10-27: a torrent was downloading and the window said "Active transfers: 1", but the Dock icon showed neither the progress bar nor the badge.
- **Root Cause:** Descarcator is registered with `UNUserNotificationCenter` and asked for `[.alert, .sound]` only. On macOS 26 the Dock then shows neither `badgeLabel` nor the tile's `contentView` (System Settings › Notifications › Descarcator had no badge option). Scratch apps with the same `DockProgress` code worked because they never used notifications. A first fix (redrawing every 5 s on the theory that macOS dropped the tile) was wrong: lldb showed the tile state was correct ("1", the view, 5 %) while the Dock stayed plain; an earlier lldb read that looked like the app clearing the tile was taken while the user had paused the torrent.
- **Guardrail:** `AppModel.notificationOptions` includes `.badge` (tested), and `requestBadgePermissionIfNeeded()` asks again at launch when authorization exists without badges. When an AppKit/system surface does not show what the app sets, read the app's own state first (lldb `expr -l objc` on `NSApp.dockTile`, `/usr/bin/log` — in zsh `log` is a builtin) and compare with a scratch app that differs in one thing at a time, before changing redraw logic. The Dock tile is now drawn (`DockTileView`: bright, thick bar and speed pills, no count badge), with pixel tests in `DockProgressTests`; the menu bar label is one template image (`MenuBarLabel.render`) because an image interpolated into the label Text was dropped by the menu bar.

## Episode 80: A SwiftUI `.task` Owned the Engine Start-up
- **Context:** item 12 hands-on check on 2026-10-27: double-clicking a `.torrent` while Descarcator was not running opened the add-torrent window with **Add** disabled, and all three engines showed "not running" with no message (an empty tooltip). A normal launch started them in 2 s.
- **Root Cause:** `launch()` was awaited both from `applicationDidFinishLaunching` and from the main window's `.task`, guarded by a `launched` flag set at its start, so whichever caller came first ran the whole start-up in its own task. SwiftUI cancels `.task` when the view is rebuilt; opening the file (`presentMainWindow`, the add-torrent sheet) did that, the `async let` engine starts inherited the cancellation and failed with `CancellationError` (empty `engineError`). `open()` also checked `launched` instead of "launch finished", so the sheet appeared before any engine was running.
- **Guardrail:** `launch()` runs `performLaunch()` in one unstructured `launchTask` and every caller awaits its value; `open()` queues until `launchFinished`, which is set before the queued opens are handled. `LaunchAppTests` cancels the starting task with a `.torrent` pending and fails on the old code (engines not running, sheet opened early). Never let a view-scoped task own app-wide start-up work.

## Episode 81: The Engine Log Was Not the App's Log
- **Context:** the 2026-10-27 launch bug (episode 80) left three engines "not running" with an empty message, and nothing on disk said why; the engine logs (item 51) hold only what the engines print, and an engine cancelled before it ran prints nothing.
- **Root Cause:** Descarcator recorded none of its own decisions (start, failure kind, restarts and why, quit timing), so a cancelled start was indistinguishable from a silent engine. Porting Arhivar's `AppLog` as it was would also have put the new file next to the engine logs, where `RotatingLogFile.enforceCap` treats `Descarcator.1.log` as an engine archive and could delete the previous session first.
- **Guardrail:** `AppLog` logs every engine start, failure (`AppLog.describe`, "cancelled" included), exit, restart reason and quit step; summaries are path-free and every summary and detail passes `LogScrubber` with the engines' per-launch secrets before the file, the unified log or the window (tests plant secrets in all three); the engine cap keeps the app log's files and reserves 2 MB; only the real bundle writes the file or mirrors, so `swift test` stays in memory.

## Episode 82: A Sheet Silently Vetoes Quitting
- **Context:** an AppleScript quit with the add-torrent sheet open was refused with "user cancelled"; hold ⌘Q needed to work with sheets.
- **Root Cause:** AppKit refuses `terminate:` while any window has an attached sheet, without calling `applicationShouldTerminate` and without an error, for ⌘Q through the Quit item, `NSApp.terminate(nil)` and the AppleScript quit alike (scratch apps on macOS 27 with an AppKit `beginSheet` and a SwiftUI `.sheet`; `endSheet` unblocks it and runs SwiftUI's `onDismiss`).
- **Guardrail:** keyboard ⌘Q (hold on, or off with a sheet open) confirms first, then ends the sheets (`AppDelegate.endSheets`, nested too) and calls `terminate` with `quitConfirmed` set only for that call. The mouse Quit item, Dock › Quit and AppleScript still meet AppKit's refusal (roadmap 60). When a system surface "does nothing", reproduce it in a scratch app first; it is often AppKit's own rule, not the app's code. Posting events to the app's own queue (`NSApp.postEvent`) drives local monitors in tests without accessibility permissions.

## Episode 83: Quitting Waited for the Engines' Courtesy, With the Windows Up
- **Context:** the user reported slow quitting. `prepareForTermination` awaited all engines while the windows stayed on screen.
- **Root Cause:** measured with the bundled engines: aria2 exits 3.9–4.9 s after `aria2.shutdown` (0.1–1.0 s after SIGTERM), rclone's `core/quit` sleeps 1.5 s (SIGTERM 15 ms), Transmission writes its resume files within 30 ms of SIGTERM but then waits up to 16 s for a "stopped" announce to an unresponsive tracker (the app cut it at 8 s). An idle quit took 4.0 s, one with a silent tracker 8.1 s, all visible. The first quit test also showed that an aria2 download finishing just before quit is later marked failed (roadmap 59).
- **Guardrail:** after confirmation and the pending-uploads window, `QuitFlow` hides the windows, the menu bar icon and the Dock icon at once; engines stop by SIGTERM (aria2 after `saveSession`; Transmission gets a second SIGTERM after the same 8 s), then SIGKILL; each stop time goes to the app log. Idle quits take 1.0 s, and the remaining waits are invisible. The live quit test quits during an active download and torrent, relaunches and checks both finish byte for byte. Measure each step before choosing what to shorten; keep data-safety steps (session, resume files) and cut only the waiting that follows them.

## Episode 84: Test Timing Must Keep the Transfer Active Until the Quit
- **Context:** the first quit test failed: `aria2.session` was empty and the `.aria2` file missing.
- **Root Cause:** the test waited for the torrent and the download together; the torrent's peer took seconds to connect while the 150 KB/s download (2 MB) nearly finished, and it finished between the last check and the quit, so aria2 correctly dropped it from the session. Looked like a lost session; it was a finished download (and exposed roadmap 59).
- **Guardrail:** start the slow part first (the torrent), then the download, make the payload big enough for the whole test (4 MB at 150 KB/s), and when a saved state is "missing", check whether the work simply completed before suspecting the save.

## Episode 85: Document Icons Only Show for the Default Handler
- **Context:** the owner asked for Finder icons for the formats Descarcator opens, like Arhivar. Descarcator declares `org.bittorrent.torrent` and `org.metalinker.metalink` as imported types with `LSHandlerRank Alternate` and never makes itself the default.
- **Root Cause:** an imported type has no icon of its own; Launch Services shows the document icon (`CFBundleTypeIconFile`) of the file's default app, so adding the icons changes nothing visible until the user picks Descarcator. The existing Settings › General button covers `.torrent` and `magnet:` but not Metalink (roadmap 63). A worktree bundle cannot be registered or opened to look at the result without risking the user's real `.torrent` handler and Open With list.
- **Guardrail:** port Arhivar's script (`Scripts/make_document_icons.swift`), keep the drawing in the script and test its committed output (`DocumentIconTests`: mapping, every size, not blank, distinct, size) and the bundle (`verify_bundle.sh`); with only two icons keep the 1024 px representation (0.87 MB each) instead of Arhivar's size cut; leave `LSHandlerRank` alone and document how the user makes Descarcator the default. Check a preview PNG at 256, 128, 32 and 16 px before committing icon art, and leave the Finder check to the user.

## Episode 86: Make Default Without Touching the Real Defaults
- **Context:** roadmap 63 extended Settings › General › Make Default to Metalink so the METALINK document icon shows without Change All…. The old code called `NSWorkspace.setDefaultApplication` directly, so no test could run it, and it resolved only `UTType(filenameExtension: "torrent")`.
- **Root Cause:** Launch Services calls change the machine's real default apps and cannot be undone by a test; another app may declare `.meta4` (or `.torrent`) under its own identifier, and Finder looks at that type's default; one failed call used to stop the rest. A layout test for the button found nothing in the accessibility tree because the grouped `Form` had been given only a width: the window was 0 pt tall and drew nothing (three tries with run loops, `await` and window sizes before the cause showed in the snapshot bounds).
- **Guardrail:** `DefaultAppControl` with `FakeDefaultApp` in tests and `WorkspaceDefaultApp` refusing outside the real bundle (`canChangeDefaults`, checked without calling); `DefaultAppTargets.types()` takes the declared identifiers, then the extension lookups, deduplicated, skipping `dyn.` and `public.*`; every target is tried and the alert names the failed ones (`defaultAppPartlyFailed`) only when some succeeded. Give Form layout tests a height (`generalSettingsHeight`) and check the snapshot bounds before trusting an empty accessibility tree; the remaining Settings layout tests are roadmap 64.

## Episode 87: Porting a Per-Job Sleep Guard to a Queue That Never Stops Moving
- **Context:** the owner asked for Copiator's sleep and power features (start and end notices, a badge, the display option, power warnings). Copiator holds its guard per job; Descarcator held a bare `SleepAssertion` that every refresh acquired or released, with no notice, no verification and no power checks.
- **Root Cause:** copying Copiator's begin/end at every activity change would toast "stays awake" and "released" around every queue hand-off, every short download and every Transmission state change, and would read the power state on its own timer even while nothing was held. A refresh still in flight while quitting could also take the assertion again after `prepareForTermination` released it.
- **Guardrail:** keep the decision in one pure state machine with an injected clock (`SleepHoldMachine`: acquire at once, announce after 5 s, release 30 s after the last transfer moving data or at once when the setting is turned off, reset on quit) and drive it from `updateActivity` and `sleepSettingsChanged`; read power only while held and at the interval; inject the guard (`SleepGuarding`), the clock and the power provider so model tests never take a real assertion, and keep the real-assertion tests short, uniquely named and released in `defer`; `updateActivity` does nothing once `isTerminating`. Check the status bar at the narrowest content width (290 pt) whenever something is added to it.

## Episode 88: A Plain Space Shortcut Steals the Key Wherever Nothing Claims It First
- **Context:** roadmap 66 added Quick Look (Space, View › Quick Look) and dragging finished downloads out of the transfer list, as in Arhivar. The brief asked for a menu command with the Space shortcut that never fires while a text field such as search has focus, and for a drag that keeps selection, double-click, the context menu, reordering and drop-to-add intact.
- **Root Cause:** a first AppKit experiment suggested that a focused text field takes Space before a no-modifier menu key equivalent, so the menu shortcut looked safe on its own. The real child-process event test with the toolbar search field then opened Quick Look: the field editor wins only while its window is the key window, and focused buttons (Full Keyboard Access), tables in other windows and sheets always lose the key to the menu; even a key handed straight to `NSWindow.sendEvent` comes back to the menu through `NSWindow.keyDown` when nothing consumes it. A second trap was in the test itself: an empty `NSTableView` refuses first responder while `makeFirstResponder` still returns true, so the "list focused" case silently tested the window. For the drag, an AppKit mouse-down monitor like `RemoteDragOut` would have swallowed the list's own reorder drags.
- **Guardrail:** keep one routing rule (`QuickLookKeys.bypassesMenus`: the menu gets a plain Space only from a table in the main window without a sheet, or from the Quick Look panel), deliver every other plain Space to its window, and let the command ignore the key while that delivery runs (`isDeliveringToWindow`). Test with the real SwiftUI command through `NSHostingMenu`, real key events and the real toolbar search field in a child process, and assert the first responder's identity (`===`), not only `makeFirstResponder`'s result. Put drag out on the row with `.itemProvider` and read the outline view's pasteboard writers and source operation mask in a test (reorder type kept, `public.file-url` only for available items, `.copy` outside the app) instead of trusting a drop that cannot be performed in a test. Resolve every previewed or dragged item through `TransferItems.state(of:)` so `.part`, `.partial` and `.aria2` files never leave the list.
