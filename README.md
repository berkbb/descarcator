# Descarcator

![Swift](https://img.shields.io/badge/Swift-F05138?logo=swift&logoColor=white) ![macOS 26+](https://img.shields.io/badge/macOS-26%2B-000000?logo=apple&logoColor=white) ![Apple Silicon](https://img.shields.io/badge/arch-arm64-blue) [![License: GPL-3.0-only](https://img.shields.io/badge/License-GPL--3.0--only-blue.svg)](LICENSE)

A native download manager for macOS 26+, built with SwiftUI and Liquid Glass. It combines one transfer queue for links, torrents and server transfers with a remote file browser.

<p align="center">
  <img src="https://github.com/user-attachments/assets/66f6b874-56d8-4cf7-94a3-a0520b87a545" width="850" alt="Descarcator main window showing the unified transfer queue, sidebar filters, and remote file browser">
</p>

Three engines ship inside the app as Apple Silicon (`arm64`) binaries that link only against macOS system libraries:

| Engine | Version | Used for |
| :--- | :--- | :--- |
| [aria2](https://github.com/aria2/aria2) | 1.37.0 | HTTP, HTTPS, FTP and Metalink downloads |
| [Transmission](https://github.com/transmission/transmission) (`transmission-daemon`, `transmission-create`) | 4.1.5 | Torrent files and magnet links; creating torrents |
| [rclone](https://github.com/rclone/rclone) | v1.76.1 | SFTP, FTP, WebDAV, S3, SMB, HTTP and every remote in your rclone configuration |

## Features

- **One queue for everything:** links, torrents and server transfers appear in a single list with status, progress, speed, time left, peers and ratio. Filters: All, Active, Seeding, Paused, Completed, Failed, each with its own empty state; search by name. Reorder the list with Move to Top/Up/Down/Bottom or by dragging; each engine starts its own transfers in that order, and **Resume Now** skips the queue.
- **Labels, sorting and compact rows:** tag transfers with labels and filter the sidebar by label; a label can have its own download folder. Sort the list by queue order, name, progress, date added, speed or ratio, switch to compact rows, and see each unfinished torrent's pieces (and in Details the pieces no connected peer has).
- **Act on a row directly:** every row has Pause/Resume, Stop and Remove buttons. Stop ends seeding, or cancels an active or queued transfer after asking (its partial data stays, or goes to the Trash if you choose); Remove takes finished transfers off the list at once and asks before removing unfinished ones. **Clear All** (or **Clear “Failed”** and so on for the selected filter) removes completed, failed and stopped transfers from the list and keeps active, seeding and paused ones; files are never touched.
- **Waiting for the destination disk:** downloads, torrents and server downloads whose disk is ejected or full wait ("Waiting for disk", "Waiting for free space") instead of failing and continue by themselves when the disk is back or there is room; the free space is checked before and during a download with a small reserve, and **Download to Another Folder…** moves a waiting transfer elsewhere.
- **Transfer history:** Window › Transfer History (⇧⌘H) lists finished, failed, stopped and removed transfers with size, duration, average speed, source server and end date; sort, search, filter by result, Show in Finder, remove entries or clear it (entries only, never files); at most 10,000 entries, only the server name of a link is kept, and recording can be turned off.
- **Download folder rules:** send downloads to a folder by kind or extension (videos to Movies, disk images to a folder of their own), first matching rule wins; links by the name in the link, torrents and Metalinks by most of their data, server downloads by the file name. A folder you pick when adding or a label's folder always comes first, and the add windows show which rule chose the folder.
- **Archives:** finished zip, 7z, rar, tar and other archives can be handed to Arhivar (**Extract Here with Arhivar**, **Open in Arhivar**) or, without it, opened in the Mac's default app for their type, named in the row menu; optionally every finished archive is extracted automatically (Arhivar, or Archive Utility), never twice and never for torrents without Arhivar.
- **SHA-256 check for links:** paste the file's SHA-256 checksum (or a `sha256sum` line or a whole SHA256SUMS file) when adding one link; aria2 checks the downloaded file, the row says it was verified, and a file that does not match fails, stays quarantined and is never opened; Retry moves it to the Trash and downloads it again.
- **Buttons on notifications:** **Open** and **Show in Finder** on "Download finished", **Retry** on "Transfer failed"; the transfer is checked again when you click, and Open keeps the quarantine flag and refuses risky files like Open after download.
- **Quick Look and drag out:** press Space (View › Quick Look) to preview the selected finished downloads, stepping through several with the arrow keys, and drag finished files or torrent folders from the list to Finder, the Desktop or another app (Finder copies them, so seeding torrents keep their data).
- **Add links:** paste or drop any number of links (⌘N or ⌘V). Every line is routed to the right engine before you add it: `http`, `https`, `ftp` and Metalink go to aria2; `magnet:`, info hashes and `.torrent` links go to Transmission. Unsupported lines are shown, not silently dropped. A numbered pattern such as `part[01-12].zip` can be expanded into its links, an optional source page is sent as the `Referer`, and the folder menu lists the recent folders.
- **Links from any app and from Chrome, Edge, Safari and Firefox:** select text with links in Safari, Chrome, Edge, Mail, Notes or any other app and choose **Services › Download Links with Descarcator**, or right-click a link in Chrome, Edge, Safari or Firefox and choose **Download with Descarcator** (a small extension that comes with the app). The links open in the Add Links window, also when Descarcator was not running or only its menu bar icon was showing; nothing is downloaded and no server is contacted until you click **Add**. Only `http`, `https`, `ftp` and `magnet` links without a user name or password are taken (at most 1,000), look-alike server names are shown in their ASCII form, and links that arrive while the window is open are added to it without replacing what you typed.
- **Torrents:** open `.torrent` files (⌘O, Finder or drag and drop) and `magnet:` links from the browser. The add window lets you choose each torrent's folder, its files and their priorities, and whether it starts right away; if the torrent's name is already used in that folder it says so and lets you keep both, skip, use the existing data or replace it. Seeding with optional ratio and idle limits, a seeding queue, stalled torrents leaving the queue and an option to remove torrents from the list when they finish seeding; an optional folder for unfinished downloads; **Move Data To…** another folder; DHT, PEX, local peer discovery, µTP, UPnP/NAT-PMP port forwarding, encryption, peer connection limits, a random port at every launch, a port check on request, a peer blocklist from an `https://` address and extra trackers added to every public torrent; verify local data and ask trackers for more peers.
- **Shortcuts, Siri and Finder:** the actions **Add Link**, **Pause All Transfers** and **Resume All Transfers** for the Shortcuts app, Spotlight and Siri (in all three languages), and the Finder service **Download with Descarcator** for selected `.torrent` files. Both use the same checks as adding a link or opening a file yourself; Add Link accepts only `http`, `https`, `ftp` and `magnet` links and never repeats a password or key from the link in its answer. **Signed builds only:** macOS runs an app's Shortcuts actions only when the app's signature carries a Team ID (an Apple-issued signing identity). The ad-hoc signed build, the default of `Scripts/build_app.sh`, therefore leaves the actions out and the Shortcuts app does not list them; a build made with `SIGN_IDENTITY` includes them.
- **Quick Look in Finder:** press Space on a `.torrent`, `.metalink` or `.meta4` file to see its files and sizes as a tree, its pieces, creator, comment, web seeds and trackers (private trackers' passkeys and other keys hidden as •••), or a Metalink's checksums and mirror servers, also on Macs without Transmission; read inside a sandboxed extension without network access, in the Mac's language (Turkish, English or Romanian), light and dark.
- **Document icons:** `.torrent` files get a Descarcator TORRENT icon in Finder and `.metalink`/`.meta4` files a METALINK icon. Finder shows a file's icon from its default app only, so they appear after you make Descarcator the default (Settings › General › **Make Default for Torrents, Metalinks and Magnets**, or Finder › Get Info › Open with › Descarcator › **Change All…**); Descarcator never makes itself the default. Finder may take a moment, or a relaunch of Finder, to show them.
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
- **Sign in to cloud storage:** add Google Drive (My Drive or a shared drive), OneDrive and Microsoft 365 (personal, work or school, SharePoint libraries), Dropbox, Box and pCloud from the New Connection sheet. You sign in on the service's own page in your default browser; Descarcator never sees your password, and the follow-up questions (shared drive, OneDrive or SharePoint site) are asked in the sheet, with your account's own OneDrive preselected. Sign-in can be cancelled and stops after 10 minutes. Sign-in uses rclone's app registrations. For Google Drive, whose shared rclone app stops working during 2026, create your own free client ID once (see [Your own Google Drive client ID](#your-own-google-drive-client-id)). Connections that need a fresh sign-in, or that still use rclone's shared app, offer **Sign In Again**; cancelling leaves the connection exactly as it was.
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
- **Logs and statistics:** optional verbose engine logs in `~/Library/Logs/Descarcator` (off by default, size-limited, with passwords, keys, tokens, cookies and tracker passkeys removed from every line), a **Message Log** window with engine filter, search and copy, a Console-like **App Log** of Descarcator's own events (launch, engines, transfers, alerts, quitting; also in `~/Library/Logs/Descarcator/Descarcator.log` and the macOS unified log, with secrets removed), and a **Statistics** window with what each engine reports and the totals Descarcator keeps for links and server transfers.
- **Quitting:** hold ⌘Q for about a second to quit, as in Chrome (Settings › General); the windows, the menu bar icon and the Dock icon disappear at once while the engines save their state and stop in the background.
- **Menu bar and Dock:** live speeds next to the menu bar icon, total speeds and active transfers in the menu bar (the app keeps seeding without a window), live download and upload speeds and a bright progress bar on the Dock icon (macOS shows the drawing only while the badge permission is on in System Settings › Notifications), notifications when transfers finish or fail.
- **Sleep and power:** while data is moving the Mac does not idle-sleep (as `caffeinate -i`, verified in the system's assertion list and shown by a cup in the status bar and the menu bar window), optionally with the display kept awake too (`caffeinate -d`); it is released 30 seconds after the last transfer stops, and warnings tell you when the Mac runs on battery, the battery gets low or Low Power Mode is on. Seeding never keeps the Mac awake. **Sleep When Done**, **Shut Down When Done** and **Quit When Done** act after the last transfer finishes, with a countdown that can be cancelled; **Pause Later** and **Resume Later** pause or resume the transfers at a chosen time.
- **Application updates:** **Check for Updates…** in the Descarcator menu and Settings › General › Application Updates ask GitHub for the latest release; **Download & Verify (Ed25519)** downloads the `.dmg` to Downloads only after its Ed25519 signature, which covers the release version and the disk image, matches the key built into the app (and `SHA256SUMS.txt`, when present, matches too). Descarcator never installs anything by itself. On first launch it asks once whether it may check for updates at launch; only if you allow it (or turn the option on later in Settings › General) does it ask GitHub at launch, silently, for the latest release of the three engines and of Descarcator, and show the results in Settings.
- **Engine updates:** the Descarcator menu has **Check for aria2 Updates…**, **Check for Transmission Updates…** and **Check for rclone Updates…**; each asks GitHub for the latest stable release of that engine and compares it with the one in use. A newer version found by any check, the silent one at launch included, is announced in a band at the top of the main window: every engine with a newer version has its own row with **Install**, a new Descarcator version has its own row with **Download**, and ✕ (Later) hides that version until the next launch. Settings › Engines shows each engine's last result with **Check for Updates Now** and, when a newer version exists, an install button. A newer version can be installed from the alert or from Settings, inside the app package, which is then signed again ad hoc (macOS may ask again for permissions it already gave). rclone: the official arm64 binary, verified against two SHA-256 sources. aria2 and Transmission: the official source package, verified against GitHub's SHA-256 digest and built on this Mac, which needs Xcode or the Command Line Tools (`xcode-select --install`) and, for Transmission, cmake (cmake.org or `brew install cmake`); the build takes a few minutes and can be cancelled in Settings › Engines.
- **Languages:** Turkish (default), English, Romanian. **Appearance:** Automatic, Light, Dark.

## Installation

**Requires:** macOS 26 (Tahoe) or later on Apple Silicon (`arm64`).

1. Build the `.dmg` (see Development) or download `Descarcator-<version>.dmg` from the Releases page once it is published.
2. Optionally verify the download: `shasum -a 256 -c SHA256SUMS.txt --ignore-missing`. Each release also carries `Descarcator-<version>.dmg.relsig`, the version-bound Ed25519 signature the in-app updater requires, and `Descarcator-<version>.dmg.sig`, the signature of the disk image alone that Descarcator 1.0.1 and earlier require.
3. Open the `.dmg` and drag **Descarcator** into **Applications**.
4. **First launch:** Descarcator is ad-hoc signed, so macOS warns the first time.
   - Go to **System Settings › Privacy & Security** and click **Open Anyway**.
   - Or, instead of the step above, remove the quarantine flag in Terminal. Only do this for a copy you downloaded from the Releases page:
     ```bash
     xattr -dr com.apple.quarantine /Applications/Descarcator.app
     ```
     This removes the quarantine flag from Descarcator only; every other app and download keeps its own.
   - macOS may also ask whether `transmission-daemon` may accept incoming connections; allow it for faster torrents.
5. To open `.torrent`, `.metalink` and `.meta4` files and magnet links with Descarcator by default (and see its document icons in Finder), use **Settings › General › Make Default for Torrents, Metalinks and Magnets**.
6. Shortcuts and Siri (in a build signed with a Team ID only, see Features) and the Services menu pick the app up after its first launch (Descarcator refreshes the Services menu when it starts, so no logout is needed after an update). If **Download with Descarcator** (for `.torrent` files in Finder) or **Download Links with Descarcator** (for selected text in any app) does not appear in the Services menu, turn it on in **System Settings › Keyboard › Keyboard Shortcuts › Services** (under **Files and Folders** and **Text**).
7. For the Chrome, Edge, Safari and Firefox extension, see below.

### Chrome and Edge extension

The extension adds **Download with Descarcator** to the menu of every `http`, `https` and `ftp` link and **Download Links in Selection with Descarcator** to the menu of selected text. It asks for three permissions: the menu itself, and the two that let it read, in the tab you clicked and only after you choose the selection item, the links your selection touches. It has no access to other pages, runs no remote code and makes no network requests: a click hands the link to Descarcator through its own `descarcator://add?url=…` address, the browser asks once whether it may open Descarcator, and the link opens in the Add Links window, where nothing starts until you click **Add**.

1. In Descarcator, open **Settings › General › Browser extension** and click **Show Extension Folder**. Descarcator copies the extension to `~/Library/Application Support/Descarcator/Browser Extension` and shows that folder in Finder.
2. In Chrome open `chrome://extensions` (in Edge `edge://extensions`) and turn on **Developer mode**.
3. Click **Load unpacked** and choose the **Browser Extension** folder (or drag the folder from Finder onto the page).
4. Right-click a download link and choose **Download with Descarcator**; allow the browser to open Descarcator when it asks.

Load it once: keep the folder where it is. When a newer Descarcator is installed it refreshes the folder by itself; click the reload button on the extension's card (or restart the browser) to use the new version.

### Safari extension

The same extension, with the same **Download with Descarcator** link menu and the same `descarcator://add?url=…` address, is built into the app (`Descarcator.app/Contents/PlugIns/DescarcatorSafari.appex`); there is no folder to load and no native messaging. Because Descarcator is ad-hoc signed, Safari treats it as an unsigned extension:

1. Open Descarcator once from its final location (for example **Applications**), so macOS knows about the extension.
2. In Safari open **Safari › Settings › Advanced** and turn on **Show features for web developers**.
3. Turn on **Allow Unsigned Extensions** in the **Develop** menu (in newer Safari versions it is in **Safari › Settings › Developer**); Safari asks for your password.
4. In **Safari › Settings › Extensions**, select **Descarcator**. Safari describes the permission for the current tab as access to the page's content; the extension uses it only to read the links of a selection, as above.
5. Right-click a download link and choose **Download with Descarcator**; allow Safari to open Descarcator when it asks.

Safari turns **Allow Unsigned Extensions** off whenever it quits, so repeat step 3 (and step 4 if the extension is unticked) after each Safari restart.

### Firefox extension

The same extension with a Firefox manifest (Firefox 140 or later). It is not signed by Mozilla, so release versions of Firefox load it only as a temporary add-on, until Firefox quits:

1. In Descarcator, open **Settings › General › Browser extension** and click **Show Extension Folder** next to **Extension for Firefox**. Descarcator copies the extension to `~/Library/Application Support/Descarcator/Browser Extension (Firefox)` and shows that folder in Finder.
2. In Firefox open `about:debugging`, click **This Firefox** and then **Load Temporary Add-on…**.
3. Choose the `manifest.json` file in that folder.
4. Right-click a download link and choose **Download with Descarcator**; allow Firefox to open Descarcator when it asks.

Repeat steps 2 and 3 each time you open Firefox. A permanent installation needs a copy signed by Mozilla (addons.mozilla.org, self-distribution); Descarcator does not ship one yet.

### Your own Google Drive client ID

rclone's shared Google app is being retired during 2026; Google Drive connections that use it then stop signing in. A client ID of your own is free and takes a few minutes:

1. Open [Google Cloud Console](https://console.cloud.google.com/) with your Google account and create a project (any name, for example "Descarcator").
2. In **APIs & Services › Library**, enable **Google Drive API**.
3. In **Google Auth Platform**, choose **Get started**: give an app name and your email, choose **External** as the audience, and finish.
4. In **Audience › Test users**, add your own Google address.
5. In **Clients › Create client**, choose **Desktop app**, create it, and copy the **Client ID** and **Client secret**.
6. In Descarcator choose **New Connection › Google Drive**, paste them into **Client ID** and **Client secret**, and click **Sign In with Browser…**. If Descarcator asks whether to continue with rclone's shared Google app, choose **No**.

While the Google app stays in **Testing**, Google ends the sign-in every 7 days and the connection offers **Sign In Again**. To avoid that, choose **Audience › Publish app**; Google then shows an "unverified app" warning on the sign-in page, which you can accept for your own account (**Advanced › Go to …**). A Google Drive connection made earlier with rclone's shared app keeps working until the shared app stops; then make a new connection with your client ID and remove the old one.

### Using the encrypted rclone configuration in Terminal

rclone in Terminal asks for the configuration password once the file is encrypted. **Settings › Connections › Using it in Terminal** shows the exact lines for your configuration, with a Copy button; for the default location they are:

```bash
export RCLONE_PASSWORD_COMMAND='/usr/bin/security find-generic-password -s com.babadogantech.descarcator.rclone-config -a /Users/<you>/.config/rclone/rclone.conf -w'
```

Run that line first (or add it to `~/.zshrc`); `rclone config`, `rclone ls` and friends then work as before, and remotes you add there appear in Descarcator immediately. The password is stored in your login Keychain as **Descarcator (rclone)**, created by macOS's `security` tool so rclone can read it without a prompt; the encryption protects the file on disk, in backups and in synced folders, not against programs already running as you. To go back to a plain-text file, turn off **Encrypt the configuration** in Settings (or run `rclone config encryption remove` in Terminal).

## Development

Double-click **`Paketle.command`** in Finder (runs the tests, builds an `arm64` `build/Descarcator.app` with all three engines, `dist/Descarcator-<version>.dmg`, its Ed25519 signatures `dist/Descarcator-<version>.dmg.sig` and `dist/Descarcator-<version>.dmg.relsig` and `dist/SHA256SUMS.txt`). Double-click **`Yayimla.command`** to publish a release: it shows a dry run first, asks, then tags the version and uploads those four files to GitHub Releases with the `gh` CLI.

From the terminal:

```bash
./Scripts/build-aria2.sh            # aria2 1.37.0 from the verified release tarball (arm64, system libraries only)
./Scripts/build-transmission.sh     # transmission-daemon 4.1.5 from the verified release tarball
./Scripts/fetch-rclone.sh           # official rclone v1.76.1 arm64 binary, verified
./Scripts/build_app.sh              # build/Descarcator.app (fetches missing engines first)
swift Scripts/make_document_icons.swift Resources/DocumentIcons --preview preview.png  # redraw the Finder document icons
./Scripts/verify_bundle.sh          # bundle audit
./Scripts/package-engine-sources.sh # optional GPL source archive: verified aria2 and Transmission source packages + build scripts
./Scripts/package.sh                # tests + .app + .dmg + .dmg.sig and .dmg.relsig (Ed25519) + SHA256SUMS.txt
./Scripts/release.sh --dry-run      # release checks and packaging without tagging or uploading (see --help)
xcrun swift Scripts/update_signing.swift public-key  # public key of the update signing key in the login Keychain
./Scripts/set-version.sh 1.0.1      # change the version (single source: Support/Info.plist)
swift test                          # unit, live engine, app model and UI render tests
```

Packaging signs the `.dmg` with the Ed25519 update key stored in the login Keychain (`com.babadogantech.descarcator.update-signing`) and stops when that key is missing or differs from `DescarcatorUpdatePublicEDKey` in `Support/Info.plist`; a backup of the private key belongs in the git-ignored `.secrets/` folder only. Releasing needs a clean `main` equal to `origin/main`, a new tag and a `## [<version>]` section in `CHANGELOG.md`.

The `arm64` rclone binary (≈90 MB) is not committed in Git; `build_app.sh` fetches and verifies it when missing. Requires Xcode 26 or later and CMake (for Transmission); `build_app.sh` also uses Xcode's `appintentsmetadataprocessor` and `appintentsnltrainingprocessor` for the Shortcuts metadata, so the Command Line Tools alone are not enough. See [DEVELOPMENT.md](DEVELOPMENT.md) for the architecture, [roadmap.md](.agents/context/roadmap.md) for planned features and [CHANGELOG.md](CHANGELOG.md) for release notes.

Coding agents start from [.agents/AGENTS.md](.agents/AGENTS.md); an optional code knowledge graph is built locally with [Graphify](https://github.com/Graphify-Labs/graphify) (see DEVELOPMENT.md › Agent tooling).

## License

Descarcator is free software under the GNU General Public License, version 3 only ([GPL-3.0-only](LICENSE)); © Babadogan Tech and Edu. aria2 (GPL-2.0-or-later), Transmission (GPL-2.0/GPL-3.0) and rclone (MIT) are bundled unmodified and run as separate programs; their exact sources, build flags and checksums are recorded in `Vendor/<engine>/SOURCE.txt`. Every `.dmg` is published together with `Descarcator-<version>-engine-sources.tar.gz`, the unmodified aria2 and Transmission source packages and the scripts that built them; distribute both files together. See [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).
