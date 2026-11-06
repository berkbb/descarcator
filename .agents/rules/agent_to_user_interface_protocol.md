# Agent-to-User Interface Protocol Standard (`agent_to_user_interface_protocol.md`)

> **Upstream Source:** <https://a2ui.org> (v1.0 specification: <https://a2ui.org/specification/v1.0-a2ui/>; repository: `a2ui-project/a2ui`)
> **Version / Date:** v1.0 current since 2026-11-06 (upstream commit `docs: mark v1.0 as the current protocol version (#3999)`; previously designated v0.10; the page is a living document, created 2025-11-20, last updated 2026-06-08); v0.9.1 (status Closed) and v0.9 previous; v0.8 deprecated, its pages on the site removed the same day (#4005; the site links v0.8 and v0.9 to the repository)
> **Last Reviewed:** 2026-11-06
> **Change Summary:** 2026-11-06: re-checked at the source (roadmap item 431): a2ui.org now labels v1.0 "Current" (marked so upstream on 2026-11-06), v0.9.1 and v0.9 "Previous" and v0.8 "Deprecated", replacing the 2026-11-03 "v0.9.1 current, v1.0 release candidate" record; the v1.0 changes and the renderer status (React named on the site, a SwiftUI renderer listed as not published in the repository README) were added to the summary; the Core Requirements are unchanged. 2026-11-04: rewritten to the current standard and renamed to the current upstream name with `git mv` (`git log --follow` shows the former file name); upstream summary taken unchanged from the 2026-11-03 standards review (the text Arhivar's rule set recorded the same day; no new fetch); Descarcator requirements rewritten for SwiftUI that coding agents write (Descarcator has no A2UI renderer and shows no agent-generated UI at runtime).

---

## Upstream Summary

- A2UI ("Agent to User Interface") lets agents send declarative component descriptions, structure plus data, instead of "text-only responses or risky code execution"; clients render them with their own native widgets "across web, mobile, and desktop."
- Agents "can only use pre-approved components from your catalog", which the site presents as its "Secure by Design" defense against UI injection.
- v1.0 differs from v0.9 and v0.9.1 by bidirectional function calls checked against the catalog, single-message UI setup (components and data in `createSurface`), no hardcoded theme properties (a v1.0 `createSurface` that carries `theme` is invalid), catalog schema changes, and stricter identifier rules (Unicode UAX #31, a reserved `@` namespace).
- The site names Angular, Flutter, Lit, and Markdown renderers (and React in its overview); transports such as A2A carry A2UI messages. The site does not name SwiftUI; the repository README lists a SwiftUI renderer and basic catalog views as "Not published yet".
- The site says A2UI is "Apache 2.0 licensed, created by Google" with contributions from CopilotKit and the open-source community; the repository lives under `a2ui-project`.

## Core Requirements

1. **Generated UI Is Reviewed Code:** SwiftUI an agent writes is executable code, not declarative data, so it gets the full review: build, `swift test` (including `everyScreenRendersInEveryLanguage`, which renders every screen off-screen in Turkish, English and Romanian, the `*LayoutTests` suites, `AccessibilityAuditTests` and `HardcodedTextGuardTests`), and a check in the running app before it is reported as finished.
2. **Reuse the Catalog:** New views compose existing components and patterns from `Sources/Descarcator/Views/` (the transfer row parts `TransferRow`, `TransferRowButtons`, `RowIconButton`, `StatusBadge`, the per-filter `TransferEmptyStateView`, the sheets and settings sections) and follow `ui_rules.md`. A new reusable component is a deliberate addition named in the report.
3. **Risky Controls Keep Their Guards:** A generated control that removes, replaces, moves, opens or uploads goes through the existing `AppModel` flows: removal with data only to the Trash after `DownloadTrash.check`, a second confirmation before replacing, confirmed server deletions that say they are usually permanent, the same-name window for uploads, opening only after `DownloadQuarantine.apply` and the `OpenSafety` checks, and links from other apps only filling the Add Links sheet. Rows inside `List`/`Table` take `model` and `settings` as properties, never through `@Environment`.
4. **Every Label Is Localized:** Generated UI adds its strings as `LKey` entries in `Scripts/dev/strings_source.py` with 1:1 parity in `tr`, `en`, and `ro` (generated, never edited by hand); no hardcoded text, and icon-only buttons carry accessibility labels and the identifiers `ui_rules.md` lists.
5. **No Runtime Agent UI:** Adding an A2UI renderer or any agent-driven interface to the app needs an explicit user decision first.
