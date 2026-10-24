# Third-Party Notices

Descarcator is free software: you can redistribute it and/or modify it under the terms of the GNU General Public
License as published by the Free Software Foundation, either version 3 of the License, or (at your option) any later
version (`GPL-3.0-or-later`, full text in `LICENSE`). Descarcator bundles, runs or derives from the following
third-party works. Their license terms are listed below.

Descarcator does not link against any of the engines. It launches each unmodified executable as a separate process
and controls it over a password-protected RPC channel bound to `127.0.0.1`. The exact version, download URL, package
SHA-256, build flags and binary SHA-256 of every bundled engine are recorded in `Vendor/<engine>/SOURCE.txt` (inside
the app as `<engine>-SOURCE.txt`). Users can replace any engine at any time (Settings › Engines).

## aria2

- Author: Tatsuhiro Tsujikawa and contributors — https://aria2.github.io
- Source code: https://github.com/aria2/aria2 (release tarball `aria2-1.37.0.tar.xz`, SHA-256 verified)
- License: GNU General Public License, version 2 or later, with the copyright holder's OpenSSL linking exception.
  The full text ships with the app as `aria2-License.txt`.
- Built from the unmodified upstream source by `Scripts/build-aria2.sh` (AppleTLS, macOS libexpat and zlib; no
  OpenSSL, libssh2, c-ares, sqlite3 or gettext), as a universal binary linked only against macOS system libraries.

## Transmission (transmission-daemon)

- Copyright Mnemosyne LLC and the Transmission contributors — https://transmissionbt.com
- Source code: https://github.com/transmission/transmission (release tarball `transmission-4.1.4.tar.xz`, SHA-256
  verified against the digest GitHub publishes for the release asset)
- License: GNU General Public License, version 2 or version 3 (or any later version endorsed by Mnemosyne LLC), with
  permission to link against OpenSSL. Some source files and bundled third-party libraries (libevent, libdeflate,
  libnatpmp, miniupnpc, dht, libpsl, libutp, libb64 and others) carry more permissive licenses (MIT, BSD). The
  combined text ships with the app as `transmission-License.txt`.
- Only `transmission-daemon` is built, from the unmodified upstream source, by `Scripts/build-transmission.sh`
  (CommonCrypto, macOS libcurl; GTK, Qt, the Mac client, the web interface, utilities and tests are not built). In
  Homebrew this program is part of the `transmission-cli` package.

## rclone

- Copyright Nick Craig-Wood and the rclone contributors — https://rclone.org
- Source code: https://github.com/rclone/rclone (tag `v1.75.2`)
- License: MIT. The full text ships with the app as `rclone-License.txt`.
- The official macOS release binaries (`rclone-v1.75.2-osx-arm64.zip`, `rclone-v1.75.2-osx-amd64.zip`, SHA-256
  verified against `SHA256SUMS`) are merged into one universal binary with `lipo` by `Scripts/fetch-rclone.sh`.

## Copiator and Arhivar (derived components)

Some components of Descarcator are derived from Copiator (GPL-3.0-or-later, © Babadogan Tech and Edu),
https://github.com/berkbb/copiator-mac-universal, which in turn derives parts from Arhivar (MIT, © Berk Babadoğan),
https://github.com/berkbb/arhivar-mac-universal: the child process guard, the sleep assertion, the open-safety
helpers, the localization engine, the license viewer, the settings and window structure, the icon generator, the
build and packaging scripts, and the test infrastructure. The derived code is distributed as part of Descarcator
under GPL-3.0-or-later; Arhivar's original notice is kept below as the MIT license requires.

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

## macOS system components

- `IOKit` (sleep assertions), `UserNotifications`, Launch Services quarantine properties, and the system libraries
  used by the bundled engines (`libcurl`, `libz`, `libexpat`, `libc++`, `Security`, `CoreFoundation`) are part of
  macOS and are not bundled.

aria2, Transmission and rclone are trademarks of their respective owners. Descarcator is an independent project and is
not affiliated with or endorsed by the aria2, Transmission or rclone projects.
