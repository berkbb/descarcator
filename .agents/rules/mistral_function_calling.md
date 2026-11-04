# Mistral AI Function Calling & Agents API Standard (`mistral_function_calling.md`)

> **Upstream Source:** <https://docs.mistral.ai/capabilities/function_calling/> (Agents API: <https://docs.mistral.ai/agents/introduction>)
> **Version / Date:** Undated documentation pages (footer "Mistral AI © 2026"), content as read on 2026-11-03
> **Last Reviewed:** 2026-11-04
> **Change Summary:** 2026-11-04: rewritten to the current standard and renamed to the current upstream name with `git mv` (`git log --follow` shows the former file name); upstream summary taken unchanged from the 2026-11-03 standards review (the text Arhivar's rule set recorded the same day; no new fetch); Descarcator requirements rewritten for tool calls and the engines' RPC contracts (Descarcator makes no model calls).

---

## Upstream Summary

- Function calling has five steps: the developer defines tools, the user asks, the model generates function arguments, the developer executes the function, and the model answers from the result. The model may chain another tool call before answering.
- Each tool is a JSON object with `"type": "function"` and a `function` block holding `name`, `description`, and a JSON Schema `parameters` object with `properties` and `required`.
- The docs say "the function execution lies on the user/developer side"; the model does not run the function itself.
- `tool_choice` is `auto` (default), `any` (forces tool use), or `none`. `parallel_tool_calls` defaults to `true`; `false` forces single calls. Results go back as a `role: "tool"` message with the function `name`, `content`, and a `tool_call_id` matching the call's `id`.
- The Agents API adds built-in connector tools (code execution, web search, image generation, document library), persistent conversations, and handoffs that let agents call other agents.

## Core Requirements

1. **Proposals Are Not Executions:** Descarcator has no model tool binding. For coding agents, a planned tool call is a proposal; deleting files, rewriting persisted data, engine rebuilds and releases stay with the user.
2. **External Contracts Are Checked:** The engines' control interfaces are this repository's tool contracts: aria2 JSON-RPC (`Aria2Client`, options built by `Aria2Configuration`), the Transmission RPC (`TransmissionClient`, `TransmissionConfiguration`, the `X-Transmission-Session-Id` handshake), the rclone rc API (`RcloneClient`, `RcloneService`), the `--version` output read by `EngineLocator.parseVersion`, and the `KEY=value` output of the engine scripts. After an engine update, check them against the upstream documentation and release notes, a read-only call to the bundled engine, and the live suites (`LiveEngineTests`, `TorrentLiveTests`, `EngineSandboxLiveTests`), never from memory.
3. **Every Result Traces to Its Call:** Each reported outcome names the command or test that produced it, the way `tool_call_id` ties a result to its call.
4. **Parallel Calls Only for Independent Work:** Run tool calls in parallel only when they are independent reads; dependent edits and checks run in order.
