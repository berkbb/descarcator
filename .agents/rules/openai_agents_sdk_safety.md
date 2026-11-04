# OpenAI Agents SDK Guardrails & Tool Safety Standard (`openai_agents_sdk_safety.md`)

> **Upstream Source:** <https://github.com/openai/openai-agents-python>
> **Version / Date:** 2026 Stable
> **Last Reviewed:** 2026-11-04
> **Change Summary:** 2026-11-04: rewritten to the current standard and renamed to the current upstream name with `git mv` (`git log --follow` shows the former file name) from the 2026-11-03 standards set, whose file for this standard was last checked upstream on 2026-10-31 and carries no upstream summary; no new fetch, so none is added; Descarcator requirements rewritten.

---

## Core Requirements

1. **Pre-Execution Tripwires:** Every engine launch is built by its configuration type (`Aria2Configuration`, `TransmissionConfiguration`, `RcloneService`; `TorrentCreator` for `transmission-create`) as an argument array without secrets and runs under its `sandbox-exec` profile through `SandboxLaunch` unless the user turned that engine's sandbox off; when the sandbox cannot start it, the engine stays stopped and the user is asked. Every RPC goes through `LoopbackTransport` (`127.0.0.1` only) with the launch's random secret. Addresses from other apps pass `IncomingLinks` and `BrowserLinkRequest` and only fill the Add Links sheet (AGENTS.md invariant 16); torrents and uploads check their destination names first, and free space is checked against the `DiskSpace` reserve.
2. **Post-Execution Validation:** Engine responses are mapped (`Aria2Mapper`, `TransmissionMapper`, rclone records) and decoded with defaults before use; a finished download is quarantined (`DownloadQuarantine.apply`) before it is opened or extracted, and a checksum mismatch fails and is never opened; engine output passes `LogScrubber` before it reaches a log or the UI.
3. **Engines Never Delete User Data:** Transmission removal always sends `delete-local-data: false`; only `DownloadTrash` moves a transfer's own items to the Trash after `DownloadTrash.check`.
