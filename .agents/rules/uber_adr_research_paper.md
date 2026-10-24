# Uber ADR Research Paper (arXiv:2605.17380, MLSys 2026 Industry Track)

- **Source:** Uber MLSys 2026 Industry Track (arXiv:2605.17380)
- **Version / Publication Date:** 2026.04
- **Last Review Date:** 2026-10-24
- **Change Summary:** Adopted for `descarcator-mac-universal` governance.

---

## 1. Overview

Documents the Sensor/Explorer/Detector architecture for securing tool-invoking systems against untrusted inputs.

## 2. Application in Descarcator

- Maintain adversarial test coverage (`EngineModelTests`, `LiveEngineTests`, `AppModelTests`) against hostile names, crafted engine responses, configuration injection (newlines in aria2 values) and path escapes (`DownloadTrash.check`).
