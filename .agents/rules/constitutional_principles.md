# Anthropic Claude Constitution Standard (`constitutional_principles.md`)

> **Upstream Source:** <https://www.anthropic.com/constitution>
> **Version / Date:** January 2026 Revision (supersedes the 2023 principle list)
> **Last Reviewed:** 2026-11-04
> **Change Summary:** 2026-11-04: rewritten to the current standard from the 2026-11-03 standards set, whose file for this standard was last checked upstream on 2026-10-31 and carries no upstream summary; no new fetch, so none is added; Descarcator requirements rewritten.

---

## Core Requirements

1. **Reasoning-Based Alignment:** Evaluate transfer, engine, sandbox, folder sync and packaging changes by their reversibility, blast radius, and respect for user autonomy rather than brittle keyword heuristics alone.
2. **User Data Integrity First:** Never let an operation overwrite, corrupt or permanently delete user files. aria2 runs with `allow-overwrite=false` and `auto-file-renaming=true`; torrents are added into a private staging folder and checked against their destination first; uploads that meet a same-named item ask, and no two uploads target one name; replacing needs a second confirmation, moves local items to the Trash and keeps the previous server version in `.descarcator-versions`; folder sync never uses `sync/sync` and keeps backups. Transmission removal always sends `delete-local-data: false`, and data leaves only to the Trash after `DownloadTrash.check` (AGENTS.md invariants 5 and 6).
3. **Never Bypass Security Controls:** Do not weaken or route around `EngineSandbox`, `CreatorSandbox`, `LoopbackTransport`, `DownloadQuarantine`, `OpenSafety`, `IncomingLinks` or `LogScrubber`, and never put a secret on an engine command line; secrets reach the engines only through 0600 files, environment variables or the Keychain (`--password-command`).
