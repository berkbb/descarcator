# Mistral AI Tool Binding Standard

- **Source:** Mistral AI (2025-2026)
- **Version / Publication Date:** 2026.04
- **Last Review Date:** 2026-10-24
- **Change Summary:** Adopted for `descarcator-mac-universal` governance.

---

## 1. Overview

Defines strongly typed schemas and contracts for binding external tools and CLI binaries.

## 2. Application in Descarcator

- Encapsulate every engine launch option in `Aria2Configuration`, `TransmissionConfiguration` and `RcloneService` and every RPC method in `Aria2Client`, `TransmissionClient` and `RcloneClient` (`Sources/DescarcatorCore/`).
- Parse structured CLI outputs (engine JSON responses, `--version` output, build-script `KEY=value` output) through dedicated, unit-tested parsers.
