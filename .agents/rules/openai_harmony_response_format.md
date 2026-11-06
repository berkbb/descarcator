# OpenAI Harmony Response Format Standard (`openai_harmony_response_format.md`)

> **Upstream Source:** <https://github.com/openai/harmony> (release record: repository tags and PyPI `openai-harmony`)
> **Version / Date:** `openai-harmony` 0.0.8, released 2025-11-05 (tag `v0.0.8`; GitHub Releases lists no entries)
> **Last Reviewed:** 2026-11-06
> **Change Summary:** 2026-11-06: re-checked at the source (roadmap item 431): the latest tag and PyPI version are still `v0.0.8` / 0.0.8 of 2025-11-05, GitHub Releases still lists no entries, and the README's format description and Apache-2.0 license are unchanged; no change. 2026-11-04: rewritten to the current standard; upstream summary taken unchanged from the 2026-11-03 standards review (the text Arhivar's rule set recorded the same day; no new fetch); Descarcator requirements rewritten; recorded as out of scope (Harmony applies only to the open-weight gpt-oss models, and neither this repository nor Descarcator uses them).

---

## Upstream Summary

- Harmony is the response format for OpenAI's open-weight gpt-oss models. The README says gpt-oss should not be used without it, because the models will not work correctly. Inference providers such as Hugging Face, Ollama and vLLM apply the format for the caller.
- Messages carry the roles system, developer, user and assistant, each wrapped in `<|start|>` and `<|end|>` tokens.
- There are three channels: `analysis` (chain of thought), `commentary` (tool-calling preambles) and `final` (regular responses). Every message must name its channel.
- Tools are declared in the developer message under a namespace, using TypeScript-style definitions. Calls to them go to the `commentary` channel.
- The library renders and parses the format. Its core is written in Rust, it has Python bindings, and it is licensed Apache-2.0.

## Core Requirements

1. **Not Applicable to This Repository:** Descarcator runs no model inference and renders no prompts. The agents working on this repository are not gpt-oss models. Do not add `openai-harmony` or any other Harmony renderer to `Package.swift` or `Scripts/`.
2. **If a gpt-oss Agent Is Used Later:** Its `commentary` tool calls follow the same consent rules as any other tool call (`model_context_protocol.md`, `openai_model_spec.md`). Formatting is left to the inference provider.
