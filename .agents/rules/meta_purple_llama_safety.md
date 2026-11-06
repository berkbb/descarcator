# Meta Purple Llama Agentic Safety Standard (`meta_purple_llama_safety.md`)

> **Upstream Source:** <https://github.com/meta-llama/PurpleLlama> (Llama Guard 4, LlamaFirewall, Prompt Guard 2, CyberSecEval 4)
> **Version / Date:** The repository has no releases or version tags; components as named in it on 2026-11-06 (latest commit 2026-10-30)
> **Last Reviewed:** 2026-11-06
> **Change Summary:** 2026-11-06: re-checked at the source (roadmap item 431): the unconfirmed "2026 Stable" version was replaced by what the repository shows, and the upstream summary was added from its README and the `LlamaFirewall` and `CybersecurityBenchmarks` READMEs. 2026-11-04: rewritten to the current standard and renamed to the current upstream name with `git mv` (`git log --follow` shows the former file name) from the 2026-11-03 standards set, whose file for this standard was last checked upstream on 2026-10-31 and carries no upstream summary; no new fetch, so none is added; Descarcator requirements rewritten.

---

## Upstream Summary

- The README calls Purple Llama an umbrella project of tools and evaluations for building responsibly with open generative AI models, starting with cybersecurity evaluations and input and output safeguards.
- Components in the repository: Llama Guard (up to `Llama-Guard4`; the README describes Llama Guard 3 as input and output moderation models), Prompt Guard and `Llama-Prompt-Guard-2` (prompt injection and jailbreak detection), Code Shield (filters insecure code an LLM produces at inference time), LlamaFirewall, and the CyberSecEval benchmarks.
- LlamaFirewall is a guardrail framework for chat and multi-step agentic operations: a policy engine that layers scanners (`PromptGuardScanner`, `AlignmentCheckScanner`, `CodeShieldScanner`, regex filters) across the agent's workflow.
- CyberSecEval 4 extends CyberSecEval 3 with defensive benchmarks: two CyberSOCEval tests (malware analysis, threat intelligence reasoning) and AutoPatchBench (automatic patching of native-code vulnerabilities).
- Licenses: the evaluations and Code Shield are MIT; the Llama Guard and Prompt Guard models carry Llama community licenses.

## Core Requirements

1. **Credential & Personal Data Firewall:** Every engine sandbox profile makes `EngineSandbox.personalDataFolders` and `personalDataFiles` (`~/.ssh`, `~/.gnupg`, `~/.aws`, `~/Library/Keychains`, browser profiles, Mail, Messages and more) neither readable nor writable, except single items an engine needs (files named in the rclone configuration, the keychain file read by `--password-command`). Uploads, syncs and Create Torrent leave out protected subfolders and hard links to personal files (`PersonalDataLinks`, `SourceCheck`).
2. **Containment of Deletions and Paths:** "Remove and move data to Trash" moves only the transfer's own items after `DownloadTrash.check` proves they are inside its folder and are not the folder itself; `RcloneClient.purge` refuses the remote root; a local path from the rclone configuration is never the root in any spelling; safety walks read folders with `readdir` (`DirectoryEntries`), never FileManager listings that hide `._*` files.
3. **Deceptive Names & Risky Files:** Every engine-provided name passes `OpenSafety.visibleName` (bidirectional overrides and invisible fillers shown as `⟦U+XXXX⟧`); `OpenSafety.executableKind` flags executables, scripts and installers, and a download is opened only after `DownloadQuarantine.apply` marked it.
4. **Resource Exhaustion:** Sizes and speeds are summed with saturating arithmetic (`math_rules.md`); untrusted input is bounded (`LinkClassifier.maxLinks`, `IncomingLinks.maxInputBytes`, `TorrentMetainfo` and `MetalinkDocument` limits, `LineSplitter.maxLineBytes`, `EngineLogBook.lineLimit`); free space is checked against the `DiskSpace` reserve and a full or missing disk makes transfers wait instead of failing.
