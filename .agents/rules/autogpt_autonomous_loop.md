# AutoGPT Platform Continuous Autonomous Goal Loop Standard (`autogpt_autonomous_loop.md`)

> **Upstream Source:** <https://github.com/Significant-Gravitas/AutoGPT> (README and `classic/README.md`)
> **Version / Date:** GitHub release `autogpt-platform-beta-v0.10.0` (2026-10-27)
> **Last Reviewed:** 2026-11-04
> **Change Summary:** 2026-11-04: rewritten to the current standard; upstream summary taken unchanged from the 2026-11-03 standards review (the text Arhivar's rule set recorded the same day; no new fetch); Descarcator requirements rewritten for the plan–act–check cycle of coding agents (Descarcator runs no autonomous agent loop).

---

## Upstream Summary

- The README presents AutoGPT as a team of AI "Experts" coordinated by an agent named Otto. Each Expert's role is shaped by instructions, context, skills, and connected apps; the Platform runs hosted (paid) or self-hosted with Docker.
- Users choose which accounts each Expert can access, set spending controls, and follow progress in each Expert's activity. The demo run prepares work "for review without sending or publishing it".
- The described cycle is choose an Expert, brief it, then review and refine; users can "Activate routines for jobs that keep coming back". A visual builder connects blocks and branch logic, and an API and MCP server run workflows from code.
- `autogpt_platform/` is under Polyform Shield; `classic/` and the rest are MIT. AutoGPT Classic is described as "an experimental project to demonstrate autonomous GPT-4 operation".
- Platform release tags carry the `beta` label (for example `autogpt-platform-beta-v0.10.0`).
- Not stated on the canonical page, so not adopted here: "continuous" operation or a plan, execute, evaluate, replan goal loop as a Platform feature.

## Core Requirements

1. **No Goal Loop in the App:** Descarcator runs no agent loop. Transfers start from a user action (Add Links, Add Torrent, drops on the window, the Finder Services, a Shortcut the user built) or from automation the user set up and can turn off (the watch folder, folder sync schedules, the speed schedule); links that arrive from other apps only fill the Add Links sheet until the user clicks Add. At launch the app starts its engines and restores the transfers the user had. It has no update checker and never installs anything by itself.
2. **Bounded Plan–Act–Check Cycle:** Coding agents plan, edit, run `swift test`, and replan on failure, stopping after three consecutive failures on the same issue (3-Strike Rule).
3. **Prepare for Review, Do Not Send:** Agents prepare commits, `CHANGELOG.md` notes and engine updates (`Scripts/build-aria2.sh`, `build-transmission.sh`, `fetch-rclone.sh`) for review; nothing is committed, pushed, tagged, packaged for release (`Scripts/package.sh`, `Paketle.command`) or installed without the user's approval.
4. **Scoped Access and Spend:** Agents use only the access the task needs and add no paid cloud API, network service, or new account.
5. **Honest Completion:** A task is reported done only after its tests ran and passed; anything unverified is named as such.
