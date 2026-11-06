# Cognition Devin Autonomous Software Engineering Standard (`cognition_devin_workflow.md`)

> **Upstream Source:** <https://docs.devin.ai> (pre-task checklist: `essential-guidelines/when-to-use-devin`, API overview, release notes); launch post <https://cognition.com/blog/introducing-devin-2-2>
> **Version / Date:** Devin 2.2 (Cognition launch post, 2026-02-24; the docs landing page names no product version); API v3 is current, v1 and v2 are legacy; release notes read up to the 2026-11-02 entry, still the newest on 2026-11-06
> **Last Reviewed:** 2026-11-06
> **Change Summary:** 2026-11-06: re-checked at the source (roadmap item 431): the pre-task checklist and three-hour rule of thumb, the API overview (v3 current, v1 and v2 legacy without an end date) and the Playbooks-to-Skills move are unchanged; the newest release notes are still dated 2026-11-02, and the cognition.com blog (newest post 2026-11-04) announces no Devin version after 2.2; no change. 2026-11-04: rewritten to the current standard; upstream summary taken unchanged from the 2026-11-03 standards review (the text Arhivar's rule set recorded the same day; no new fetch); Descarcator requirements rewritten (the lifecycle phases stay in `github_spec_kit.md`; Descarcator does not use Devin).

---

## Upstream Summary

- Devin is presented as an autonomous AI software engineer that writes, runs, and tests code. The docs' rule of thumb: a task a person could finish in about three hours is a likely fit.
- Pre-task checklist: give explicit success criteria (passing tests, matching an existing pattern, CI green); plan complex work first with Ask Devin; supply context (examples, patterns, links, filenames); plan verification, because tasks with test suites, lint checks, or compilation steps do better; split large requests into smaller chunks.
- Devin 2.2 added a Linux desktop for computer-use testing of desktop apps, self-verification and auto-fix before a PR is opened, and one interface for planning, coding, and review.
- The API overview names v3 as current; v1 and v2 keep working during a deprecation period without new features. The 2026-10-23 release notes move Playbooks to Skills.
- Not stated on the canonical page, so not adopted here: a defined workflow "from investigation through validation". The docs give a checklist and best practices, not named phases.

## Core Requirements

1. **Success Criteria Before Edits:** Before editing, state the done condition in checkable terms: the `swift test` suites that must pass, the existing file whose pattern the change follows, and for user-facing text the `LKey` entries added to `Scripts/dev/strings_source.py` for `tr`, `en`, and `ro`. A bug is first reproduced with a failing test in `Tests/` (live engine suites for engine behaviour). This feeds the Specify and Checklist steps of `github_spec_kit.md`; it does not replace them.
2. **Size the Task:** A request that spans engine configuration (`Aria2Configuration`, `TransmissionConfiguration`, `RcloneService`), the RPC clients, `EngineSandbox`, `AppModel`, views, and localization is split into chunks that each build and pass `swift test` on their own. Independent chunks may go to parallel subagents, each with an explicit file scope and its own worktree.
3. **Self-Verify, Then Report What Ran:** Run `swift test` before declaring done; for bundle or engine changes also run `./Scripts/build_app.sh` and `./Scripts/verify_bundle.sh`. The report lists each check and its result. A skipped or failing check, or a UI change nobody looked at in the running app, is reported as such, never as success.
4. **Auto-Fix Stops at Side Effects:** Fix loops (review comments, test failures) act only on the working tree. Commits, pushes, PRs, `Scripts/package.sh` and engine rebuilds into `Vendor/` need the user's approval.
