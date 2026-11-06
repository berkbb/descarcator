# OpenInference Specification Standard (`openinference_specification.md`)

> **Upstream Source:** <https://github.com/Arize-AI/openinference> (specification: <https://arize-ai.github.io/openinference/spec/>)
> **Version / Date:** The specification shows no version number; `openinference-semantic-conventions` 0.1.43 (PyPI, 2026-10-29) is the latest Python conventions package
> **Last Reviewed:** 2026-11-06
> **Change Summary:** 2026-11-06: re-checked at the source (roadmap item 431): `openinference-semantic-conventions` 0.1.43 (2026-10-29) is still the latest Python conventions package; the 11 span kinds, the masking rule, the `OPENINFERENCE_HIDE_*` variables (all default `False`, code-level `TraceConfig` first) and the README's transport and collector statements are unchanged; the specification page now opens by calling itself a semantic convention specification built on OpenTelemetry whose traces are valid OTLP traces, added to the summary. 2026-11-04: rewritten to the current standard; upstream summary taken unchanged from the 2026-11-03 standards review (the text Arhivar's rule set recorded the same day; no new fetch); Descarcator requirements rewritten, using the span kinds as a checklist for honest reporting (Descarcator has no LLM and emits no traces).

---

## Upstream Summary

- OpenInference is "a set of conventions and plugins that is complementary to OpenTelemetry to enable tracing of AI applications." The specification page calls it a semantic convention specification for AI application observability, built on OpenTelemetry, and says every OpenInference trace is a valid OTLP trace. The README says the specification is transport- and file-format-agnostic and works with Arize Phoenix, Arize AX, or any OpenTelemetry-compatible collector.
- Each span carries `openinference.span.kind`, one of 11 kinds: LLM, AGENT, CHAIN, TOOL, RETRIEVER, RERANKER, EMBEDDING, GUARDRAIL, EVALUATOR, PROMPT, and DECISION. Attribute names use dot-separated namespaces such as `llm.input_messages`.
- Prompts and completions "must be maskable before export". `OPENINFERENCE_HIDE_*` environment variables (for example `OPENINFERENCE_HIDE_INPUTS`, `OPENINFERENCE_HIDE_OUTPUTS`, `OPENINFERENCE_HIDE_LLM_TOOLS`) default to `False`, and code-level `TraceConfig` overrides them.
- Semantic-convention packages exist for Python, JavaScript, Java, and Go.

## Core Requirements

1. **Report Every Span Kind Honestly:** Each TOOL step (a command run) is reported with its real outcome; a GUARDRAIL that blocked an action (a sandbox denial, a failed check, a denied permission) is reported as blocked, not left out; an EVALUATOR result (`swift test`) is quoted, not paraphrased into a pass.
2. **Never Quiet the Log:** Do not downgrade `AppLog` `.error` or `.warning` entries to `.info`, or drop them, to make a run look clean; the App Log window (`AppLogView`) and the engines' Message Log must show what happened.
3. **Mask by Default:** An `AppLog` summary an agent adds never contains an address, path, file or remote name, a secret or engine output; details go only to the private detail (`.private` in the unified log), and both pass `LogScrubber` with the engines' per-launch RPC secrets and the proxy passwords (`AppLogTests`, `EngineLogTests`). Test fixtures use dummy data.
4. **No Exporter in the App:** `AppLog` writes to the unified log subsystem `com.babadogantech.descarcator` and the user-only file `~/Library/Logs/Descarcator/Descarcator.log` (0600, folder 0700); the engines' own logs stay in their pipes and in that folder. Adding OpenInference, OpenTelemetry, or any trace exporter breaks the on-device rule in `apple_app_intents_agent.md` and needs an explicit user decision.
5. **Agent-Side Tracing Stays Masked:** If the user approves tracing for agent tooling outside the app, it uses a local collector with `OPENINFERENCE_HIDE_INPUTS` and `OPENINFERENCE_HIDE_OUTPUTS` set to true.
