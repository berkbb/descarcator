# OpenAI Swarm Tool Safety Protocol

- **Source:** OpenAI (2025-2026)
- **Version / Publication Date:** 2026.04
- **Last Review Date:** 2026-10-24
- **Change Summary:** Adopted for `descarcator-mac-universal` governance.

---

## 1. Overview

Sets strict safeguards for validating arguments, sandboxing subprocesses, and executing tool calls.

## 2. Application in Descarcator

- Engine secrets (aria2 `rpc-secret`, Transmission RPC password, rclone rc password) never appear on a command line: they go through 0600 configuration files or environment variables.
- Every RPC endpoint binds to `127.0.0.1` only; `LoopbackTransport` refuses any other host so credentials cannot leave the Mac.
- Engines never delete user data: Transmission removal always sends `delete-local-data: false`; only `DownloadTrash.moveToTrash` moves a transfer's own items to the Trash after `DownloadTrash.check`.
