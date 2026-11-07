# Mistral AI Function Calling, Agents SDK & Managed Agents Standard (`mistral_function_calling.md`)

> **Upstream Source:** <https://docs.mistral.ai/capabilities/function_calling/> (agents: <https://docs.mistral.ai/agents/introduction>, migration guide <https://docs.mistral.ai/studio/agents/getting-started/from-agents-api>, earlier Agents API overview <https://docs.mistral.ai/studio/agents/deprecated/overview>)
> **Version / Date:** Undated documentation pages (footer "Mistral AI © 2026"), content as read on 2026-11-06; Managed Agents and the Agents SDK are marked public preview
> **Last Reviewed:** 2026-11-06
> **Change Summary:** 2026-11-07: title updated to name the Agents SDK and Managed Agents. 2026-11-06: re-checked at the source (roadmap item 431): the function calling page is unchanged (five steps, tool format, `tool_choice`, `parallel_tool_calls`, `role: "tool"` results), but the agents introduction URL now describes Managed Agents and the Agents SDK in public preview, the migration guide says the Agents SDK replaces the Agents and Conversations API, and the earlier Agents API overview sits in a deprecated section; the Agents API bullet was rewritten to match. 2026-11-04: rewritten to the current standard and renamed to the current upstream name with `git mv` (`git log --follow` shows the former file name); upstream summary taken unchanged from the 2026-11-03 standards review (the text Arhivar's rule set recorded the same day; no new fetch); Descarcator requirements rewritten for tool calls and the engines' RPC contracts (Descarcator makes no model calls).

---

## Upstream Summary

- Function calling has five steps: the developer defines tools, the user asks, the model generates function arguments, the developer executes the function, and the model answers from the result. The model may chain another tool call before answering.
- Each tool is a JSON object with `"type": "function"` and a `function` block holding `name`, `description`, and a JSON Schema `parameters` object with `properties` and `required`.
- The docs say "the function execution lies on the user/developer side"; the model does not run the function itself.
- `tool_choice` is `auto` (default), `any` (forces tool use), or `none`. `parallel_tool_calls` defaults to `true`; `false` forces single calls. Results go back as a `role: "tool"` message with the function `name`, `content`, and a `tool_call_id` matching the call's `id`.
- Managed Agents and the Agents SDK (`mistralai-agents`, public preview, so the API and limits may change) run an agent on its own for long periods in a stateful session that keeps every message, tool call, and result; after a crash, a turn continues from its last finished model or tool call.
- The migration guide says the Agents SDK replaces the Agents and Conversations API (`client.beta.agents`, `client.beta.conversations`): an agent becomes an `agents.Agent` object in the caller's process, conversations become sessions, handoffs become subagents (`agents.Subagent`), connectors are added by name, code execution uses `agents.MistralSandbox()`, and tool approval is set with `permission_mode` or `permission_policy`.
- The earlier Agents API overview (built-in code execution, web search, image generation, and document library tools, persistent conversations, and handoffs between agents) is kept in a deprecated section for existing integrations; no removal date is given.

## Core Requirements

1. **Proposals Are Not Executions:** Descarcator has no model tool binding. For coding agents, a planned tool call is a proposal; deleting files, rewriting persisted data, engine rebuilds and releases stay with the user.
2. **External Contracts Are Checked:** The engines' control interfaces are this repository's tool contracts: aria2 JSON-RPC (`Aria2Client`, options built by `Aria2Configuration`), the Transmission RPC (`TransmissionClient`, `TransmissionConfiguration`, the `X-Transmission-Session-Id` handshake), the rclone rc API (`RcloneClient`, `RcloneService`), the `--version` output read by `EngineLocator.parseVersion`, and the `KEY=value` output of the engine scripts. After an engine update, check them against the upstream documentation and release notes, a read-only call to the bundled engine, and the live suites (`LiveEngineTests`, `TorrentLiveTests`, `EngineSandboxLiveTests`), never from memory.
3. **Every Result Traces to Its Call:** Each reported outcome names the command or test that produced it, the way `tool_call_id` ties a result to its call.
4. **Parallel Calls Only for Independent Work:** Run tool calls in parallel only when they are independent reads; dependent edits and checks run in order.
