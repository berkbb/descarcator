# Arize AI OpenInference Specification

- **Source:** Arize AI / OpenTelemetry (2024-2026)
- **Version / Publication Date:** 2026.04
- **Last Review Date:** 2026-10-24
- **Change Summary:** Adopted for `descarcator-mac-universal` governance.

---

## 1. Overview

Defines observable state transitions and diagnostic error reporting.

## 2. Application in Descarcator

- Summarize subprocess failures cleanly via `EngineProcess.diagnostic(lines:)` and `AppSettings.engineError(_:)` (deceptive characters made visible) without leaking user data.
