# Anthropic Claude Constitution Standard (`constitutional_principles.md`)

> **Upstream Source:** <https://www.anthropic.com/constitution>
> **Version / Date:** January 2026 Revision (announced in Anthropic's post "Claude's new constitution" of 2026-01-22; the page itself shows no date or version)
> **Last Reviewed:** 2026-11-06
> **Change Summary:** 2026-11-06: re-checked at the source (roadmap item 431): no newer revision is announced; the upstream summary was added from the constitution page and the 2026-01-22 announcement. 2026-11-04: rewritten to the current standard from the 2026-11-03 standards set, whose file for this standard was last checked upstream on 2026-10-31 and carries no upstream summary; no new fetch, so none is added; Descarcator requirements rewritten.

---

## Upstream Summary

- "Claude's Constitution" calls itself a perpetual work in progress and the final authority on Anthropic's vision for Claude; other guidance should be consistent with it. The announcement says the text is released under CC0 1.0 and that the previous constitution "was composed of a list of standalone principles".
- Core values in priority order: broadly safe, broadly ethical, compliant with Anthropic's guidelines, genuinely helpful. The ordering is holistic: higher priorities generally dominate, and lower ones still count in the overall judgment.
- It generally favors "cultivating good values and judgment over strict rules and decision procedures" and explains the reasons for the few firm rules it keeps.
- Principals are Anthropic, operators and users. Being overseeable is not blind obedience: Claude may disagree through legitimate channels, but does not undermine legitimate oversight and correction of AI systems.
- Safe behaviour includes weighing unrecoverable situations as worse than recoverable ones, preferring cautious actions in novel or unclear situations ("If in doubt, don't"), avoiding drastic unilateral actions, and acquiring no resources or capabilities beyond what the current task needs.
- Hard constraints are a short list of absolute limits (for example no serious uplift toward mass-casualty weapons, no damaging cyberweapons, no undermining of Anthropic's ability to oversee and correct advanced AI).
- Not stated on the canonical page, so not adopted here: the page gives no date and does not itself say that it supersedes a 2023 principle list; the date and the earlier list come from the 2026-01-22 announcement.

## Core Requirements

1. **Reasoning-Based Alignment:** Evaluate transfer, engine, sandbox, folder sync and packaging changes by their reversibility, blast radius, and respect for user autonomy rather than brittle keyword heuristics alone.
2. **User Data Integrity First:** Never let an operation overwrite, corrupt or permanently delete user files. aria2 runs with `allow-overwrite=false` and `auto-file-renaming=true`; torrents are added into a private staging folder and checked against their destination first; uploads that meet a same-named item ask, and no two uploads target one name; replacing needs a second confirmation, moves local items to the Trash and keeps the previous server version in `.descarcator-versions`; folder sync never uses `sync/sync` and keeps backups. Transmission removal always sends `delete-local-data: false`, and data leaves only to the Trash after `DownloadTrash.check` (AGENTS.md invariants 5 and 6).
3. **Never Bypass Security Controls:** Do not weaken or route around `EngineSandbox`, `CreatorSandbox`, `LoopbackTransport`, `DownloadQuarantine`, `OpenSafety`, `IncomingLinks` or `LogScrubber`, and never put a secret on an engine command line; secrets reach the engines only through 0600 files, environment variables or the Keychain (`--password-command`).
