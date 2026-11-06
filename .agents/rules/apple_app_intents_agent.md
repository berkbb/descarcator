# Apple App Intents & Native macOS Integration Standard (`apple_app_intents_agent.md`)

> **Upstream Source:** <https://developer.apple.com/documentation/appintents> & <https://security.apple.com/documentation/private-cloud-compute>
> **Version / Date:** App Intents framework documentation (no version number; available since macOS 13.0, iOS 16.0); Descarcator targets macOS 26 (Tahoe)
> **Last Reviewed:** 2026-11-06
> **Change Summary:** 2026-11-06: re-checked at the source (roadmap item 431): the upstream summary of the App Intents page was added from its documentation data; the Private Cloud Compute page renders only with JavaScript and could not be read, so it has no summary yet. 2026-11-04: rewritten to the current standard from the 2026-11-03 standards set, whose file for this standard was last checked upstream on 2026-10-31 and carries no upstream summary; no new fetch, so none is added; the invented protocol name was removed and Descarcator requirements rewritten (Descarcator ships three App Intents, two Finder Services and a Quick Look extension).

---

## Upstream Summary

- App Intents: "Make content and actions discoverable by Apple Intelligence and support system experiences like Siri, Spotlight, Shortcuts, and widgets."
- Availability: iOS 16.0, iPadOS 16.0, Mac Catalyst 16.0, macOS 13.0, tvOS 16.0, visionOS 1.0, watchOS 9.0.
- Topics: Essentials, App-specific content (app intents, app entities), System integration, Siri AI Developer Preview, Feature integration (App Shortcuts), Testing, Errors, Deprecated.
- Private Cloud Compute: not summarized; the canonical page could not be read on 2026-11-06.

## Core Requirements

1. **Local On-Device Execution:** Transfers run only through the bundled engines on the Mac; their control channels stay on `127.0.0.1`, and the app sends no telemetry, analytics or crash reports and has no update check. The network traffic is the transfers, sign-ins and blocklist updates the user started or turned on (`agentic_detection_response.md`).
2. **App Intents (item 6):** `AddLinkIntent` runs in the foreground so the add stays visible (the Shortcut's input is untrusted and passes `ShortcutInput`: `http`, `https`, `ftp`, `magnet` only); `PauseAllIntent` and `ResumeAllIntent` run in the background; `DescarcatorShortcuts` is the `AppShortcutsProvider`. Titles, descriptions and parameter names are `LKey` raw-value literals (`appIntentStringsAreLocalizationKeys`), the metadata comes from `appintentsmetadataprocessor` in `Scripts/build_app.sh`, and Siri phrases are translated in `AppShortcuts.strings`. No intent removes transfers, deletes data or changes engine or sandbox settings; a new intent, parameter or system agent surface needs an explicit user decision first.
3. **Safe Finder Services (`NSServices`):** "Download with Descarcator" (`downloadTorrentFiles`, `.torrent` files) and "Download Links with Descarcator" (`downloadLinks`, selected text) are declared under `NSServices` in `Support/Info.plist` (titles from `ServicesMenu.strings` in each `.lproj`) and handled by `FinderService`; `NSUpdateDynamicServices` runs once at launch in the real bundle only. Links from a service only fill the Add Links sheet through `IncomingLinks` (AGENTS.md invariant 16); a service never bypasses that flow.
4. **Sandboxed Quick Look Extension:** `DescarcatorQuickLook.appex` (item 123) links only `DescarcatorShared`, carries only the `app-sandbox` and `files.user-selected.read-only` entitlements, reads `.torrent` and Metalink files in process within the `TorrentMetainfo` and `MetalinkDocument` limits, and masks tracker, web seed and Metalink addresses with `AddressMask`.
5. **No Apple Intelligence Without a Decision:** Descarcator uses no Apple Intelligence or Private Cloud Compute feature. Adding one needs an explicit user decision first.
