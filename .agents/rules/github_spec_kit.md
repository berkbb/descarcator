# GitHub Spec Kit — Spec-Driven Development (SDD) Standard (`github_spec_kit.md`)

> **Memory Category:** Master Protocol Rule
> **Upstream Source:** <https://github.com/github/spec-kit> (README, `CHANGELOG.md`, and releases; CLI package `specify-cli`, installed with `uv tool install specify-cli`)
> **Version / Date:** Spec Kit 1.3.2 (2026-11-06; 1.3.0 of 2026-11-03 removed `taskstoissues` from core)
> **Last Reviewed:** 2026-11-06
> **Change Summary:** 2026-11-06: re-checked at the source (roadmap item 431): releases 1.3.0, 1.3.1 and 1.3.2 followed 1.2.6; 1.3.0 removed `taskstoissues` from core (#5053), recorded in the Bundled extensions bullet; the README's core and extension commands are unchanged. 2026-11-04: rewritten to the current standard; upstream summary taken unchanged from the 2026-11-03 standards review (the text Arhivar's rule set recorded the same day; no new fetch), including the `taskstoissues` deprecation dated v1.1.0 as the global `CLAUDE.md` states (the user's decision of 2026-11-03; the upstream CHANGELOG lists it under 1.1.3); lifecycle protocol rewritten for Descarcator modules and scripts.

---

## 1. Upstream Summary

- **Core SDD commands (README):** `/speckit-constitution`, `/speckit-specify`, `/speckit-plan`, `/speckit-tasks`, `/speckit-implement`, `/speckit-converge`.
- **Supporting commands (CHANGELOG):** `clarify` refines the spec before planning, and the spec quality checklist is re-validated after it (0.8.16); `checklist` runs after `plan` (0.11.8); `analyze` checks consistency (0.11.3).
- **Bundled extensions:** `bug` (0.9.5; `specify extension add bug`; `/speckit-bug-assess`, `/speckit-bug-fix`, `/speckit-bug-test`), `assess` (0.13.0; `specify extension add assess`; `/speckit-assess-intake`, `-research`, `-define`, `-shape`, `-decide`), and `github` for turning tasks into issues (1.0.13). `/speckit.taskstoissues` is deprecated since Spec Kit v1.1.0 and must not be used. Spec Kit 1.3.0 (2026-11-03, `feat!: remove taskstoissues from core`, #5053) removed it from the core templates, command inventories and documentation with no compatibility alias; the `github` extension stays unchanged.
- **Bundles, presets, workflows:** bundles package extensions, presets, and workflows for a role (first-party `bugfix` and `assess` bundles since 1.0.9). Workflows (`workflow.yml`) automate prompts, commands, gates, and shell tasks. A gate step rejects with `abort`, `skip`, or `retry` (0.15.2), and an interrupted gate prompt does not approve the gate (1.1.2).

## 2. Lifecycle Protocol for Descarcator

1. **Constitution:** Enforce the `.agents/AGENTS.md` invariants: unlinked, verified, system-only engines run as separate processes; loopback-only authenticated RPC; no secrets on command lines; never overwrite or permanently delete user files; quarantine every download; no orphaned engines; engine independence through `Transfer` and `TransferID`; `tr`/`en`/`ro` parity generated from one source; backward-compatible persistence; the serialized refresh; the engine sandbox; entry points from other apps that never start anything; tests that leave nothing in the user's Library.
2. **Specify & Clarify:** Map user requirements to concrete `DescarcatorShared`, `DescarcatorCore`, `Descarcator` and `DescarcatorQuickLook` modules (`graphify query` first), check `.agents/context/roadmap.md` and `.agents/context/user_rejected_spec.md`, and settle open questions with the user before planning.
3. **Checklist:** Before planning, confirm the spec covers `LKey` entries in `Scripts/dev/strings_source.py`, the engine sandbox grants (writable and readable folders, helpers, network), loopback RPC and where secrets travel, quarantine and opening, overwrite and Trash rules, persistence defaults (`TransferRecord`, `history.json`), `TestDefaults` for settings in tests, and the engine contracts in `.agents/context/domain_wiki.md`.
4. **Plan, Tasks & Analyze:** Name real symbols from the code graph and `.agents/context/code_graph_wiki.md`, order tasks test-first (live engine suites for engine behaviour), and check spec, plan, and code agree before implementing.
5. **Implement & Converge:** Verify with `swift test`, `./Scripts/build_app.sh`, and `./Scripts/verify_bundle.sh`, refresh the graph with `graphify update .`, and keep `roadmap.md`, `CHANGELOG.md` and the wikis in step with the change.
6. **Review Gates:** A gate between spec, plan, and implementation needs the user's explicit verdict; a skipped or interrupted gate counts as not approved.
7. **Issues:** Create GitHub issues from tasks only through the `github` extension, never the deprecated core `taskstoissues`, and only after the user approves (it publishes). Security findings never become public issues; they go to private GitHub Security Advisories.
8. **Tooling:** This repository has no `.specify/` directory; agents follow the lifecycle by hand. Installing `specify-cli` or running `specify init` needs the user's approval.
