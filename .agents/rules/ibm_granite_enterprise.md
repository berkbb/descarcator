# IBM Granite Enterprise Agent Standard

- **Source:** IBM Research (2025-2026)
- **Version / Publication Date:** 2026.04
- **Last Review Date:** 2026-10-24
- **Change Summary:** Adopted for `descarcator-mac-universal` governance.

---

## 1. Overview

Applies enterprise-grade supply-chain verification, license compliance, and auditability.

## 2. Application in Descarcator

- Verify every downloaded engine source tarball or release binary via SHA-256 (pinned in the build scripts, cross-checked against a second source), then the built binary via `lipo`, `otool -L` (macOS system libraries only) and version checks in `Scripts/build-aria2.sh`, `Scripts/build-transmission.sh` and `Scripts/fetch-rclone.sh`.
- Record engine provenance in `Vendor/<engine>/SOURCE.txt` and preserve `THIRD_PARTY_NOTICES.md`.
