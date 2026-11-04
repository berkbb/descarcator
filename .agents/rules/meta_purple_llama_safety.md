# Meta Purple Llama Agentic Safety Standard (`meta_purple_llama_safety.md`)

> **Upstream Source:** <https://github.com/meta-llama/PurpleLlama> (Llama Guard 4, LlamaFirewall, Prompt Guard 2, CyberSecEval 4)
> **Version / Date:** 2026 Stable
> **Last Reviewed:** 2026-11-04
> **Change Summary:** 2026-11-04: rewritten to the current standard and renamed to the current upstream name with `git mv` (`git log --follow` shows the former file name) from the 2026-11-03 standards set, whose file for this standard was last checked upstream on 2026-10-31 and carries no upstream summary; no new fetch, so none is added; Descarcator requirements rewritten.

---

## Core Requirements

1. **Credential & Personal Data Firewall:** Every engine sandbox profile makes `EngineSandbox.personalDataFolders` and `personalDataFiles` (`~/.ssh`, `~/.gnupg`, `~/.aws`, `~/Library/Keychains`, browser profiles, Mail, Messages and more) neither readable nor writable, except single items an engine needs (files named in the rclone configuration, the keychain file read by `--password-command`). Uploads, syncs and Create Torrent leave out protected subfolders and hard links to personal files (`PersonalDataLinks`, `SourceCheck`).
2. **Containment of Deletions and Paths:** "Remove and move data to Trash" moves only the transfer's own items after `DownloadTrash.check` proves they are inside its folder and are not the folder itself; `RcloneClient.purge` refuses the remote root; a local path from the rclone configuration is never the root in any spelling; safety walks read folders with `readdir` (`DirectoryEntries`), never FileManager listings that hide `._*` files.
3. **Deceptive Names & Risky Files:** Every engine-provided name passes `OpenSafety.visibleName` (bidirectional overrides and invisible fillers shown as `⟦U+XXXX⟧`); `OpenSafety.executableKind` flags executables, scripts and installers, and a download is opened only after `DownloadQuarantine.apply` marked it.
4. **Resource Exhaustion:** Sizes and speeds are summed with saturating arithmetic (`math_rules.md`); untrusted input is bounded (`LinkClassifier.maxLinks`, `IncomingLinks.maxInputBytes`, `TorrentMetainfo` and `MetalinkDocument` limits, `LineSplitter.maxLineBytes`, `EngineLogBook.lineLimit`); free space is checked against the `DiskSpace` reserve and a full or missing disk makes transfers wait instead of failing.
