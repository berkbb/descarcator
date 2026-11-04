# Apple App Intents & Native macOS Integration Standard (`apple_app_intents_agent.md`)

> **Upstream Source:** <https://developer.apple.com/documentation/appintents> & <https://security.apple.com/documentation/private-cloud-compute>
> **Version / Date:** macOS 26 (Tahoe) / 2026
> **Last Reviewed:** 2026-11-04
> **Change Summary:** 2026-11-04: rewritten to the current standard from the 2026-11-03 standards set, whose file for this standard was last checked upstream on 2026-10-31 and carries no upstream summary; no new fetch, so none is added; the invented protocol name was removed and Descarcator requirements rewritten (Descarcator ships three App Intents, two Finder Services and a Quick Look extension).

---

## Core Requirements

1. **Local On-Device Execution:** Transfers run only through the bundled engines on the Mac; their control channels stay on `127.0.0.1`, and the app sends no telemetry, analytics or crash reports and has no update check. The network traffic is the transfers, sign-ins and blocklist updates the user started or turned on (`agentic_detection_response.md`).
2. **App Intents (item 6):** `AddLinkIntent` runs in the foreground so the add stays visible (the Shortcut's input is untrusted and passes `ShortcutInput`: `http`, `https`, `ftp`, `magnet` only); `PauseAllIntent` and `ResumeAllIntent` run in the background; `DescarcatorShortcuts` is the `AppShortcutsProvider`. Titles, descriptions and parameter names are `LKey` raw-value literals (`appIntentStringsAreLocalizationKeys`), the metadata comes from `appintentsmetadataprocessor` in `Scripts/build_app.sh`, and Siri phrases are translated in `AppShortcuts.strings`. No intent removes transfers, deletes data or changes engine or sandbox settings; a new intent, parameter or system agent surface needs an explicit user decision first.
3. **Safe Finder Services (`NSServices`):** "Download with Descarcator" (`downloadTorrentFiles`, `.torrent` files) and "Download Links with Descarcator" (`downloadLinks`, selected text) are declared under `NSServices` in `Support/Info.plist` (titles from `ServicesMenu.strings` in each `.lproj`) and handled by `FinderService`; `NSUpdateDynamicServices` runs once at launch in the real bundle only. Links from a service only fill the Add Links sheet through `IncomingLinks` (AGENTS.md invariant 16); a service never bypasses that flow.
4. **Sandboxed Quick Look Extension:** `DescarcatorQuickLook.appex` (item 123) links only `DescarcatorShared`, carries only the `app-sandbox` and `files.user-selected.read-only` entitlements, reads `.torrent` and Metalink files in process within the `TorrentMetainfo` and `MetalinkDocument` limits, and masks tracker, web seed and Metalink addresses with `AddressMask`.
5. **No Apple Intelligence Without a Decision:** Descarcator uses no Apple Intelligence or Private Cloud Compute feature. Adding one needs an explicit user decision first.
