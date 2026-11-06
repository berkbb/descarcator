# Stanford DSPy 3.x Declarative Signature Standard (`dspy_declarative_signatures.md`)

> **Upstream Source:** <https://github.com/stanfordnlp/dspy> (official docs: <https://dspy.ai/>; `dspy/signatures/signature.py`)
> **Version / Date:** GitHub release `3.4.1` (2026-10-12); the dspy.ai banner names DSPy 3.4.1
> **Last Reviewed:** 2026-11-06
> **Change Summary:** 2026-11-06: re-checked at the source (roadmap item 431): `3.4.1` (2026-10-12) is still the latest release and the dspy.ai banner still names it; its notes still make GEPA's structured `InstructionProposer` the default and keep the 3.5 removal of legacy custom-LM interfaces; no body change. 2026-11-04: rewritten to the current standard; upstream summary taken unchanged from the 2026-11-03 standards review (the text Arhivar's rule set recorded the same day; no new fetch); Descarcator requirements rewritten for how coding agents change `DescarcatorCore` and `DescarcatorShared` (Descarcator ships no DSPy modules and makes no model calls).

---

## Upstream Summary

- DSPy (Declarative Self-improving Python) describes itself as "the framework for programming—rather than prompting—language models", used to build modular AI systems and optimize their prompts and weights.
- A **signature** defines a task as typed inputs and outputs: an inline string such as `"question -> answer"` or a `dspy.Signature` subclass with `InputField` and `OutputField`. Without instructions, the default reads "Given the fields …, produce the fields …".
- **Modules** such as `dspy.Predict`, `dspy.ChainOfThought`, and `dspy.ReAct` control how a signature runs. **Optimizers** such as `dspy.GEPA` take examples and a scoring metric and tune prompts until quality converges.
- The 3.4.1 notes make GEPA's structured `InstructionProposer` the default and repeat the 3.4.0 notice that legacy custom-LM interfaces will be removed in 3.5.

## Core Requirements

1. **No DSPy in the App:** Descarcator has no LLM calls; this standard applies only to how coding agents shape code here.
2. **Declare Inputs and Outputs First:** Before changing `LinkClassifier`, `IncomingLinks`, `Aria2Mapper`, `TransmissionMapper`, `RcloneClient.entry`, `Aria2Configuration`, `TransmissionConfiguration.settings`, `EngineLocator.parseVersion`, `TorrentMetainfo` or `MetalinkDocument`, state what it takes and returns (types, units such as bytes, KB/s of 1000 bytes and rclone's `B` suffix, the `TransferID` forms `aria2:<gid>`, `transmission:<hashString>`, `rclone:<uuid>`) and keep the Swift signature typed: engine launch options are `[String]` argument arrays or 0600 configuration text, never a shell string.
3. **Metric Before Tuning:** Performance changes start from a fixture and a measurable check in a Swift Testing suite, and report numbers before and after; robustness changes keep the seeded fuzz suites (`FuzzEngineTests`, `FuzzDocumentTests`, `FuzzTextTests`, `FuzzAppTests`, `FuzzSeed.defaultMaster` with per-test offsets) passing.
4. **Names Carry the Contract:** Function and `LKey` names describe what they hold; a renamed key changes all three tables (`tr`, `en`, `ro`) through `Scripts/dev/strings_source.py` in the same change.
