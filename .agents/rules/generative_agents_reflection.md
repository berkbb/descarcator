# Stanford Generative Agents Memory Reflection Standard (`generative_agents_reflection.md`)

> **Upstream Source:** <https://github.com/joonspk-research/generative_agents> — paper "Generative Agents: Interactive Simulacra of Human Behavior", Joon Sung Park, Joseph C. O'Brien, Carrie J. Cai, Meredith Ringel Morris, Percy Liang, Michael S. Bernstein (<https://arxiv.org/abs/2304.03442>)
> **Version / Date:** arXiv v2, 2023-08-06 (v1 2023-04-07); UIST '23 per the repository README; the repository has no tagged releases
> **Last Reviewed:** 2026-11-06
> **Change Summary:** 2026-11-06: re-checked at the source (roadmap item 431): arXiv still lists v2 (2023-08-06); the repository still has no releases or tags, was last pushed on 2024-08-05, and its README still cites UIST '23 and names no follow-up; no body change. 2026-11-04: rewritten to the current standard; upstream summary taken unchanged from the 2026-11-03 standards review (the text Arhivar's rule set recorded the same day; no new fetch); Descarcator requirements rewritten to add evidence-linked reflection on top of `.agents/context/reflexion_memory_log.md` (Descarcator runs no generative agents).

---

## Upstream Summary

- The architecture keeps a complete natural-language record of an agent's experiences (the memory stream), synthesizes those memories into higher-level reflections over time, and retrieves them dynamically to plan behavior.
- Retrieval scores each memory as a weighted sum of recency (exponential decay since last access), importance (a 1–10 rating given when the memory is created), and relevance (embedding cosine similarity to the current query).
- Reflection is periodic, not per event: it runs when the summed importance of the latest events passes a threshold (150 in the implementation). A stored reflection keeps pointers to the memories it cites, and reflections can build on other reflections.
- In the paper's ablation, observation, planning, and reflection each contributed critically to believable behavior.
- Not stated on the canonical page, so not adopted here: a "genagents" 2024 follow-up. The separate `joonspk-research/genagents` repository cites a 2024 paper ("Generative Agent Simulations of 1,000 People") but does not call itself a follow-up, and the canonical README does not link it.

## Core Requirements

1. **Episodes Stay Where They Are:** Single outcomes and lessons keep going into `reflexion_memory_log.md` in its existing numbered `## Episode N:` format. This file only adds the reflection layer above them.
2. **Reflect on a Trigger:** Write a reflection when at least three episodes share a root cause (for example engine RPC fields or statuses that differed from the documentation, `sandbox-exec` path resolution, SwiftUI environment or layout crashes, or tests that touched the user's real Library) or when the user asks; not after every task.
3. **Cite the Evidence:** A reflection names the episode numbers it is drawn from and states one higher-level lesson. A reflection that cites no episode is not recorded. Reflections go in a `## Reflections` section at the end of the log.
4. **Promote, Don't Duplicate:** When a reflection becomes a standing rule, it moves into the file that owns the topic (`ui_rules.md`, `math_rules.md`, `domain_wiki.md`, a skill) and the log keeps a one-line pointer. Changes to `.agents/AGENTS.md` invariants need the user's approval.
5. **Retrieve Selectively:** The log is long (episodes up to 136 on 2026-11-04). Before a task, find the episodes that name the module or symbol being changed (`graphify query` for the symbol, then a search of the log for it), the most recent episodes, and any about data safety (sandbox, quarantine, Trash-only deletion, overwrites, secrets), instead of reading the whole file.
