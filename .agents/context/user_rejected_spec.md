# User-Rejected Specs & Anti-Feature Redlines

> **Memory Category:** TencentDB L3 Persona & Redline Constraints
> **Scope:** Architectural redlines, license boundaries, and UX anti-patterns that agents must never introduce.

---

## Redline Specifications (Strictly Forbidden)

1. **No Linking Engines:** aria2, transmission-daemon and rclone run only as separate processes. Never embed or link their source into the Swift binary.
2. **No Homebrew or Third-Party Runtime Libraries in Bundled Engines:** `/usr/lib` and `/System/Library/Frameworks` only; the user explicitly asked for the engines to be embedded in the app (2026-10-24).
3. **No Unverified Engine Downloads:** every engine source tarball or binary is SHA-256 verified before use.
4. **No Remote Control Surface:** engine RPC never binds to anything but `127.0.0.1`, never runs without a per-launch secret, and the Transmission web interface is not built or served.
5. **No Secrets in Process Arguments or Logs.**
6. **No Permanent Deletion of Local Data:** local items go to the Trash only, and only the transfer's own items.
7. **No Silent Overwrites:** of local files (aria2 renaming, rclone free names) or remote files (uploads ask first).
8. **No Unchecked `Int64` Addition on Sizes or Speeds.**
9. **No GitHub Actions Dependency for Releases:** packaging stays local (`Scripts/package.sh`).

---

## User-Rejected Features (do not propose or implement)

| # | Feature | Rejected on | Notes |
|---|---------|-------------|-------|
| 10 | Intel verification (running the universal app and engines on an Intel Mac) | 2026-10-27 | Cancelled: the user has no Intel Mac. The x86_64 slices are still built and linked but untested; do not re-propose unless the user gets access to an Intel Mac. |
| 11 | Asking for notification permission at launch (as Copiator does) | 2026-11-05 | Kept as is: Descarcator asks only with its first notification. Since items 450 and 451 a refusal is shown by the main window's banner and the Settings › General › Permissions row, and registering at launch would hide the Dock progress unless badges are allowed. Do not re-propose a launch-time prompt. |
| 12 | Developer ID signing and notarization (former roadmap item 11) | 2026-11-05 | Ad-hoc signing is the user's decision, as in Copiator and Curatare. Do not propose or ask about Developer ID, notarization or a paid Apple developer account again. Items that would need it (Safari extension 8, File Provider 46, the widget 120 if it needs it) stay open only as written. |
| 13 | Descarcator's own OAuth app registrations (former roadmap item 54) | 2026-11-06 | Not pursued: Descarcator keeps rclone's registrations (no homepage, privacy policy or yearly Google CASA fee). Google Drive users create their own free client ID as README › Your own Google Drive client ID explains. This replaces the 2026-10-24 rule that Descarcator never relies on rclone's shared registrations. The empty `OAuthRegistrations.builtIn` stays in the code. Do not propose or ask about it again. |
| 14 | Graphify git hooks and merge driver (former roadmap item 430) | 2026-11-04 | The user chose not to install them; the graph is refreshed by hand with `graphify extract . --code-only` and `graphify cluster-only .`. Do not propose them again. |
