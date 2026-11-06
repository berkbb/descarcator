# TencentDB Agent Memory Architecture Standard (`agent_memory_architecture.md`)

> **Memory Category:** Master Protocol Rule
> **Upstream Source:** <https://github.com/TencentCloud/TencentDB-Agent-Memory> (MIT; default branch `feat/server_team`; releases: <https://github.com/TencentCloud/TencentDB-Agent-Memory/releases>)
> **Version / Date:** v2.0.3 (latest GitHub release, published 2026-10-26; v2.0.2 followed on 2026-10-09); the README still says the current release is v2.0.0 and gives no date
> **Last Reviewed:** 2026-11-06
> **Change Summary:** 2026-11-06: re-checked at the source (roadmap item 431): GitHub Releases show v2.0.1 (2026-08-25), v2.0.2 (2026-10-09) and v2.0.3 (2026-10-26, Latest) after v2.0.0, while the README still names v2.0.0; the version line and a releases bullet were updated. The four assets, the L0–L3 tier names and the MIT license (`LICENSE` is the plain MIT text) are unchanged; the README also names a Knowledge service, added to the services list. 2026-11-04: rewritten to the current standard; upstream summary taken unchanged from the 2026-11-03 standards review (the text Arhivar's rule set recorded the same day; no new fetch), with the upstream tier names (`L0 Conversation`, `L1 Atom`, `L2 Scenario`, `L3 Core / Persona`); asset and tier mapping rewritten for Descarcator files, and the Code-Graph asset now regenerated from Graphify.
> **Scope:** Four Memory Assets (Chat Memory, Skill, LLM-Wiki, Code-Graph) and L0–L3 Memory Tiers.

---

## 1. Upstream Summary

- TencentDB Agent Memory is a team-level memory hub for AI agents that turns conversations, docs, and code into four reusable memory assets: **Chat Memory** (preferences, facts, decisions, interaction history), **Skill** (reusable expertise with versions, resource files, trigger boundaries, execution steps, and validation rules), **Wiki / LLM-Wiki** (docs, specs, and runbooks as structured, linked pages), and **CodeGraph / Code-Graph** (code symbols, files, call relationships, and impact paths).
- Chat Memory is layered: **L0 Conversation** (raw conversations with full context), **L1 Atom** (facts, preferences, constraints, and events extracted from them), **L2 Scenario** (knowledge blocks organized around projects or scenarios), **L3 Core / Persona** (long-term profiles, stable patterns, high-level cognition).
- Releases: v2.0.3 (2026-10-26) lets users save a default Team, Agent and Task for new sessions, imports Word, Excel, PowerPoint and PDF files into the Wiki, waits up to one hour for upstream replies when no timeout is set, and fixes bugs; the README's "current release" line still says v2.0.0.
- Descarcator uses the layout as a file convention only; it does not run the Memory Core, Proxy, Panel, Hub, or Knowledge services.

## 2. Four Memory Assets in Descarcator

1. **Chat Memory:** Session context and user intent; the user's standing decisions live in `.agents/context/user_rejected_spec.md` and `.agents/context/roadmap.md`.
2. **Skill (`skills/`):** Test and bundle validation (`sentinel_test_skill.md`), engine builds, provenance and licenses for aria2, Transmission and rclone (`engine_maintenance_skill.md`), and persisted data, settings and `Info.plist` compatibility audits (`snapshot_audit_skill.md`). Format for new skills: `agent_skills_specification.md`. The third-party Graphify skill lives in `.claude/skills/graphify/` (`graphify_knowledge_graph.md`).
3. **LLM-Wiki (`context/domain_wiki.md`):** The engine contracts (aria2 JSON-RPC, Transmission RPC, rclone rc) and their measured quirks, link routing, the engine sandbox, quarantine, Finder volumes, folder sync, and the macOS integration.
4. **Code-Graph (`context/code_graph_wiki.md`):** Symbols, module dependencies, hubs and impact paths, regenerated from Graphify (`graphify_knowledge_graph.md`), with the hand-maintained impact rows checked against the graph.

## 3. Four-Tier Hierarchy (L0–L3) in Descarcator

The global `CLAUDE.md` extends the upstream conversation tiers to project state; this repository follows that mapping (see also the table in `.agents/AGENTS.md`):

- **L0 Conversation / Execution Logs:** Session transcripts, `swift test` output, and command traces. Inside the app: `AppLog` entries (unified log subsystem `com.babadogantech.descarcator` and the user-only file `~/Library/Logs/Descarcator/Descarcator.log`) and the engines' output tails (`EngineLogBook`, the Message Log).
- **L1 Atom:** The constants listed in the L1 row of `.agents/AGENTS.md`, such as `EngineLaunch.readinessTimeout`, `EngineProcess.terminateGracePeriod`, the refresh intervals, `LinkClassifier.maxLinks`, `DiskSpace.maxReserve` and the parser limits of `TorrentMetainfo` and `MetalinkDocument`.
- **L2 Scenario:** `AppModel` runtime state (`EngineState`, transfers, records, browser sessions, Finder volumes) and `AppSettings` preferences in `UserDefaults`, `transfers.json`, `history.json` and the engine state folders, documented in `.agents/context/symbolic_memory_graph.md`.
- **L3 Core / Persona:** `.agents/AGENTS.md` constitutional invariants, the rules in `.agents/rules/`, and `user_rejected_spec.md`.
