# Agentic AI Foundation Standard (`aaif_agentic_foundation.md`)

> **Upstream Source:** <https://aaif.io/> (pages reviewed: the home page, `/about`, `/projects`)
> **Version / Date:** No version; project list as published on 2026-11-03, unchanged on 2026-11-06
> **Last Reviewed:** 2026-11-06
> **Change Summary:** 2026-11-06: re-checked at the source (roadmap item 431): `/projects` still lists the same ten projects, with no stage labels and no dates; the home page names the same three working groups; `/about` now calls AAIF a foundation that "hosts open protocols and open source projects for agentic AI", added to the summary; no page states a founding date. 2026-11-04: rewritten to the current standard; upstream summary taken unchanged from the 2026-11-03 standards review (the text Arhivar's rule set recorded the same day; no new fetch); Descarcator requirements rewritten (Descarcator depends on none of the hosted projects).

---

## Upstream Summary

- AAIF is "a neutral, open foundation under the Linux Foundation that hosts open protocols and open source projects for agentic AI" (`/about`); the home page says it "supports the people and projects building agents in the open."
- The `/projects` page lists ten hosted projects: Agent Router, Agent Skills, Agent2Agent (A2A), AGENTS.md, agentgateway, goose, Model Context Protocol (MCP), Open Responses, OpenEnv, and OpenSandbox.
- Governance (`/about`): a Governing Board and a Technical Committee "Steering the technical direction of agentic AI". Working groups (home page) include Identity & Trust, Observability & Traceability, and Security & Privacy.
- The A2A project site dates A2A's acceptance as an AAIF Growth Stage project to 2026-08-27.
- Not stated on the canonical page, so not adopted here: the founding date 2025-12-09 and the claim that IBM ACP merged into A2A in 2025-08.

## Core Requirements

1. **Cite Current Names Only:** Name hosted projects as `/projects` lists them. Retired upstream names are never used as current names, and ACP is not cited as an AAIF project because the list does not include it.
2. **Check Membership Before Claiming It:** A rule file says a standard is AAIF-hosted only when `aaif.io/projects` or the project's own site says so on the review date, and it records that date.
3. **Hosting Is Not Trust:** A tool built on MCP, A2A, or goose is not trusted because the foundation hosts the protocol; `model_context_protocol.md` and `agent2agent_protocol.md` still apply.
4. **No Foundation Tooling in the App:** goose, agentgateway, Agent Router, and OpenSandbox are agent infrastructure, not Descarcator dependencies. `Package.swift` declares no external package dependency: the targets `DescarcatorShared`, `DescarcatorCore`, `Descarcator` and `DescarcatorQuickLook` use only Apple frameworks, and the engines are separate executables (aria2, Transmission, rclone). Adding a package dependency needs an explicit user decision first.
