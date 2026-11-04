# Third-Party Notices

Descarcator is free software: you can redistribute it and/or modify it under the terms of the GNU General Public
License as published by the Free Software Foundation, either version 3 of the License, or (at your option) any later
version (`GPL-3.0-or-later`, full text in `LICENSE`). Descarcator bundles, runs or derives from the following
third-party works. Their license terms are listed below.

Descarcator does not link against any of the engines. It launches each unmodified executable as a separate process
and controls it over a password-protected RPC channel bound to `127.0.0.1`. The exact version, download URL, package
SHA-256, build flags and binary SHA-256 of every bundled engine are recorded in `Vendor/<engine>/SOURCE.txt` (inside
the app as `<engine>-SOURCE.txt`). Users can replace any engine at any time (Settings › Engines).

**Corresponding source.** Every Descarcator release is published together with
`Descarcator-<version>-engine-sources.tar.gz`, from the same place as the `.dmg`. It contains the unmodified upstream
source packages of aria2 and Transmission that the bundled binaries were built from, the scripts that built them,
their `SOURCE.txt` build records and instructions to rebuild them. If you received Descarcator without this archive,
ask the person or site you got it from, or download the source packages from the URLs in `<engine>-SOURCE.txt` and
check them against the recorded SHA-256 digests.

## aria2

- Author: Tatsuhiro Tsujikawa and contributors — https://aria2.github.io
- Source code: https://github.com/aria2/aria2 (release tarball `aria2-1.37.0.tar.xz`, SHA-256 verified)
- License: GNU General Public License, version 2 or later, with the copyright holder's OpenSSL linking exception.
  The full text ships with the app as `aria2-License.txt`.
- Built from the unmodified upstream source by `Scripts/build-aria2.sh` (AppleTLS, macOS libexpat and zlib; no
  OpenSSL, libssh2, c-ares, sqlite3 or gettext), as a universal binary linked only against macOS system libraries.

## Transmission (transmission-daemon, transmission-create)

- Copyright Mnemosyne LLC and the Transmission contributors
- Source code: https://github.com/transmission/transmission (release tarball `transmission-4.1.4.tar.xz`, SHA-256
  verified against the digest GitHub publishes for the release asset)
- License: GNU General Public License, version 2 or version 3 (or any later version endorsed by Mnemosyne LLC), with
  permission to link against OpenSSL. Some of its source files carry more permissive licenses.
- Third-party libraries compiled into `transmission-daemon` and `transmission-create` from the copies inside the Transmission source package:
  - BSD 3-Clause: libevent (© Niels Provos and Nick Mathewson), libnatpmp and miniupnpc (© Thomas Bernard)
  - MIT: dht (© Juliusz Chroboczek), libdeflate (© Eric Biggers), libpsl (© Tim Rühsen), libutp (© BitTorrent,
    Inc.), RapidJSON (© THL A29 Limited, a Tencent company, and Milo Yip), fast_float (© The fast_float authors),
    {fmt} (© Victor Zverovich and {fmt} contributors)
  - zlib: crcany (© Mark Adler)
  - Boost Software License 1.0: small (© Alan Freitas), UTF8-CPP (© Nemanja Trifunovic), wide-integer
    (© Christopher Kormanyos)
  - Public domain: libb64, wildmat
- The combined text — the license choice, the GPL texts and each library's own license with its copyright notice —
  ships with the app as `transmission-License.txt` (sources: `Vendor/transmission/licenses/`).
- Only `transmission-daemon` and the `transmission-create` utility (used by Create Torrent) are built, from the
  unmodified upstream source, by `Scripts/build-transmission.sh` (CommonCrypto, macOS libcurl; the graphical clients,
  the web interface, the other utilities and tests are not built). In Homebrew these programs are part of the
  `transmission-cli` package.

## rclone

- Copyright Nick Craig-Wood and the rclone contributors — https://rclone.org
- Source code: https://github.com/rclone/rclone (tag `v1.75.2`)
- License: MIT. The full text ships with the app as `rclone-License.txt`.
- The official macOS release binaries (`rclone-v1.75.2-osx-arm64.zip`, `rclone-v1.75.2-osx-amd64.zip`, SHA-256
  verified against `SHA256SUMS`) are merged into one universal binary with `lipo` by `Scripts/fetch-rclone.sh`.

## Arhivar (derived components)

Some components of Descarcator are derived from Arhivar (GNU General Public License, version 3 only, `GPL-3.0-only`;
Copyright (C) 2026 Babadogan Tech and Edu), https://github.com/berkbb/arhivar-mac-universal: the open-safety helpers
(`OpenSafety`), the localization engine, the license viewer and the About window, the app log and its Console-like
App Log window (`AppLog`, `AppLogStore`, `AppLogView`, ported from Arhivar's `LogStore` and log window), the check
for hard links to personal data files (`PersonalDataLinks`, adapted from Arhivar's `SecretLinks`), the Quick Look
panel controller (`QuickLookPanelController`, modelled on Arhivar's `QuickLookCoordinator`), the Finder document icon
generator (`Scripts/make_document_icons.swift`), the build, packaging and version scripts, the accessibility-driven
stress test (`Scripts/dev/stress-test.sh`, `Scripts/dev/StressProbe.swift`), and the test infrastructure (the
hard-coded text guard and the localization tests). Some of these parts reached Descarcator through Copiator. Arhivar
and Descarcator have the same copyright holder, who distributes the derived code as part of Descarcator under
GPL-3.0-or-later.

The parts taken first (the open-safety helpers, the localization engine, the license viewer, the icon generator, the
build and packaging scripts and the test infrastructure) were taken from Arhivar while it was released under the MIT
license (Arhivar has been licensed under the GPL since October 2026, now `GPL-3.0-only`), so Arhivar's original
notice is kept below:

```
MIT License

Copyright (c) 2026 Berk Babadoğan

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE.
```

## Copiator (derived components)

Some components of Descarcator are derived from Copiator (GNU General Public License, version 3 only, `GPL-3.0-only`;
Copyright (C) 2026 Babadogan Tech and Edu), https://github.com/berkbb/copiator-mac-universal: the child process guard
(`ChildProcessGuard`), the sleep assertion and the power advice (`SleepAssertion`, `PowerAdvisor`, their views and
tests), the engine sandbox profiles (`EngineSandbox`, adapted from Copiator's rsync sandbox `Sandbox.swift`), the
settings and window structure, the menu bar extra, the app icon generator (`Scripts/make_icon.swift`), the engine
build script structure (`Scripts/build-aria2.sh`, from Copiator's `build-rsync.sh`), the file-type groups of the
download folder rules (a small copy of the types in Copiator's routines), the build and packaging scripts, and the
test infrastructure. Copiator and Descarcator have the same copyright holder, who distributes the derived code as
part of Descarcator under GPL-3.0-or-later.

## Repository-only files (not part of the app)

The source repository also contains third-party files that are used only by coding agents working on Descarcator.
They are not compiled into, bundled with, or run by Descarcator.app.

### Graphify agent skill (`.claude/skills/graphify/`)

- Author: Safi Shamsi and the Graphify contributors — https://github.com/Graphify-Labs/graphify
- Files: `SKILL.md`, `references/*.md` and `.graphify_version`, copied unmodified from graphifyy 0.9.101 by
  `graphify install --project`. `CLAUDE.md`, `.claude/CLAUDE.md` and `.claude/settings.json` were also written by
  that installer.
- License: Apache License, Version 2.0; portions contributed earlier remain available under the MIT License. The full
  texts are kept next to the skill as `LICENSE` and `LICENSE-MIT`, and its notice as `NOTICE`:

```
Graphify
Copyright 2026 Safi Shamsi and the Graphify contributors.

This product is licensed under the Apache License, Version 2.0 (see LICENSE).

Portions of this software were contributed under the MIT License prior to the
relicensing and remain available under those terms. The original MIT license
text is retained in LICENSE-MIT.
```

These files keep their own license; Descarcator's GPL-3.0-or-later does not apply to them.

## macOS system components

- `IOKit` (sleep assertions), `UserNotifications`, Launch Services quarantine properties, and the system libraries
  used by the bundled engines (`libcurl`, `libz`, `libexpat`, `libc++`, `Security`, `CoreFoundation`) are part of
  macOS and are not bundled.

aria2, Transmission and rclone are trademarks of their respective owners. Descarcator is an independent project and is
not affiliated with or endorsed by the aria2, Transmission or rclone projects.
