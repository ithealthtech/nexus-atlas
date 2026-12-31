# Deploying MSP Atlas

Atlas runs as one Node.js service in front of PostgreSQL 16, behind an HTTPS reverse proxy. It runs on **Ubuntu or Debian** with the installer, on **Docker (Linux)**, or as a **Windows service**; all use the same build. This guide is the reference for every setting. The [manual](https://ithealthtech.github.io/nexus-atlas/install.html) walks through each installation step by step, and [Remote access and HTTPS](https://ithealthtech.github.io/nexus-atlas/manual/remote-access.html) covers publishing Atlas.

## Docker Compose (Linux)

1. Point a DNS name (for example `atlas.yourmsp.com`) at the server, and open ports 80 and 443. Caddy uses them to get and renew the certificate automatically.
2. Copy `.env.example` to `.env` and fill it in:
   - `PUBLIC_URL`: `https://atlas.yourmsp.com`. Atlas refuses to start in production without https.
   - `ATLAS_DOMAIN`: `atlas.yourmsp.com`.
   - `POSTGRES_PASSWORD`: a long random value.
   - `ATLAS_MASTER_KEY`: generate one with `node -e "console.log(require('crypto').randomBytes(32).toString('base64url'))"` (or `openssl rand -base64 32 | tr '+/' '-_' | tr -d '='`).
3. Start it:
   ```bash
   docker compose -f deploy/docker-compose.yml --env-file .env up -d
   docker compose -f deploy/docker-compose.yml logs app | grep "setup code"
   ```
4. Open `PUBLIC_URL`, enter the setup code, and create the owner account. The setup code works only until the first account exists. You can also set `ATLAS_SETUP_CODE` yourself, in which case Atlas doesn't print it.

**Behind a proxy that inspects TLS:** if image builds can't reach npm because of a corporate TLS-inspecting proxy, pass its CA certificate at build time:
`docker build --secret id=ca_cert,src=proxy-ca.pem .`
The certificate is used only for the install step and is not stored in the image.

## The master key

- **What it protects:** every value stored encrypted: vault passwords, notes and one-time code keys (through each organization's vault data key), MFA secrets, and the stored email, Hudu, ConnectWise, Microsoft and SIEM credentials. Backups are encrypted with a key derived from it. Everything else is in PostgreSQL.
- **Keep a copy offline**, separate from database backups: for example, in your existing password manager plus a sealed printout. **If you lose the key, encrypted data can't be recovered.** If someone steals a database backup without the key, they can't read those secrets.
- **What the vault stores:** each organization's vault data key is kept only in encrypted form, under the master key, in `vault_keys`. Passwords, notes, and TOTP keys are encrypted with that data key.
- **Rotating the master key:**
  1. Put the new key first and keep the old one after it (comma-separated in `ATLAS_MASTER_KEY`, or one per line in the key file). Restart.
  2. Run `docker compose -f deploy/docker-compose.yml exec app npm run rewrap-keys -w @atlas/server`. This re-encrypts the vault data keys, MFA secrets, and the stored email and Hudu secrets (SMTP password, Microsoft 365 client secret, Hudu API key) under the new key and prints how many it changed.
  3. Remove the old key and restart. Keep a copy of it for as long as you keep backups made before the rotation: those backups are encrypted with it.

## Configuration

| Variable | Default | Purpose |
|---|---|---|
| `DATABASE_URL` | — (required) | PostgreSQL connection string |
| `PUBLIC_URL` | `http://127.0.0.1:4318` | Public address. Drives Host/Origin checks, `Secure` cookies, and HSTS. |
| `ATLAS_MASTER_KEY` / `ATLAS_MASTER_KEY_FILE` | — (required in production) | 32-byte base64url key(s) |
| `TRUST_PROXY` | `false` | Who may say which address a visitor came from: `true` (any proxy), or a comma-separated list such as `127.0.0.1,::1,10.0.0.5`. Set it behind Caddy, IIS, nginx, cloudflared or Tailscale so client IP addresses are correct. The Linux installer sets the list. |
| `HOST`, `PORT` | `127.0.0.1`, `4318` | Listen address (the container uses `0.0.0.0`) |
| `ATLAS_SETUP_CODE` | random | Fixed first-run code, for automated installs |
| `ATLAS_REQUIRE_STAFF_MFA` | `true` | Require an authenticator app for staff |
| `ATLAS_MAX_UPLOAD_MB` | `25` | Largest attachment accepted |
| `ATLAS_DATA_DIR` | `./data` (`/data` in the container) | Holds attachments (`attachments/`) and, in development, the key file |
| `ATLAS_DIGEST_HOUR` | `7` | Local hour after which expiry alerts and the Monday digest are emailed |
| `ATLAS_BACKUP_ENABLED` | `true` | Nightly encrypted backups |
| `ATLAS_BACKUP_DIR` | `<data dir>/backups` | Where backups are written; ideally another disk or a share |
| `ATLAS_BACKUP_HOUR` | `2` | Local hour after which the nightly backup runs |
| `ATLAS_BACKUP_KEEP` | `14` | How many backup files to keep |
| `LOG_LEVEL` | `info` | Logs are JSON; cookies and CSRF tokens are removed from them |

In development, with no key configured, Atlas creates `data/atlas-master.key` on first run.

## Email

Atlas sends password reset links, expiry alerts, and a Monday digest. An administrator sets it up under **Administration → Email & alerts**; nothing is needed in the environment.

- **Microsoft 365 (app registration), recommended:** Atlas signs in as an Entra app with OAuth2 (client credentials) and sends through Microsoft Graph, with no mailbox password and no SMTP sign-in.
  1. In the Microsoft Entra admin center, go to **App registrations → New registration**. Choose single tenant and leave the redirect URI empty.
  2. Under **API permissions**, add **Microsoft Graph → Application permissions → Mail.Send**, then select **Grant admin consent**.
  3. Under **Certificates & secrets**, create a client secret. Note when it expires, and paste a new one into Atlas before then.
  4. In Atlas, choose **Microsoft 365 (app registration)**. Enter the Directory (tenant) ID, the Application (client) ID, the secret's *value*, and the From address. The From address must be a mailbox in that tenant; Atlas sends as that mailbox.
  5. Recommended: Mail.Send on its own lets the app send as *any* mailbox. Limit it to the From mailbox with an Exchange Online [application access policy](https://learn.microsoft.com/graph/auth-limit-mailbox-access) or RBAC for Applications.
- **Microsoft 365 SMTP (legacy):** `smtp.office365.com`, port 587, STARTTLS, signed in as a mailbox that has **Authenticated SMTP** turned on. Microsoft is retiring basic authentication for SMTP in Exchange Online, so **System status** warns while this is in use. Switch to the app registration.
- **Other providers or an internal relay:** choose **Other SMTP server** and enter the host, port, and encryption (STARTTLS on 587, TLS on 465, or none for a trusted relay).
- The SMTP password and the client secret are encrypted with the master key. **Send test** checks the saved settings and shows the server's or Microsoft's error if the message is refused.
- Alerts go to staff who can see the item and haven't turned them off on their account page. Each email goes out once per person per day (alerts) or week (digest), even with several Atlas servers.

## Bringing data in

After setup, import from Hudu or CSV files under **Import & export**. See [Data in and out](DATA.md).

## Health, logs, and upgrades

- `GET /healthz` reports that the process is up. `GET /readyz` also checks the database. The container health check uses `/healthz`.
- Database migrations run automatically on start. A database lock ensures only one instance migrates at a time.
- **To upgrade:** extract the new package over the old folder, keeping `.env`, then run `docker compose ... up -d --build`. Back up first (below).

## Backups

Atlas backs itself up every night. Each backup is one encrypted `.atlasbak` file holding the whole database and every attachment.

- **Schedule:** daily after `ATLAS_BACKUP_HOUR` (default 02:00 server time). The newest `ATLAS_BACKUP_KEEP` files are kept (default 14). **System status → Back up now** makes one on demand, and `npm run backup -w @atlas/server` does the same from the command line.
- **Where:** `ATLAS_BACKUP_DIR` (default `<data dir>/backups`). The status page warns while backups sit on the same disk as Atlas. Point this at a network share, or copy the folder off the server on a schedule.
- **Encryption:** AES-256-GCM with a key derived from the master key. A backup can't be read, and a changed or cut-off file is detected, without that key. **Keep the master key somewhere other than the backups.**
- **Checking a file:** `npm run backup -w @atlas/server -- verify <file>` reads the whole file and reports what's in it.
- **Not included:** sign-in sessions (everyone signs in again after a restore).

### Restoring

1. Stop Atlas.
2. Make sure the master key the backup was made with is loaded (`ATLAS_MASTER_KEY` or the key file). After a rotation, keep the old key listed.
3. Run `npm run restore -w @atlas/server -- <file.atlasbak>` against a new, empty database. To overwrite the current database and attachments, add `--replace`. Without it, the restore refuses a database that already holds data.
4. Start Atlas.

On a server set up with the Linux installer, run the restore as the `atlas` user with its settings:

```bash
sudo systemctl stop msp-atlas
cd /opt/msp-atlas
sudo runuser -u atlas -- node --env-file=/etc/msp-atlas/atlas.env apps/server/dist/cli/restore.js <file.atlasbak> --replace
sudo systemctl start msp-atlas
```

`backup.js verify <file>` in the same way checks a file without changing anything. The manual's [Restore a backup](https://ithealthtech.github.io/nexus-atlas/manual/looking-after-atlas.html#restore-a-backup) has the full procedure, including moving Atlas to a new server.

In Docker: `docker compose -f deploy/docker-compose.yml run --rm app npm run restore -w @atlas/server -- /data/backups/<file>`.

- **Nothing changes until the file checks out:** the restore reads the whole file first, and a damaged file stops it.
- **Older backups:** a backup from an older Atlas version is loaded at its own schema version, then upgraded.
- **Security log:** the hash chain and signed checkpoint are kept, so **Verify now** passes after a restore.

## Ubuntu or Debian without Docker

`deploy/linux/install-atlas.sh` installs everything on Ubuntu 22.04 or 24.04, or Debian 12: Node.js 24 (NodeSource), PostgreSQL 16 (PGDG), and Caddy. It then downloads the ready-made Atlas package, checks it against its SHA-256 checksum, and runs it as a systemd service. The same script works for every release: by default it installs the **newest published release**, so these commands never need a version number.

```bash
curl -fsSLO https://syndicate.syntrali.com/winamp/atlas-releases/releases/download/latest/install-atlas.sh
sudo bash install-atlas.sh --public-url https://atlas.example.com
```

- **Choosing a version:** `--version latest` (the default) picks the highest `vX.Y.Z` release tag; pre-releases such as `v1.3.0-rc1` are never picked automatically. `--version v1.0.2` installs that release. A branch name such as `main` works for testing, from a repository that holds the source (`--repo`). The installed version is recorded in `/etc/msp-atlas/installed-version`.
- **Help:** `sudo bash install-atlas.sh --help` lists every option.

- **HTTPS:** Caddy gets a certificate for a DNS name automatically. For an IP address or a single-label name it acts as its own certificate authority (`tls internal`), which no computer trusts until you install that authority on it. **Administration → Certificate** in Atlas shows what is being served and lets an administrator download the authority's certificate. Atlas reads it from Caddy's admin address on the same server (`127.0.0.1:2019`), and offers it only after checking that it signed the certificate the portal actually serves.
- **Where things go:** code in `/opt/msp-atlas` (read-only to the service), data and backups in `/var/lib/msp-atlas`, settings (`atlas.env`) and the master key in `/etc/msp-atlas`. The database password is generated on the server and kept only in `atlas.env`.
- **Service:** `msp-atlas` runs as the `atlas` system user on `127.0.0.1:4318`. The script prints the setup code; it's also in `journalctl -u msp-atlas`.
- **Upgrading:** from **Updates** in Atlas (below), or run `sudo atlas-install` (the installed copy of this script) to move to the newest release. Settings, key, and database are kept.
- If the install-media (`cdrom`) apt source is still active, the script comments it out, since it breaks `apt-get update`.

### Moving to Node.js 24

Node.js 22 stops getting security fixes on **30 April 2027**, and **System status** warns from six months before. Servers installed with the script from Atlas 2.2 on get Node.js 24; an older server keeps Node.js 22 until you move it, since updates never change the runtime underneath Atlas. To move one, first choose **System status → Back up now** in Atlas, then:

```bash
curl -fsSL https://deb.nodesource.com/gpgkey/nodesource-repo.gpg.key | sudo gpg --dearmor --yes -o /etc/apt/keyrings/nodesource.gpg
echo "deb [signed-by=/etc/apt/keyrings/nodesource.gpg] https://deb.nodesource.com/node_24.x nodistro main" | sudo tee /etc/apt/sources.list.d/nodesource.list
sudo apt-get update && sudo apt-get install -y nodejs
sudo atlas-install           # installs Atlas again on the new runtime and restarts it
```

`node -v` should then print `v24`, and **System status** stops warning. Docker images use Node.js 24 from Atlas 2.2, so a Docker server moves with its next update. On Windows Server, install Node.js 24 LTS from [nodejs.org](https://nodejs.org) over the old one and restart the service.

### Updating from Atlas

**Administration → Updates** lists published releases that are newer than the running version, with their release notes. They come from `ATLAS_UPDATE_REPO`: a repository's https address on a Forgejo or Gitea server (default `https://syndicate.syntrali.com/winamp/atlas-releases`, a public page that holds only ready-made packages, so no server needs a key), or `owner/repository` for one on GitHub. Every administrator can see the page. On servers installed with the Linux script, an administrator can also install a release from it. That needs a fresh password confirmation and is recorded in the security log.

**How a release is installed.** The installer downloads `msp-atlas-<version>.tar.gz` and its `.sha256` from the release, and installs nothing if they don't match or the package holds another version. A release without a package is built on the server instead, if its repository holds the source.

**Servers that updated from GitHub** move by themselves: from 2.6.1 on, Atlas, `atlas-install` and the updater read the old address, `ithealthtech/nexus-atlas`, as the page above.

**A private repository** needs a read-only access token. On Syndicate, create one under **Settings → Applications** with **Repository: Read** and nothing else, save it in a file on the server, and run:

```bash
sudo atlas-install --repo https://syndicate.syntrali.com/winamp/nexus-atlas --repo-token-file ./token
```

The installer keeps the token in `/etc/msp-atlas/update-token` (root's, readable by Atlas) and sets `ATLAS_UPDATE_TOKEN_FILE`. It is sent only to that repository's server, and removed if you change to a repository on another one. Delete your own copy of the file afterwards. The repository is remembered too, so later runs of `atlas-install` need neither option.

People get Atlas for Windows from `/downloads/AtlasForWindowsSetup.exe` on Atlas itself, which passes on the file from the newest release. That address needs no sign-in, because the app fetches its own updates from it. With a GitHub repository, they get GitHub's link instead.

Atlas never gets root rights. The steps are:

1. Atlas writes the chosen tag to `/var/lib/msp-atlas-updater/inbox/request.json`. The inbox is the only part of the updater's folder that Atlas can write to.
2. The `msp-atlas-updater.path` unit starts `/usr/local/sbin/atlas-updater` as root.
3. The updater treats the request as untrusted. It accepts only a `vX.Y.Z` tag that exists on the repository.
4. It takes a backup, then runs `atlas-install --version <tag>`.
5. If the install fails after the code was swapped (including when the new version doesn't answer `/readyz`), it puts the previous code back. If the new version had already applied database migrations (the count in `drizzle.__drizzle_migrations` changed, read with `psql`), it restores the pre-update backup with `restore.js --replace` before restarting the previous version. It then checks the previous version answers. The status message on the Updates page says which of these happened. Without `psql` it can't tell, and the message names the backup to restore if needed.
6. It writes progress to `status.json`, and the full log to `last-update.log`, in `/var/lib/msp-atlas-updater`. The Updates page reads the status.

Other installations, such as Docker or Windows, see the Updates page read-only and update the way they were deployed.

### Services

**Administration → Services** lets an administrator restart Atlas, the web proxy, or the database, or repair the installation, without signing in to the server. It uses the same helper as updates, and the same rule: Atlas never gets root rights.

1. Atlas reads each unit's state itself with `systemctl show`, which needs no privileges.
2. To act, it writes `{"kind":"service","action":"…"}` to the same inbox as an update request. The helper does one thing at a time, so an action waits for an update and an update waits for an action.
3. The helper reads only the action's name and who asked. The name must be one of `restart-atlas`, `restart-proxy`, `restart-database`, or `repair`. Nothing from the request is run or used as a path.
4. It writes progress to `service.json`, and command output to `last-service.log`, in `/var/lib/msp-atlas-updater`.
5. Atlas leaves at least five seconds between actions. systemd stops starting a unit that is started too often, and takes the watcher down with it; if that ever happens, the page says so, and `sudo systemctl restart msp-atlas-updater.path` brings it back.

**Repair** resets the owner and mode of `/etc/msp-atlas`, its settings file and master key, `/opt/msp-atlas`, the updater's folders, and the data folder. Inside the data folder, which Atlas can write to, it only hands files that aren't Atlas's back to Atlas: it never follows a link, skips files with more than one hard link, and skips the step altogether unless `fs.protected_hardlinks` is on (the default on Ubuntu and Debian). Then it runs `systemctl daemon-reload`, enables the units, restarts them, and waits for Atlas to answer. It doesn't rewrite the units or the Caddyfile; run `sudo atlas-install` for that.

The helper that knows these actions arrives with the release that has the Services page: the installer puts each release's helper in place when its update finishes.

## Windows Server

1. Install [Node.js 24 LTS](https://nodejs.org) (22 still works until it stops getting security fixes) and PostgreSQL 16 or 17, and create an empty database and user for Atlas.
2. Extract the package from the [latest release](https://syndicate.syntrali.com/winamp/atlas-releases/releases/latest) (`msp-atlas-<version>.tar.gz`, already built, with a `.sha256` checksum beside it; `tar -xf` works in Windows) to, for example, `C:\Program Files\MSP Atlas`. From source instead: copy the repository there and run `npm ci` and `npm run build`.
3. From an elevated PowerShell prompt:
   ```powershell
   .\deploy\windows\Install-Atlas.ps1 -PublicUrl https://atlas.example.com -DatabaseUrl "postgres://atlas:<password>@localhost:5432/atlas"
   ```

What the script does:
- **Data folder:** creates `C:\ProgramData\MSP Atlas`, readable only by Administrators and SYSTEM.
- **Master key:** creates the key file there on first install, and reminds you to copy it somewhere safe.
- **Settings:** writes `atlas.env` with your settings.
- **Service wrapper:** downloads WinSW 2.12.0 and checks it against a pinned SHA-256.
- **Service:** registers the `MSPAtlas` service to start automatically and restart if it stops, then waits until Atlas answers.

After install:
- **Setup code:** the first-run setup code is in `C:\ProgramData\MSP Atlas\logs\MSPAtlas.out.log`.
- **HTTPS:** Atlas listens on `127.0.0.1:4318`. Publish it over HTTPS with IIS (URL Rewrite + Application Request Routing) or Caddy for Windows. Atlas trusts the proxy's forwarded client address.
- **Upgrading:** extract the new package over the old folder (or update the source and rebuild), then run the script again with no arguments. It keeps your settings and key.
- **Backups:** add `-BackupDir \\nas\atlas-backups` to keep them on another machine. The service account needs write access there.
- **Removing:** `-Uninstall` removes the service but leaves data, key, and backups in place.
