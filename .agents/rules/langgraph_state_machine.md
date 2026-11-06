# LangChain/LangGraph 1.x Cyclic State Machine Standard (`langgraph_state_machine.md`)

> **Upstream Source:** <https://github.com/langchain-ai/langgraph> (official docs: <https://docs.langchain.com/oss/python/langgraph/graph-api>, <https://docs.langchain.com/oss/python/langgraph/persistence>)
> **Version / Date:** GitHub release `langgraph==1.2.20` (2026-11-05)
> **Last Reviewed:** 2026-11-06
> **Change Summary:** 2026-11-06: re-checked at the source (roadmap item 431): release `langgraph==1.2.20` (2026-11-05) followed 1.2.19 with an ID for each `interrupt()` call in a task and a strict resume mode that rejects stale interrupt answers, added to the checkpointer bullet; the README description, MIT license and the graph-API docs (State, reducers, compiling, the 10,007 super-step recursion limit since 1.1.4) are unchanged. 2026-11-04: rewritten to the current standard; upstream summary taken unchanged from the 2026-11-03 standards review (the text Arhivar's rule set recorded the same day; no new fetch); Descarcator requirements rewritten for coding agents and for the app's documented state graphs (Descarcator ships no LangGraph runtime).

---

## Upstream Summary

- LangGraph is an MIT-licensed "low-level orchestration framework and runtime for building, managing, and deploying long-running, stateful agents". It can be used without LangChain.
- A graph has a shared **State** (a `TypedDict`, Pydantic model, or dataclass schema, with one reducer per key), **nodes** that do the work, and normal or conditional **edges** that pick the next node. Graphs can loop, run in super-steps, and must be compiled before use.
- The recursion limit caps super-steps per run (default 10,007 since 1.1.4); hitting it raises `GraphRecursionError`.
- Checkpointers persist a thread's graph state as checkpoints, which the docs tie to human-in-the-loop workflows, time travel, and fault tolerance. Durable execution lets agents resume from where they left off after failures. Since 1.2.20 each `interrupt()` call in a task gets its own ID, and a strict resume mode rejects stale interrupt answers.

## Core Requirements

1. **The App's State Graphs Are Explicit:** The engine state machine, the transfer state machine, the Finder volume states, the single-flight refresh pipeline (`AppModel.refresh`, `refreshInFlight`) and the engine sandbox grants are documented in `.agents/context/symbolic_memory_graph.md`. A change that adds or removes a transition updates that graph in the same change, and cancellation, an engine exit or an error must leave `AppModel`, `transfers.json` and the download folders in a consistent state.
2. **Agent State Is Written Down:** An agent keeps its plan, the files it touched, and the last test result as explicit state (task list or handoff note), so another session can resume without guessing.
3. **Loops Are Bounded:** The edit–test cycle stops after three consecutive failures on the same issue; the agent reverts unstable edits and asks the user (3-Strike Rule).
4. **Interrupt Before Side Effects:** Like a human-in-the-loop interrupt, the loop pauses for user approval before commits, pushes, tags, packaging or engine rebuilds.
5. **Know the Restore Point:** Before a multi-file change, check `git status` so the prior state is known; commit only when the user asks.
