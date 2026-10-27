# Descarcator

A native download manager for macOS 26+, built with SwiftUI and Liquid Glass. It combines one transfer queue for links, torrents and server transfers with a remote file browser.

Three engines ship inside the app as universal (Apple Silicon + Intel) binaries that link only against macOS system libraries:

| Engine | Version | Used for |
| :--- | :--- | :--- |
| [aria2](https://github.com/aria2/aria2) | 1.37.0 | HTTP, HTTPS, FTP and Metalink downloads |
| [Transmission](https://github.com/transmission/transmission) (`transmission-daemon`, `transmission-create`) | 4.1.4 | Torrent files and magnet links; creating torrents |
| [rclone](https://github.com/rclone/rclone) | v1.75.2 | SFTP, FTP, WebDAV, S3, SMB, HTTP and every remote in your rclone configuration |

## Features

- **One queue for everything:** links, torrents and server transfers appear in a single list with status, progress, speed, time left, peers and ratio. Filters: All, Active, Seeding, Paused, Completed, Failed, each with its own empty state; search by name. Reorder the list with Move to Top/Up/Down/Bottom or by dragging; each engine starts its own transfers in that order, and **Resume Now** skips the queue.
- **Labels, sorting and compact rows:** tag transfers with labels and filter the sidebar by label; a label can have its own download folder. Sort the list by queue order, name, progress, date added, speed or ratio, switch to compact rows, and see each unfinished torrent's pieces (and in Details the pieces no connected peer has).
- **Act on a row directly:** every row has Pause/Resume, Stop and Remove buttons. Stop ends seeding, or cancels an active or queued transfer after asking (its partial data stays, or goes to the Trash if you choose); Remove takes finished transfers off the list at once and asks before removing unfinished ones. **Clear All** (or **Clear “Failed”** and so on for the selected filter) removes completed, failed and stopped transfers from the list and keeps active, seeding and paused ones; files are never touched.
- **Add links:** paste or drop any number of links (⌘N or ⌘V). Every line is routed to the right engine before you add it: `http`, `https`, `ftp` and Metalink go to aria2; `magnet:`, info hashes and `.torrent` links go to Transmission. Unsupported lines are shown, not silently dropped.
- **Torrents:** open `.torrent` files (⌘O, Finder or drag and drop) and `magnet:` links from the browser. The add window lets you choose each torrent's folder, its files and their priorities, and whether it starts right away; if the torrent's name is already used in that folder it says so and lets you keep both, skip, use the existing data or replace it. Seeding with optional ratio and idle limits, a seeding queue, stalled torrents leaving the queue and an option to remove torrents from the list when they finish seeding; an optional folder for unfinished downloads; **Move Data To…** another folder; DHT, PEX, local peer discovery, µTP, UPnP/NAT-PMP port forwarding, encryption, peer connection limits, a random port at every launch, a port check on request and a peer blocklist from an `https://` address; verify local data and ask trackers for more peers.
- **Torrent details:** Files (choose files and priorities while downloading), Peers, Trackers and Options tabs (per-torrent speed limits, seeding ratio and idle limits, bandwidth priority, peer connections).
- **Torrent files:** a watch folder that adds the `.torrent` files put in it (handled by the app, with the same checks as files you open), **Save Torrent File…** and **Share Torrent File…**, and an option to move added `.torrent` files to the Trash.
- **When a download finishes:** optionally verify the local data (every torrent piece against its checksum; server files against the server's checksum, or by size where the server has none; aria2 links are shown as not verifiable) and play the notification sound when a download or seeding finishes.
- **Create torrents** from a file or folder (File › Create Torrent…) with Transmission's `transmission-create`, run in its own sandbox. The result can be seeded right away after Transmission verifies the data.
- **Connect to servers:** the New Connection Type menu is grouped like Cyberduck's: FTP, FTP-SSL, SFTP, WebDAV, SMB and HTTP; Amazon S3 with a submenu of every S3-compatible provider the bundled rclone knows (Cloudflare R2, Wasabi, DigitalOcean Spaces, MinIO, Hetzner, Scaleway, IBM COS, IONOS, Linode, Storj, Synology C2, OVHcloud, Seagate Lyve Cloud and more), with endpoint and region suggestions from rclone and per-provider defaults for new uploads (storage class, server-side encryption, ACLs, bucket location); Google Cloud Storage, Microsoft Azure Blob Storage, Backblaze B2, OpenStack Swift (Keystone 2 and 3) and Rackspace Cloud Files; cloud drives including Nextcloud and ownCloud (just the server address and user name), Files.com, iCloud Drive and Proton Drive. Browse folders, download files and folders, upload with a button or by dropping files on the window, create folders and delete (with confirmation), and copy share links (signed S3, B2 and Azure links with a chosen expiry, or the service's own public link for Google Drive, Dropbox, OneDrive, Box and pCloud). Servers on your local network (SFTP, SMB, WebDAV, FTP) appear under **On This Network** once you turn on discovery, and open the connection sheet already filled in. Edit (⌘E), rename and duplicate saved connections, give each one a start folder, and sign in to FTP servers anonymously. **Disconnect** (⌘Y) closes the server connections of the remote you are browsing (running transfers keep going or pause, as you choose); the sidebar marks remotes with an open session. Remotes you set up with `rclone config` in Terminal (70+ services) appear as soon as the configuration file changes, without restarting the app.
- **Work with files on servers** (like Cyberduck): **Edit** a file in its default editor or **Edit With** another app; every save is uploaded after you confirm once per editing session, and you are asked first if the file changed on the server meanwhile. Open editing sessions are listed in the sidebar, where you reopen, upload or stop them. Rename in place with Enter, **Move To…**, **Duplicate**, create an empty file, preview with **Quick Look** (Space bar), drag files to Finder, **Copy Address** (`sftp://…`, `ftp://…`, `https://…`, never with a password) or the rclone path, and choose **Download To…** or **Download As…** with an optional "Open after download". When an item with the same name exists, you choose per transfer: keep both, skip, resume a folder with only its missing files, or replace after a second confirmation. Replaced server files keep their previous version in a hidden `.descarcator-versions` folder next to them, and **Previous Versions…** lists and restores them (and S3 or B2 versions kept by the server).
- **Mount in Finder** (like Mountain Duck): mount any connection as a Finder volume with one click from the sidebar, the browser toolbar or the menu bar, with no macFUSE, kernel extension or administrator password (the bundled rclone serves it over NFS on `127.0.0.1`). Files open from a local cache and saved changes upload in the background; quitting waits for them, and a volume whose server process stops is unmounted at once so Finder never hangs on it. Finder's hidden `._` and `.DS_Store` files, other macOS metadata and Office lock files (`~$…`) stay on your Mac and are never uploaded; a switch keeps every name starting with "." (such as `.htaccess`) off the server too. Choose the mount folder, read-only mounting and the cache's folder, age and size in **Settings › Volumes**. Volumes mounted at quit come back at launch, and **Start at login** starts Descarcator when you log in.
- **Find and inspect server files:** search the current folder or its subfolders from the toolbar, show or hide hidden files (⌘⇧.), go Back and Forward (⌘[ and ⌘]), and see an item's size, dates, MIME type, permissions and checksums in Details.
- **Folder sync** (like Mountain Duck's sync for a chosen folder): keep a local folder and a server folder in step one way or both ways, on demand or on a schedule. Compare first to see what will happen; deleted and changed files always go to dated backup folders, conflicts keep both versions, and marker files and a delete limit stop a run against the wrong folder. Folder transfers and syncs skip `.DS_Store`, `._*` and `.git` (editable).
- **Pick up where you left off:** the browser reopens the last connection and folder at launch, and **Recent** in the sidebar and the menu bar lists the connections and folders you opened last.
- **Sign in to cloud storage:** add Google Drive (My Drive or a shared drive), OneDrive and Microsoft 365 (personal, work or school, SharePoint libraries), Dropbox, Box and pCloud from the New Connection sheet. You sign in on the service's own page in your default browser; Descarcator never sees your password, and the follow-up questions (shared drive, OneDrive or SharePoint site) are asked in the sheet, with your account's own OneDrive preselected. Sign-in can be cancelled and stops after 10 minutes. Descarcator is prepared to sign in with its own app registrations, so the consent screen names Descarcator instead of rclone (the registrations themselves are still being created; until then you can enter your own client ID, and rclone's shared Google app is being retired). Connections that need a fresh sign-in, or that still use rclone's shared app, offer **Sign In Again**; cancelling leaves the connection exactly as it was.
- **Encrypted connection settings:** the rclone configuration (server passwords and sign-in tokens) is encrypted on disk with a random password kept in your Keychain. A new configuration is encrypted right away; an existing plain-text one is encrypted only after you agree, and a plain-text copy is kept in `~/Library/Application Support/Descarcator/rclone/config-backups/`, never deleted. Encryption can be turned off again in **Settings › Connections**.
- **Resume:** aria2 and Transmission continue where they left off after quitting; server transfers can be paused and resumed.
- **Safe by default:**
  - existing files are never overwritten silently: aria2 saves a second copy as `name.1.ext`, server transfers ask when an item with the same name exists (keeping both with a Finder-style name such as `report 2.pdf` is the default), torrents whose name is already used in their folder are kept apart under a new name unless you choose to use the existing data, skip or replace (the add window shows this for each `.torrent` file; direct adds and Add Links keep both and say so), and so are torrents moved with Move Data To… or from the folder for unfinished downloads, replaced local items go to the Trash, and replaced server files keep their previous version in `.descarcator-versions` (Settings › Connections);
  - every finished download gets the macOS quarantine flag, so downloaded apps and scripts go through Gatekeeper; risky files and names with hidden characters are flagged in the details panel;
  - removing a transfer never deletes data; "Remove and Move Data to Trash" moves only that transfer's own files to the Trash;
  - every engine runs in its own macOS sandbox (`sandbox-exec`, on by default, Settings › Engines): it can write only to its own folders and the download folders it was given, cannot read personal data (SSH keys, keychains, cloud credentials, browser profiles, Mail, Messages) and cannot start other programs. A download into a new folder restarts the engine with access to it once its running transfers finish, so no transfer is cut. If an engine cannot start in its sandbox, Descarcator says so and asks before running it without one;
  - the engines listen only on `127.0.0.1`, with a new random password on every launch, never passed on a command line; they stop when the app quits or crashes. Finder volumes' NFS servers also listen only on `127.0.0.1`, but NFS has no password, so on a shared Mac other accounts can reach a mounted server: mount only while you need it.
- **Speed and queue limits** applied to every engine, alternative ("turtle") limits from the toolbar, the menu bar or a schedule, connections per server for aria2.
- **Network settings for every engine:** the macOS HTTP and HTTPS proxy with its exceptions (off by default; a proxy password comes from the Keychain and never appears on a command line or in an environment variable), and connection timeouts and retries for links and servers.
- **Logs and statistics:** optional verbose engine logs in `~/Library/Logs/Descarcator` (off by default, size-limited, with passwords, keys, tokens, cookies and tracker passkeys removed from every line), a **Message Log** window with engine filter, search and copy, and a **Statistics** window with what each engine reports and the totals Descarcator keeps for links and server transfers.
- **Menu bar and Dock:** total speeds and active transfers in the menu bar (the app keeps seeding without a window), progress and a badge on the Dock icon, notifications when transfers finish or fail, sleep prevention while data is moving.
- **Languages:** Turkish (default), English, Romanian. **Appearance:** Automatic, Light, Dark.

## Installation

**Requires:** macOS 26 (Tahoe) or later. Runs on Apple Silicon and Intel Macs.

1. Build the `.dmg` (see Development) or download `Descarcator-<version>.dmg` from the Releases page once it is published.
2. Optionally verify the download: `shasum -a 256 -c SHA256SUMS.txt --ignore-missing`.
3. Open the `.dmg` and drag **Descarcator** into **Applications**.
4. **First launch:** Descarcator is ad-hoc signed, so macOS warns the first time. Go to **System Settings › Privacy & Security** and click **Open Anyway**. macOS may also ask whether `transmission-daemon` may accept incoming connections; allow it for faster torrents.
5. To open torrents and magnet links with Descarcator by default, use **Settings › General › Make Default for Torrents and Magnets**.

### Using the encrypted rclone configuration in Terminal

rclone in Terminal asks for the configuration password once the file is encrypted. **Settings › Connections › Using it in Terminal** shows the exact lines for your configuration, with a Copy button; for the default location they are:

```bash
export RCLONE_PASSWORD_COMMAND='/usr/bin/security find-generic-password -s com.babadogantech.descarcator.rclone-config -a /Users/<you>/.config/rclone/rclone.conf -w'
```

Run that line first (or add it to `~/.zshrc`); `rclone config`, `rclone ls` and friends then work as before, and remotes you add there appear in Descarcator immediately. The password is stored in your login Keychain as **Descarcator (rclone)**, created by macOS's `security` tool so rclone can read it without a prompt; the encryption protects the file on disk, in backups and in synced folders, not against programs already running as you. To go back to a plain-text file, turn off **Encrypt the configuration** in Settings (or run `rclone config encryption remove` in Terminal).

## Development

Double-click **`Paketle.command`** in Finder (runs the tests, builds a universal `build/Descarcator.app` with all three engines, `dist/Descarcator-<version>.dmg`, `dist/Descarcator-<version>-engine-sources.tar.gz` and `dist/SHA256SUMS.txt`).

From the terminal:

```bash
./Scripts/build-aria2.sh            # aria2 1.37.0 from the verified release tarball (universal, system libraries only)
./Scripts/build-transmission.sh     # transmission-daemon 4.1.4 from the verified release tarball
./Scripts/fetch-rclone.sh           # official rclone v1.75.2 binaries, verified and merged with lipo
./Scripts/build_app.sh              # build/Descarcator.app (fetches missing engines first)
./Scripts/verify_bundle.sh          # bundle audit
./Scripts/package-engine-sources.sh # GPL source archive: verified aria2 and Transmission source packages + build scripts
./Scripts/package.sh                # tests + .app + .dmg + engine source archive + SHA256SUMS.txt
./Scripts/set-version.sh 1.0.1      # change the version (single source: Support/Info.plist)
swift test                          # unit, live engine, app model and UI render tests
```

The universal rclone binary (≈180 MB) exceeds GitHub's file size limit, so it is not committed; `build_app.sh` fetches and verifies it when missing. Requires Xcode 26 or later and CMake (for Transmission). See [DEVELOPMENT.md](DEVELOPMENT.md) for the architecture, [roadmap.md](.agents/context/roadmap.md) for planned features and [CHANGELOG.md](CHANGELOG.md) for release notes.

## License

Descarcator is free software under the GNU General Public License, version 3 or later ([LICENSE](LICENSE)); © Babadogan Tech and Edu. aria2 (GPL-2.0-or-later), Transmission (GPL-2.0/GPL-3.0) and rclone (MIT) are bundled unmodified and run as separate programs; their exact sources, build flags and checksums are recorded in `Vendor/<engine>/SOURCE.txt`. Every `.dmg` is published together with `Descarcator-<version>-engine-sources.tar.gz`, the unmodified aria2 and Transmission source packages and the scripts that built them; distribute both files together. See [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).
