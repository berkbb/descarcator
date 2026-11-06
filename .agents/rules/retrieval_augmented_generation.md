# Retrieval-Augmented Generation Standard (`retrieval_augmented_generation.md`)

> **Upstream Source:** <https://arxiv.org/abs/2005.11401> — "Retrieval-Augmented Generation for Knowledge-Intensive NLP Tasks", Patrick Lewis, Ethan Perez, Aleksandra Piktus, Fabio Petroni, Vladimir Karpukhin, Naman Goyal, Heinrich Küttler, Mike Lewis, Wen-tau Yih, Tim Rocktäschel, Sebastian Riedel, Douwe Kiela
> **Version / Date:** arXiv v4, 2021-04-12 (accepted at NeurIPS 2020; v1 2020-05-22)
> **Last Reviewed:** 2026-11-06
> **Change Summary:** 2026-11-06: re-checked at the source (roadmap item 431): arXiv still lists v4 (2021-04-12) with the comment "Accepted at NeurIPS 2020" and the same twelve authors; no body change. 2026-11-04: rewritten to the current standard; upstream summary taken unchanged from the 2026-11-03 standards review (the text Arhivar's rule set recorded the same day; no new fetch); Descarcator requirements rewritten, treating the repository's memory assets, the code graph and sources as the non-parametric memory agents retrieve from.

---

## Upstream Summary

- Knowledge stored in model parameters is hard to access precisely; giving provenance for outputs and updating world knowledge are open problems for parametric-only models.
- RAG pairs parametric memory (a pre-trained seq2seq model) with non-parametric memory (a dense vector index of Wikipedia read through a pre-trained neural retriever). One formulation uses the same retrieved passages for the whole output; the other may use different passages per token.
- RAG models set the state of the art on three open-domain QA tasks and produced more specific, diverse, and factual text than a parametric-only seq2seq baseline.

## Core Requirements

1. **Retrieve From the Right Source:**
   - Code structure and impact → `graphify-out/graph.json` (`graphify query`, `explain`, `path`, `affected`) and `.agents/context/code_graph_wiki.md`.
   - Domain rules (engine contracts, link routing, the engine sandbox, quarantine, Finder volumes, folder sync, macOS integration) → `.agents/AGENTS.md` and `.agents/context/domain_wiki.md`.
   - Engine behaviour → the upstream documentation and the provenance in `Vendor/<engine>/SOURCE.txt`, confirmed against the bundled engine.
   - State flows → `.agents/context/symbolic_memory_graph.md`.
   - Past failures, rejected ideas, and planned work → `.agents/context/reflexion_memory_log.md`, `.agents/context/user_rejected_spec.md`, and `.agents/context/roadmap.md`.
2. **Cite Provenance:** Claims about code or engine behaviour in plans, reviews, and docs name the file (and line, when it matters) they came from.
3. **Source Beats Memory:** When a retrieved source and a memory asset disagree, the source wins and the stale asset is corrected in the same change.
4. **Check Freshness:** Compare the `Built at commit` line in `code_graph_wiki.md` (and `Built from commit` in `graphify-out/GRAPH_REPORT.md`) with `git rev-parse HEAD` before relying on it; run `graphify update .` when they differ after structural changes.
5. **Retrieval Stays Local:** The user's links, download names, paths and remote listings are not sent to external tools or services for retrieval.
