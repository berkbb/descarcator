# Descarcator's own OAuth app registrations

> **Not pursued (user decision, 2026-11-06):** Descarcator keeps using rclone's registrations; Google Drive users create their own client ID as the README explains. This checklist is kept for reference only.

Descarcator signs in to Google Drive, Google Cloud Storage, OneDrive, OneDrive for Business, SharePoint, Dropbox, Box and pCloud through the bundled rclone. Until now rclone used its own shared app registrations. Those can be rate-limited or revoked at any time, and Google retires rclone's shared Drive client during 2026. Descarcator therefore ships its own registration for every browser sign-in service (roadmap item 54), so the consent screens name Descarcator.

This is the checklist for creating the five registrations. None of them exist yet.

## How the app uses them

- **Single source:** `Sources/DescarcatorCore/OAuthRegistrations.swift`, `OAuthRegistrations.builtIn`. Every service has one entry there, and every entry is empty today. Paste each client ID and client secret only there.
- **While an entry is empty**, the app keeps today's behaviour for that service: the user's own client ID, or rclone's shared client with the existing retirement warning for Google Drive.
- **Once an entry is filled in:**
  - new connections pass it to rclone as the remote's `client_id` and `client_secret`;
  - rclone no longer asks the "shared client?" question;
  - the client ID fields move behind **Use my own client ID (advanced)**;
  - remotes that still use rclone's shared client show a notice with a one-click **Sign In Again** button. The sidebar menu has **Sign In Again…** too.
- **The secret is not confidential.** Installed desktop apps are public clients (RFC 8252), and the secret ships inside the app. Descarcator still never logs it, never puts it on a command line and never shows it.

## Before you start (all services)

- [ ] **Public homepage URL** for Descarcator. Every consent screen links to it.
- [ ] **Public privacy policy URL.** Google, Microsoft and Dropbox ask for one.
  - The repository is public since version 1.2.0 (2026-12-09), so both pages can be served from it with GitHub Pages; a page on the company website (for example `babadogan.net/descarcator`) works as well.
  - The policy should say that:
    - Descarcator runs on the user's Mac;
    - files travel directly between the Mac and the storage provider;
    - sign-in tokens stay in the user's encrypted rclone configuration, whose password is kept in the macOS Keychain;
    - Babadogan Tech and Edu receives no user data.
  - For Google, also state that the use of Google user data follows the [Google API Services User Data Policy](https://developers.google.com/terms/api-services-user-data-policy), including the Limited Use requirements.
- [ ] Optional terms of service URL.
- [ ] A support email address and a square app logo.
- [ ] A domain you can verify (DNS TXT record), such as the homepage's domain. Google uses it for authorized domains and Microsoft for the publisher domain.

### Redirect URIs and scopes (verified against the bundled rclone v1.75.2)

The test `AppModelTests.oauthRedirectsMatchTheBundledRclone` checks these values on every `swift test`. It walks rclone's config flow up to the browser step and reads the authorize URL that rclone's local server at `127.0.0.1:53682` redirects to. It never follows that redirect, so no provider is contacted.

| Service | Redirect URI to register | Scopes rclone requests |
| :--- | :--- | :--- |
| Google Drive | `http://127.0.0.1:53682/` | `https://www.googleapis.com/auth/drive` |
| Google Cloud Storage (same Google client) | `http://127.0.0.1:53682/` | `https://www.googleapis.com/auth/devstorage.read_write` |
| Microsoft: OneDrive, OneDrive for Business, SharePoint (one app) | `http://localhost:53682/` | `Files.Read Files.ReadWrite Files.Read.All Files.ReadWrite.All Sites.Read.All offline_access` |
| Dropbox | `http://localhost:53682/` | `files.metadata.write files.content.write files.content.read sharing.write account_info.read` (and `token_access_type=offline`) |
| Box | `http://127.0.0.1:53682/` | none in the URL; Box uses the scopes set on the app |
| pCloud | `http://localhost:53682/` | none |

Note that `127.0.0.1` and `localhost` are different redirect URIs to the providers. Register each one exactly as written.

## 1. Google (Drive and Cloud Storage)

In [Google Cloud Console](https://console.cloud.google.com/):

- [ ] Create a project named **Descarcator**.
- [ ] **APIs & Services › Library:** enable **Google Drive API**. For Cloud Storage, make sure **Cloud Storage JSON API** is enabled; new projects usually have it on.
- [ ] **Google Auth Platform › Branding:**
  - App name **Descarcator**, user support email, app logo;
  - application home page, privacy policy link, optional terms of service link;
  - authorized domain (the homepage's domain) and developer contact email.
- [ ] **Audience:** User type **External**.
  - The app starts in **Testing**, where at most **100 test users** can sign in, and only those you add.
  - Refresh tokens of a Testing app **expire after 7 days**. Users then sign in again from the sidebar (**Sign In Again…**).
- [ ] **Data Access:** add the scopes `https://www.googleapis.com/auth/drive` and `https://www.googleapis.com/auth/devstorage.read_write`.
  - Full Drive access is a **restricted** scope. Google shows each scope's category next to it.
- [ ] **Clients › Create client:** Application type **Desktop app**, name "Descarcator (macOS)".
  - Desktop clients accept loopback redirects such as `http://127.0.0.1:53682/` without registering them, so there is no redirect URI field.
  - Copy the **client ID** and **client secret**.
- [ ] **Leave Testing** before you ship to more than 100 people: set the publishing status to **In production** and submit for verification.
  - Verification covers brand verification of the domain and logo, a justification for each scope, and a demo video of the consent flow.
  - Restricted scopes also need an independent **security assessment (CASA)**, renewed every year.
  - Until verification is done, users see "Google hasn't verified this app" and the app is limited to 100 users.

## 2. Microsoft (one Entra app for OneDrive personal, OneDrive for Business and SharePoint)

In the [Microsoft Entra admin center](https://entra.microsoft.com/) › **App registrations › New registration**:

- [ ] Name **Descarcator**.
- [ ] Supported account types: **Accounts in any organizational directory (any Microsoft Entra ID tenant, multitenant) and personal Microsoft accounts**.
- [ ] Redirect URI: platform **Web**, `http://localhost:53682/`.
- [ ] **Certificates & secrets › New client secret.**
  - The longest expiry is **24 months**, so add a calendar reminder.
  - An expired secret stops every sign-in and token refresh made with Descarcator's client until a release ships a new one.
  - Copy the secret's **Value** (it is shown once), not its Secret ID.
- [ ] **API permissions › Add a permission › Microsoft Graph › Delegated permissions:** `Files.Read`, `Files.ReadWrite`, `Files.Read.All`, `Files.ReadWrite.All`, `Sites.Read.All` and `offline_access`. `User.Read` is already there.
  - These permissions do not require admin consent by themselves.
  - Some work or school tenants still block user consent to third-party apps; their administrators must approve Descarcator once ("Need admin approval").
- [ ] **Branding & properties:**
  - name, logo, home page URL, terms of service URL, privacy statement URL;
  - **publisher domain** (verify your domain).
- [ ] **Publisher verification:** link a **Microsoft AI Cloud Partner Program** (formerly MPN) ID.
  - This removes the "unverified" label from the consent screen.
  - Tenants that only allow user consent for apps from verified publishers then accept Descarcator.
- [ ] Copy the **Application (client) ID** from the Overview page.

## 3. Dropbox

In the [Dropbox App Console](https://www.dropbox.com/developers/apps) › **Create app**:

- [ ] **Scoped access**, access type **Full Dropbox**, app name **Descarcator**. The name must be unique and cannot contain "Dropbox".
- [ ] **Settings › OAuth 2 › Redirect URIs:** add `http://localhost:53682/`.
- [ ] **Permissions:** tick `account_info.read`, `files.metadata.write`, `files.content.write`, `files.content.read` and `sharing.write`, then **Submit**. The matching read scopes are added automatically.
- [ ] **Branding:** app icon, website (homepage) and privacy policy.
- [ ] Copy the **App key** (client ID) and **App secret** (client secret).
- [ ] A development app starts with your own account and a few linked users. Once **50 users** have linked it, Dropbox gives two weeks to **apply for production** (it reviews the app, usually within a few business days, free of charge and without a paid plan); without approval the app cannot link more users.

## 4. Box

In the [Box Developer Console](https://app.box.com/developers/console) › **Create Platform App**:

- [ ] **Custom App**, authentication **User Authentication (OAuth 2.0)**, name **Descarcator**.
- [ ] **Configuration › OAuth 2.0 Redirect URIs:** add `http://127.0.0.1:53682/`.
- [ ] **Application Scopes:** **Read all files and folders stored in Box** and **Write all files and folders stored in Box**.
- [ ] Copy the **Client ID** and **Client Secret**.
- [ ] Enterprise Box accounts can block unpublished third-party apps. Their administrator then enables Descarcator in the Admin Console (Apps › Custom Apps Manager).
- [ ] Box replaces the refresh token on every refresh, and rclone saves the new one. Two remotes must therefore never share one token. That is why **Duplicate** on a sign-in connection starts a new sign-in instead of copying the token.

## 5. pCloud

On [pCloud's developer site](https://docs.pcloud.com/), under **My applications › New app**:

- [ ] Name **Descarcator**, description, homepage.
- [ ] Redirect URI: `http://localhost:53682/`.
- [ ] If the form offers a choice between an app folder and the whole drive, choose the whole drive. rclone browses everything.
- [ ] Copy the **Client ID** and **Client secret**.
- [ ] One app works for both the US and the EU data region; rclone reads the region from the sign-in redirect.

## Fill in, build and check

1. [ ] Paste each client ID and secret into `OAuthRegistrations.builtIn` in `Sources/DescarcatorCore/OAuthRegistrations.swift`. A service you have not registered yet keeps an empty entry.
2. [ ] Run `swift test`, then `./Scripts/package.sh`.
3. [ ] For each service, in the built app:
   1. Open **New Connection** and choose the service. The client ID fields are hidden behind **Use my own client ID (advanced)**, and a note says that Descarcator signs in with its own app.
   2. Click **Sign In with Browser…**. The consent screen names **Descarcator**, and Google asks no "shared client" question.
   3. Finish, browse the connection, then quit and reopen the app; the connection still opens.
4. [ ] Open an older connection made with rclone's shared client. The notice above the file list offers **Sign In Again**. After signing in, the notice is gone and the connection uses Descarcator's client.
5. [ ] When all five services are registered and verified, remove item 54 from `.agents/context/roadmap.md` and record it in `CHANGELOG.md`.
