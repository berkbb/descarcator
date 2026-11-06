# Microsoft Agent Framework Multi-Agent Orchestration Standard (`microsoft_agent_framework.md`)

> **Upstream Source:** <https://github.com/microsoft/agent-framework> (official docs: <https://learn.microsoft.com/en-us/agent-framework/overview/>)
> **Version / Date:** GitHub releases `python-1.24.0` and `dotnet-1.27.0` (both 2026-10-30); Learn overview page `ms.date` 2026-10-23
> **Last Reviewed:** 2026-11-06
> **Change Summary:** 2026-11-06: re-checked at the source (roadmap item 431): `python-1.24.0` and `dotnet-1.27.0` (2026-10-30) are still the latest releases, the Learn overview keeps `ms.date` 2026-10-23, the Go public preview, the function-over-agent advice and the successor statement, and the earlier framework's README still says archived while its repository is still not in archived state; the overview's four areas, including the Harness Agent, were added to the summary. 2026-11-04: rewritten to the current standard and renamed to the current upstream name with `git mv` (`git log --follow` shows the former file name); upstream summary taken unchanged from the 2026-11-03 standards review (the text Arhivar's rule set recorded the same day; no new fetch); Descarcator requirements rewritten (Descarcator ships no agent framework).

---

## Upstream Summary

- Microsoft Agent Framework is an open, multi-language framework for building production AI agents and multi-agent workflows. Python and .NET live in the main repository; the Go SDK lives in `microsoft/agent-framework-go` and the Learn docs mark it public preview.
- The Learn overview names four areas: Agents; a Harness Agent with built-in planning and todo tracking, context compaction, file access and memory, tool approval, and observability for long multi-step tasks; Workflows; and Integrations.
- Workflows connect agents and functions through explicit execution paths, using graph-based patterns such as sequential, concurrent, handoff, and group collaboration. They support checkpointing, streaming, human-in-the-loop control, and time-travel, with OpenTelemetry tracing.
- The Learn docs advise a workflow when a process has well-defined steps or several agents must coordinate, and add: "If you can write a function to handle the task, do that instead of using an AI agent."
- The Learn docs call the framework the direct successor of Semantic Kernel and of Microsoft's earlier multi-agent research framework, built by the same teams. That framework's README marks it archived and no longer maintained and sends new users here (its GitHub repository itself was not in archived state on 2026-11-03).
- The docs make builders responsible for reviewing data shared with third-party systems and for their own responsible AI mitigations.

## Core Requirements

1. **Functions Over Agents in the App:** Descarcator ships no agents or workflows. Engine configuration, the RPC clients, the mappers and `EngineSandbox` stay deterministic Swift code; adding an agent runtime needs an explicit user decision.
2. **Explicit Handoffs:** Work passed between sessions or subagents states the goal, the files touched, the latest `swift test` result, and what is not done or not verified. The receiver re-reads `.agents/AGENTS.md`, shares context through `.agents/context/` rather than ad-hoc assumptions, and treats the sender's conclusions as unverified.
3. **One Writer per File:** Parallel agents get disjoint file scopes and separate worktrees; two agents never edit the same file in one round.
4. **Human Approval at Side Effects:** Commits, pushes, tags, `Scripts/package.sh` and engine rebuilds into `Vendor/` pause for the user's approval; one approval does not cover the next action.
5. **Current Names Only:** New rules and docs reference Microsoft Agent Framework; the retired predecessor names listed in the global `CLAUDE.md` are not used.
