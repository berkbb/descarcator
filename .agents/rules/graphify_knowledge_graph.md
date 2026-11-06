# Graphify Labs Codebase Knowledge Graph Standard (`graphify_knowledge_graph.md`)

> **Upstream Source:** <https://github.com/Graphify-Labs/graphify> (PyPI: `graphifyy`; Apache-2.0, see `.claude/skills/graphify/LICENSE` and `NOTICE`)
> **Version / Date:** Upstream graphifyy 0.9.103 (PyPI and GitHub tag `v0.9.103`, 2026-11-05); this repository's skill (`.claude/skills/graphify/.graphify_version`) and graph were installed and built with 0.9.101 (`uv tool install graphifyy`)
> **Last Reviewed:** 2026-11-06
> **Change Summary:** 2026-11-06: re-checked at the source (roadmap item 431): 0.9.102 (2026-11-03) and 0.9.103 (2026-11-05) followed 0.9.101. They let `graphify query` read `query_budget` and `query_depth` from `.graphifyrc` (with a new `--depth` flag), make `graphify update` re-extract only files whose content changed, and refine the search hooks; principles 4 and 6 note this. The installed skill and hook stay at 0.9.101 until the user updates them. 2026-11-04: initial adoption in Descarcator. `.graphifyrc` (`key=value` format) and `.graphifyignore` added, `graphify-out/` and `.claude/worktrees/` git-ignored, the first code-only offline build regenerated `.agents/context/code_graph_wiki.md`, the project-scoped Claude Code skill and `PreToolUse` hook installed (`graphify install --project --platform claude`), the `graph.json` merge attribute added to `.gitattributes`, and the skill's Apache-2.0 license recorded in `THIRD_PARTY_NOTICES.md`. The git hooks and merge driver of `graphify hook install` were not installed (Section 2).

---

## 1. Core Principles

1. **Graph-First Code Navigation:** The repository's code (Swift, shell, Python and the browser extension's JavaScript, through local tree-sitter AST) is turned into a queryable knowledge graph with `EXTRACTED` and `INFERRED` edge provenance and Leiden community detection.
2. **Query Before Grep:** When `graphify-out/graph.json` exists, query it (`graphify query`, `graphify path`, `graphify explain`, `graphify affected`) before broad search-style tool calls, and read raw files only for the lines the graph located. Put this rule in every subagent prompt that explores code. A name used in several files is ambiguous (exit code 3); retry with `<path>::<symbol>` or the node id the answer lists.
3. **Artifact Sync:** Outputs live in `graphify-out/` (`graph.json`, `graph.html`, `GRAPH_REPORT.md`) and feed the Code-Graph Memory Asset (`.agents/context/code_graph_wiki.md`). `graphify-out/` is git-ignored and regenerable; never commit it.
4. **Privacy Boundary:** Only code parsing is local (tree-sitter, no LLM). A full build (`/graphify .` in an agent, or `graphify extract` without `--code-only`) sends docs and images to the host assistant's model or to the backend set by `GRAPHIFY_BACKEND`; use `GRAPHIFY_BACKEND=ollama` when that pass must stay local. This repository builds code-only and offline. Privacy is set through the environment, not `.graphifyrc`, which in the installed 0.9.101 only accepts `viz_node_limit` and `language.<ext>=<language>` (0.9.102 adds `query_budget` and `query_depth` for `graphify query`, neither a privacy setting):
   ```bash
   GRAPHIFY_NO_TIPS=1 GRAPHIFY_QUERY_LOG_DISABLE=1 GRAPHIFY_BACKEND=off graphify extract . --code-only
   GRAPHIFY_BACKEND=off graphify cluster-only . --no-label
   ```
   `GRAPHIFY_BACKEND=off` stops graphify from picking an LLM backend from ambient API keys; `--no-label` keeps community naming local. Never enable the hosted Graphify platform unless the user asks for it.
5. **Ignore List Before the First Build:** `.graphifyignore` excludes build outputs (`.build/`, `build/`, `dist/`, `.swiftpm/`, `*.dmg`, bundles, `__pycache__/`), `graphify-out/`, all of `.claude/` (agent worktrees live in `.claude/worktrees/`), all of `Vendor/` (the engine binaries, licenses and provenance), and credential or private-data patterns (`.secrets/`, `.env*`, keys, certificates, keychains, `rclone.conf` and other `*.conf`, `*.csv`, `*.sql`, `*.xlsx`, and downloaded `.torrent`, Metalink and `.aria2` files). graphify also honours `.gitignore`.
6. **Refresh After Structural Changes:** After a change that adds, moves or deletes types, run `graphify update .` (code only, no LLM; add `--force` when code was deleted; from 0.9.102 it re-extracts only files whose content changed, with the same graph as a full rebuild), then `cluster-only` as above, and update sections 1–2 of `code_graph_wiki.md`.

## 2. Agent Integration (installed in this repository)

| Piece | Installed by | Files |
| :--- | :--- | :--- |
| Project-scoped skill (`/graphify`) | `graphify install --project --platform claude` | `.claude/skills/graphify/` (with `LICENSE`, `LICENSE-MIT` and `NOTICE` copied from the package's `dist-info/licenses`), `.claude/CLAUDE.md` |
| Claude Code rules and `PreToolUse` hook (`Bash|Grep` search, `Read|Glob` read; reminder only, not `--strict`) | same command | `CLAUDE.md`, `.claude/settings.json` |
| `graph.json` merge attribute | added by hand | `.gitattributes` line `graphify-out/graph.json merge=graphify` (git falls back to its normal merge while no `merge.graphify` driver is configured) |

- **Not installed: `graphify hook install`.** It writes post-commit, post-checkout, post-merge and post-rewrite hooks into the repository's shared `.git/hooks` and a `merge.graphify` driver into `.git/config`. Both are shared by the main checkout and every agent worktree, so each commit or checkout in any worktree would rebuild a graph there, including worktrees whose `.gitignore` does not yet ignore `graphify-out/`. Run it once in the main checkout only when the user decides to; until then refresh by hand (principle 6).
- A global `graphify install`, other platforms (`gemini`, `codex`, `cursor`) or `--strict` only when the user asks for them.
- The skill files are third-party content: keep the license copies next to them when the skill is updated, and keep the Graphify section of `THIRD_PARTY_NOTICES.md` in step with `.claude/skills/graphify/.graphify_version`.
- `.gitignore` ignores `.claude/worktrees/` and `.claude/settings.local.json`; only the files listed above are tracked under `.claude/`.

## 3. Application in Descarcator

- Build: 322 code files scanned (319 yield nodes: 302 Swift, 13 shell, 2 Python, 1 JavaScript, 1 JSON) → 8,587 nodes, 25,892 edges, 226 communities at commit `57b6e67` (2026-11-04); see `code_graph_wiki.md` for hubs and known gaps (five Swift files are only partly parsed, `Scripts/dev/strings_source.py` yields no symbols).
- Graph answers do not replace the constitutional checks in `.agents/AGENTS.md`: a change to engine configuration, `EngineSandbox`, `LoopbackTransport`, `DownloadQuarantine`, `DownloadTrash` or persistence still needs its tests, and `graphify affected "<type>"` is the starting point for finding them.
