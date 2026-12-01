# Engine Maintenance Skill — Bundled aria2, Transmission and rclone

> **Memory Category:** TencentDB Procedural Memory (Skill Asset)
> **Trigger:** Updating or rebuilding anything under `Vendor/` or the engine scripts.

---

## 1. Procedure

1. Check the latest upstream releases (official repositories only):
   - https://github.com/aria2/aria2/releases (no published digests: cross-check the tarball SHA-256 with a second source such as the Homebrew formula and pass `--sha256`).
   - https://github.com/transmission/transmission/releases (GitHub publishes `sha256:` digests for release assets; the script reads them for non-default versions).
   - https://github.com/rclone/rclone/releases (`SHA256SUMS` and GitHub digests must agree).
2. Build or fetch:
   ```bash
   ./Scripts/build-aria2.sh --version X.Y.Z --sha256 <digest>
   ./Scripts/build-transmission.sh --version X.Y.Z
   ./Scripts/fetch-rclone.sh --version vX.Y.Z
   ```
3. Review `Vendor/<engine>/SOURCE.txt` (version, package digest, flags, binary digest, dependencies) and update `THIRD_PARTY_NOTICES.md`, `README.md`, `AGENTS.md` and the version expectations in `LiveEngineTests`.
4. Run `skills/sentinel_test_skill.md` (all live suites must pass) and `./Scripts/verify_bundle.sh`.

## 2. Notes

- Transmission: `THIRD_PARTY_LICENSES` in `build-transmission.sh` lists the license file of every library compiled into `transmission-daemon` (copied to `Vendor/transmission/licenses/third-party/`, appended to `transmission-License.txt` by `build_app.sh`, checked by `verify_bundle.sh`). On a version bump compare it with `third-party/` and the `target_link_libraries` of `libtransmission/CMakeLists.txt`, and update the library list in `THIRD_PARTY_NOTICES.md`.
- `package-engine-sources.sh` reads `url` and `package_sha256` from `SOURCE.txt` and builds the GPL source archive on request; `package.sh` no longer runs it and releases no longer attach it, so `SOURCE.txt` and `THIRD_PARTY_NOTICES.md` must stay exact after an engine is rebuilt.
- `Vendor/rclone/rclone` (≈180 MB universal) is not committed (GitHub's 100 MB limit); `build_app.sh` fetches it when missing.
- Rosetta may be absent: aria2's x86_64 slice is cross-configured with the arm64 configure cache; Transmission builds both slices in one CMake pass. The x86_64 slices cannot be run-tested on such a Mac; say so.
