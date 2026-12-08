---
name: upstream-check
description: Check Descarcator's tracked reference code base, Prism Download Manager (GitHub FortoGraphy/prism-download-manager), for changes since the last review, classify them, apply the approved ones clean-room and record the reviewed commit. Use when the user says "kontrol et", "upstream'e bak", "Prism'de yeni ne var", "yeni özellikleri getir", "check upstream" or "sync upstream".
---

Read `.agents/AGENTS.md`, then follow `.agents/skills/upstream_sync_skill.md` step by step.
Start with `./Scripts/sync_upstream.sh --check`; it changes no files.
