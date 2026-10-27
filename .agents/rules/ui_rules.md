# UI Rules, Localization & SwiftUI Safety Standards

- **Source:** Project UI & Localization Governance (`Descarcator`)
- **Version:** 1.5.0
- **Last Review Date:** 2026-10-27
- **Change Summary:** Initial Descarcator UI rules: 1:1 trilingual localization generated from one source, hardcoded string ban, list-row environment safety, accessibility identifiers, restart warning, honest engine status. 2026-10-25: transfer row buttons and empty states (identifiers, explicit model in rows, filter-specific empty states). 2026-10-25: main window column limits with the Details inspector open (§6). 2026-10-26: group 9 identifiers and the 860 pt toolbar rule (§3). 2026-10-27: group 10 identifiers (§3) and the long-log rule for resizable windows (§6). 2026-10-27: group 11 identifiers (§3), labels in the sidebar, the sort strip, compact rows and the honest verification wording (§2, §4). 2026-10-27: item 6 strings outside the views (§1: App Intents literals, Siri phrases, the Finder service title; no new views or identifiers).

---

## 1. Strict Ban on Hardcoded UI Strings, Mandatory 1:1 Exact Translation & Dedicated File per Language

- Every user-visible string in `Sources/Descarcator/` comes from `settings.t(.key)` with an `LKey` case (`Sources/DescarcatorCore/Localization.swift`).
- The single source of all strings is `Scripts/dev/strings_source.py` (key, Turkish, English, Romanian). `Scripts/dev/generate_strings.py` writes `Resources/{tr,en,ro}.lproj/Localizable.strings`, `InfoPlist.strings` and the `LKey` enum. Never edit the generated files by hand; Turkish is the default language.
- Format specifiers (`%@`, `%ld`, `%1$@`) and argument counts match 1:1. Only product names (`aria2`, `Transmission`, `rclone`, `Descarcator`) and genuinely identical words (`OK`, `General`, `Port`, units) may stay the same across tables (`translationsAreNotEnglishFallbacks`).
- Plural-sensitive counts use neutral phrasing ("Added: %ld") so Turkish, English and Romanian stay correct for every number.
- Every engine-provided name (torrent names, file lists, remote entries, error messages) is shown through `OpenSafety.visibleName`.
- Shortcuts and Siri (item 6): intent titles, descriptions, parameter names and App Shortcut short titles are compile-time string literals that are LKey raw values (the metadata processor reads only literals; Shortcuts looks them up in `Localizable.strings`); `appIntentStringsAreLocalizationKeys` checks them. Siri phrases are English literals with `\(.applicationName)`, translated 1:1 in `APP_SHORTCUTS` → `<lang>.lproj/AppShortcuts.strings`, each translation naming `${applicationName}` once. The Finder service title is translated in `SERVICES_MENU` → `<lang>.lproj/ServicesMenu.strings`. Runtime answers and errors come from `settings.t` in the app's language and never repeat the input link (`ShortcutInput.displayName`). Item 6 adds no view and no accessibility identifier.

## 2. List Row Environment Safety

- Rows rendered inside `List`/`Table` (`TransferRow`, `TransferRowButtons`, `RowIconButton`, `StatusBadge`) receive `model` and `settings` as explicit properties, never via `@Environment`.
- Row buttons have fixed square slots (`TransferRowButtons.slot`); a hidden button keeps its slot so the ✕ column stays aligned. Buttons that act on unfinished work (Stop, ✕ on an unfinished transfer) ask first; their tooltip ends with an ellipsis.
- Every sidebar filter has its own empty state (`TransferEmptyStateView`); the Welcome screen belongs to All with no transfers only. Unmatched searches say so and offer Clear Search.
- Labels (item 21) are a sidebar section of their own (`SidebarItem.label`) with their own empty states (`TransferListEmptyState.label`, `.labelSearch`) and a Clear that covers only the label's finished transfers. Label names are shown through `OpenSafety.visibleName`, truncated in the middle with the full name in `.help`.
- The sort strip above the transfer list (`TransferListHeader`, item 26) is one line (`lineLimit(1)`, no `fixedSize`) and fits the 290 pt left for the content at 860 pt with Details open. Sorting is display only: drag reordering is offered only while `TransferSort.allowsManualOrder`, and queue moves use `visibleTransfersInQueueOrder`. Compact rows (`TransferCompactRow`) keep the short status readable (`layoutPriority(1)`) and shorten the name; a failed row shows only "Failed" with the error in `.help`.
- Every view change keeps `ViewRenderTests` green (off-screen rendering of every screen in all three languages; `DESCARCATOR_SNAPSHOT_DIR` writes PNGs for inspection). Off-screen renders show the sidebar selection as a black bar and glass buttons without their backgrounds; these are rendering artifacts, not layout bugs.

## 3. Accessibility

- Icon-only buttons carry `.accessibilityLabel` (enforced by `iconOnlyButtonsHaveAccessibilityLabels`).
- Language-independent identifiers: `descarcator.transfers`, `descarcator.transfer`, `descarcator.transfer.toggle`, `descarcator.transfer.stop`, `descarcator.transfer.remove`, `descarcator.transfers.empty`, `descarcator.toolbar.addLinks`, `descarcator.toolbar.remove`, `descarcator.addLinks.text`, `descarcator.addLinks.add`, `descarcator.connection.name`, `descarcator.connection.save`, `descarcator.browser`, `descarcator.browser.download`, `descarcator.sidebar.newConnection`, `descarcator.about.license.<document>`, `descarcator.browser.back`, `descarcator.browser.forward`, `descarcator.browser.viewOptions`, `descarcator.browser.clearSearch`, `descarcator.browser.sync`, `descarcator.info.computeChecksums`, `descarcator.settings.exclusions`, `descarcator.sidebar.sync`, `descarcator.sync.*` (chooseLocal, remotePath, mode, compare, save, run, plan, error), `descarcator.toolbar.altSpeed`, `descarcator.menuBar.altSpeed`, `descarcator.settings.altSpeed`, `descarcator.settings.altDownload`, `descarcator.settings.altUpload`, `descarcator.settings.altSchedule`, `descarcator.settings.altDays`, `descarcator.settings.systemProxy`, `descarcator.settings.proxyPassword`, `descarcator.settings.networkPending`, `descarcator.settings.timeoutsReset`, `descarcator.settings.verboseLogs`, `descarcator.settings.logsPending`, `descarcator.settings.showLogs`, `descarcator.settings.openMessageLog`, `descarcator.statistics`, `descarcator.log`, `descarcator.log.engine`, `descarcator.log.search`, `descarcator.log.copy`, `descarcator.log.showInFinder`, `descarcator.log.lines`, `descarcator.log.empty`, `descarcator.sidebar.label`, `descarcator.addLinks.label`, `descarcator.addTorrent.label`, `descarcator.label.name`, `descarcator.settings.labelGroup`, `descarcator.settings.newLabel`, `descarcator.transfers.sort`, `descarcator.transfers.compact`, `descarcator.detail.pieces`, `descarcator.settings.watchFolder`, `descarcator.settings.trashTorrentFiles`, `descarcator.settings.verifyAfterDownload`, `descarcator.settings.finishSound`.
- Honor `accessibilityReduceMotion` in animated views.
- The transfer-list toolbar must not overflow at 860 pt in any language (`NetworkLayoutTests.alternativeSpeedToggleStaysInTheToolbar`); in the remote browser the browser's own buttons take the room at 860 pt and the transfer buttons (and the turtle) sit in the overflow menu, as before group 9.

## 4. Honest Status

- The status bar and the Welcome screen show each engine's real state (running with version, starting, stopped, failed with the engine's last output lines); a failed engine offers Restart in the sidebar.
- Indeterminate progress is shown when the total is unknown (magnet metadata, servers without a length); ETA is hidden when it cannot be computed.
- Paused rclone transfers say that the unfinished file starts over on resume (`TransferNote.restartsCurrentFile`).
- Verification after a download (item 24) says exactly what was compared: pieces (Transmission), the named checksum (rclone), size only when the server has no checksum, and "cannot be verified" for aria2 links; it never shows a check that was not made. The finish sound is the notification's sound only (Focus and the per-app notification settings decide); the switch is disabled while notifications are off.

## 5. macOS MenuBar & In-App Language Switching Restart Warning Standard

- Changing the language shows the `restartWarningTitle` alert and the `restartMenuBarNotice` footer, and writes `AppleLanguages` so Cocoa menus and panels follow at the next launch.

## 6. Split-View Column Size Stability

- Content placed directly in a `NavigationSplitView` column, inspector or `.safeAreaInset` must not have a minimum height that depends on its width: use `.lineLimit(1)` with the full text in `.help` (the sidebar's engine warnings and the status bar follow this).
- With an `.inspector` in the detail column, SwiftUI asks AppKit for 2 × sidebar + content + the inspector's current width (the sidebar is counted twice). The detail content therefore reports only `MainWindowLayout.contentMinWidth` (40 pt; below about 20 pt the transfer list's table kept its old width after large window changes), and the column limits keep 2 × sidebar max + 40 + inspector max ≤ the window minimum (850 ≤ 860 pt) with 290 pt left for the content. Never widen a column limit, change the reported content minimum or lower the window minimum without keeping that sum; `WindowLayoutTests.columnLimitsLeaveRoomForTheContent` and `inspectorNeverLoopsTheWindowLayout` check it.
- Resizable secondary windows (Statistics, Message Log) declare their own minimum (`StatisticsView.minWidth/minHeight`, `MessageLogView.minWidth/minHeight`) and are tested at that size and up to 1200 × 1000 (`LogLayoutTests`). Long, growing content goes into a lazy `List` with a line cap (`MessageLogContent.lineCap`) and rows wrapped to a fixed `lineLimit` with the full text in `.help`; never vertical `fixedSize` there.
