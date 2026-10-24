# Changelog

All notable changes to Descarcator are recorded here. The format follows [Keep a Changelog](https://keepachangelog.com/) and versions follow [Semantic Versioning](https://semver.org/).

## [Unreleased]

## [1.0.0] — 2026-10-24

### Added
- First version: a native macOS 26 download manager, sibling of Arhivar and Copiator, combining a Transmission-style transfer queue with a Cyberduck-style remote file browser.
- Bundled universal engines linked only against macOS system libraries: aria2 1.37.0 (HTTP, HTTPS, FTP, Metalink), transmission-daemon 4.1.4 (torrents, magnet links) and rclone v1.75.2 (SFTP, FTP, WebDAV, S3, SMB, HTTP and every rclone remote), each run as a separate process over a password-protected `127.0.0.1` RPC channel.
- Reproducible engine scripts with SHA-256 verified sources: `build-aria2.sh`, `build-transmission.sh`, `fetch-rclone.sh`; provenance in `Vendor/<engine>/SOURCE.txt`.
- Add Links sheet with per-line engine routing, `.torrent` / `.metalink` opening from Finder, the `magnet:` URL scheme, drag and drop and paste.
- Remote browser: browse, download, upload (button or drop), new folder, delete with confirmation; New Connection sheet for SFTP, FTP, WebDAV, S3, SMB and HTTP.
- Pause, resume, retry, remove and remove-to-Trash; verify and reannounce for torrents; details panel with files, peers, ratio and risk warnings.
- Settings for language, appearance, notifications, menu bar, Dock progress, sleep prevention, quit confirmation, download folder, queue size, connections per server, speed limits, seeding ratio, peer port, port forwarding, DHT, PEX, LPD, encryption, rclone configuration file and custom engine paths.
- Quarantine flag on every finished download, Finder-style unique names, no permanent deletion, no secrets on command lines, orphan-free engines.
- Turkish (default), English and Romanian, generated 1:1 from one source; app icon matching the Arhivar and Copiator family.
