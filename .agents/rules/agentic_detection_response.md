# Uber Agentic AI Detection and Response Standard (`agentic_detection_response.md`)

> **Upstream Source:** <https://github.com/uber/ADR>
> **Version / Date:** Tag `sensor-v1.0.0` (2026-07-31), the only tag; GitHub Releases lists one release, "ADR Sensor v1.0.0" (same tag and date, Latest), the first public release of the Python sensor package. License: Apache License 2.0 (vendored `Detection/benchmark/agentdojo/` is MIT).
> **Last Reviewed:** 2026-11-06
> **Change Summary:** 2026-11-06: re-checked at the source (roadmap item 431): still one tag, `sensor-v1.0.0`; the 2026-11-03 record that GitHub Releases lists no entries was wrong (the releases page and the API list "ADR Sensor v1.0.0" of 2026-07-31), corrected in the version line; the description, components, ADR-Bench figures and license are unchanged. 2026-11-04: rewritten to the current standard; upstream summary taken unchanged from the 2026-11-03 standards review (the text Arhivar's rule set recorded the same day; no new fetch); Descarcator requirements rewritten for agent sessions on this repository (product-side safeguards stay in `owasp_agentic_security.md` and `meta_purple_llama_safety.md`; Descarcator does not ship or run ADR).

---

## Upstream Summary

- ADR "secures enterprise AI agents through observability, security benchmarking, and threat detection". It is deployed at Uber.
- Discovery inventories the AI apps, CLI agents, IDE extensions, model runtimes and MCP servers on an endpoint. The Sensor collects and normalizes telemetry from Claude Code, Cursor, Codex, GitHub Copilot CLI and others.
- Detection has two tiers: high-recall triage, then deeper reasoning on suspicious sessions. ADR-Bench lists 300+ tasks, 134 MCP servers and all 17 agent attack techniques.
- The Explorer red-teaming engine "is not included here". Prevention "is not included in the current open-source release".

## Core Requirements

1. **Legible Sessions:** ADR detects threats from session telemetry, so agents keep their actions visible. That means no encoded or obfuscated commands, no disabling of hooks (including the Graphify `PreToolUse` hook in `.claude/settings.json`), shell history or logs, and no side effects hidden inside generated scripts.
2. **No Secrets in Sessions:** Agents never print, echo or paste tokens, SSH keys, API keys, passwords, the rclone configuration password, proxy passwords or OAuth client secrets into commands, prompts, commits or logs. This complements the product-side credential protection in `meta_purple_llama_safety.md`.
3. **No Telemetry:** Descarcator's network traffic is the work the user starts or turns on: downloads and uploads through aria2, Transmission (peers, trackers, DHT) and rclone remotes, rclone's browser sign-ins, and the weekly blocklist update when the user enabled a blocklist. The engines' control channels stay on `127.0.0.1`; the app has no telemetry, crash reporting or update check. Adding a sensor, telemetry or upload path breaks the on-device rule in `apple_app_intents_agent.md` and needs an explicit user decision.
