# Administrator guide

This guide is for the people who set up and run Atlas for an MSP. Installing the server is covered in [Deployment](DEPLOYMENT.md); this guide starts once Atlas is running.

## First day

1. **Create the owner account.** Open Atlas, enter the setup code from the server console (or `MSPAtlas.out.log` on Windows), and fill in your company and your own account. Set up two-step verification when asked. An authenticator app or a passkey both work.
2. **Save your recovery codes.** They're shown once. Keep them somewhere other than Atlas.
3. **Back up the master key.** It's what protects every password in Atlas and every backup file. See [the master key](DEPLOYMENT.md#the-master-key).
4. **Set up email** under **Administration → Email & alerts** (Microsoft 365 or any SMTP server) and choose **Send test**. Email is needed for password resets, expiry alerts, and the weekly digest.
5. **Check System status.** It lists anything that still needs attention, for example backups kept on the same disk as Atlas.
6. **Bring your data in** from Hudu or spreadsheets under **Import & export**. See [Data in and out](DATA.md).

## People and access

**People & access** lists everyone who can sign in.

- **Roles:**
  - **Owner** and **Admin** manage everything.
  - **Technicians** work on the clients they're given.
  - **Read-only technicians** can look but not change.
  - **Client editors** and **Client viewers** are your clients' own staff.
  - The full table is in [Identity and permissions](IDENTITY.md#roles).
- **Access levels per client:** *none*, *read*, *edit*, or *edit + passwords*. Staff can have an "every client" level, which also applies to clients added later. A per-client grant can raise it for one client.
- **Groups** (under **Groups**) give a team access to a set of clients in one place. Someone's access is the highest of their own level, their grants, and their groups' grants, but never more than their role allows.
- **Adding someone** creates a temporary password for them to change at first sign-in. Staff must set up two-step verification before they can do anything else.
- **When someone loses their phone,** use **Reset sign-in** and tick *Also reset two-step verification*. They set it up again at next sign-in.
- **When someone leaves,** edit them and tick *Disable this account*. Their sessions end at once, and their history stays.

Changes to access apply to people who are already signed in, straight away.

## Single sign-on

Staff can sign in through **Microsoft Entra ID** or any **SAML 2.0** identity provider (Okta, Google Workspace, Duo, JumpCloud, and others). Both are set up under **Administration → Sign-in**, and both follow the same rules:

- **Signing in never creates an account.** Add the person in Atlas first, with the same email address they have at the provider.
- **An administrator confirms each person's first link.** The first time someone signs in, Atlas matches them by email and stops. Open them under **People & access → Manage**, check the name, email, and ID shown, and choose **Confirm**. After that Atlas recognizes them by the provider's own ID for the account, not the email, so a changed address still works and a look-alike address gets nowhere.
- **The owner can always use a password.** With **Require single sign-on for staff** on, other staff can't sign in with a password or passkey, but the owner can, so a problem at the provider never locks everyone out.
- **Atlas's own two-step verification still applies** unless you choose to rely on the provider's.

### SAML

1. In your identity provider, add a SAML app for Atlas using the **ACS URL** and **Audience (entity ID)** shown on the SAML sign-in card. Send the person's email as an attribute named `email`, and pick a name ID that doesn't change for a person (a persistent ID rather than the email, if offered). The provider must **sign the assertion**.
2. In Atlas, enter the provider's name (it goes on the button), its **issuer (entity ID)**, its **sign-on URL**, and paste its **signing certificate**.
3. Tick **Show “Sign in with …”**, save, and try it in a private window before requiring it.

What Atlas checks on every response: the assertion's signature against the saved certificate, the issuer, that it was meant for Atlas (audience), that it's in date, and that it answers a sign-in this same browser started within the last 10 minutes. A response nobody asked for (provider-initiated sign-in) is refused, so start from the Atlas sign-in page, not the provider's app tile.

- **The identity provider enforces multi-factor sign-in:** SAML can't dependably tell Atlas whether MFA was used, so this is your word that the provider requires it for the Atlas app. Tick it only if that's true; Atlas then skips its own code.
- **Certificate rollover:** when the provider issues a new certificate, paste the old and new together, then remove the old one once the provider has switched.
- **Changing provider:** saving a different issuer clears everyone's link, because one provider's IDs mean nothing at another. People are matched by email and confirmed again.

Atlas does not sign its requests, encrypt assertions, or support single logout: signing out of Atlas doesn't sign you out of the provider.

## Passwords

- **Who can open the vault:** only people with *edit + passwords* on a client can see its passwords.
- **Restricting an entry:** administrators can restrict an entry to named people or groups. Everyone else, including other administrators' technicians, can't see that it exists.
- **Reasons:** a client can require a reason before any password is revealed (edit the client and tick *Require a reason to view passwords*).
- **Access history:** every reveal, copy, change, and share is recorded on the password and in **Security log → Vault access**.
- **Sharing with the client:** ticking *Share with the client's own accounts* on an entry lets that client's own contacts see it, read-only.

## Vault policies

**Vault policies** holds the rules for the whole vault. Everyone who administers Atlas can see them; only the owner can change them.

- **MFA:** staff must set up MFA before they can do anything (the server's `ATLAS_REQUIRE_STAFF_MFA`). The page lists every active account that can reach passwords without it, such as client accounts.
- **Generator:** the shortest password the generator makes, whether it always includes numbers or symbols, and whether it offers PINs.
- **Reasons everywhere:** *Require a reason for every reveal, copy, and share* applies to every client, on top of each client's own setting.
- **Read-only accounts:** *Don't let read-only accounts reveal passwords* stops client viewers revealing or copying the passwords shared with them. They still see which ones are shared.
- **Restricted means listed:** with *Restricted passwords are for the people listed on them*, administrators need a place on an entry's list like everyone else. The owner always has access. An administrator who restricts an entry is listed on it automatically.

### Personal vaults

Every staff member has **My vault**: their own logins and notes, which only they can open. Client accounts don't get one.

- **Nobody else can open one.** There is no administrator view, no emergency access, and no API or desktop-app access. Entries aren't in search, reports, password health, exports, or the audit log, so Atlas can't tell you what someone keeps there.
- **Turning them off:** the owner can untick *Give each staff member a personal vault* in Vault policies. The vaults are hidden and closed straight away. Nothing is deleted, and everything comes back if you turn them on again.
- **When someone leaves:** disabling their account locks their vault with it. Ask them first to use **Move to a client** for anything the company needs, because you can't do it for them. They can take the rest with **Export**.
- **What you can see:** when someone exports their vault, the security log records *Personal vault exported* with their name, and nothing about its contents. An entry moved to a client shows in that client's audit log as created by the person who moved it.
- **What "private" means here:** entries are encrypted with the same vault key as the rest of Atlas, and the application only ever hands them to their owner. They are in your backups. Someone with access to the server, its key, and the database could still decrypt them, as with every other password in Atlas.
- *Erase all data* removes documentation and client passwords. It leaves personal vaults alone.

### Emergency access

For when the owner can't be reached and a restricted password is needed.

1. The owner adds trusted administrators under **Emergency access**, each with a wait (one hour to a week).
2. A trusted administrator requests access and says why. The owner is emailed at once.
3. During the wait the owner can **Deny** it, or **Approve now**. Otherwise access starts when the wait ends, and everyone involved is emailed.
4. Access covers every restricted password for 24 hours. The owner can end it early, and removing the administrator from the list ends it too.

Each step is in the security log, and each password used this way says *Emergency access* in its access history. It only matters once *Restricted passwords are for the people listed on them* is on; before that, administrators already see restricted passwords.

### Streaming logs to a SIEM

**Stream logs to a SIEM** sends new security events and password access as they happen, about every 30 seconds.

- **HTTPS webhook:** each batch is POSTed as `{ "events": [...] }`. With a signing secret, the `X-Atlas-Signature` header is `sha256=` and the HMAC-SHA256 of the body, in hex. Redirects count as failures.
- **Syslog:** RFC 5424 lines (facility *log audit*) with the event as JSON, over TLS (recommended), TCP with octet counting, or UDP.
- **What's sent:** streaming starts with what happens after you turn it on. If the SIEM can't be reached, Atlas records the error on the page and tries again from the same place, so nothing is skipped. **Send a test event** checks the connection without sending real events.

## BitLocker collector

**Administration → BitLocker collector** gives you a script for your RMM that reads each Windows machine's BitLocker status and recovery keys and sends them to Atlas. Keys go to the client's vault as BitLocker recovery key entries; status shows in a **BitLocker** panel on the machine's asset.

1. **Make an enrollment.** Choose the client, give it a name, and choose whether it's for all of the client's devices or one device. The script downloads at once. **Keep the file as you would a password:** it holds an upload token, and Atlas can't show it again.
2. **Add it to your RMM** as a PowerShell script for that client, set to run as **SYSTEM**. It needs no parameters and works on Windows PowerShell 5.1 and later.
3. **Try it on one machine.** It prints one line with counts (never keys) and exits 0 when the report was uploaded; exit 10 means it failed and the encrypted report is waiting in its queue. The machine appears on the BitLocker collector page within a minute.
4. **Schedule it** every 6 hours, and run it after a recovery key is rotated.

Each machine is matched to an asset by serial number, then by name or hostname; a machine with no matching asset still has its keys saved, just not linked to a device. A machine with a volume that isn't protected is marked **Not protected**.

**Revoke** an enrollment to stop its script uploading, or **Block** one machine. Either way, keys already saved stay in the vault. The script only reads: it can't turn BitLocker on or off or change a key. How it works, and what it doesn't protect against, is in [BITLOCKER.md](BITLOCKER.md).

If your recovery keys are already written into a ConnectWise RMM device custom field, the **BitLocker keys** option on the ConnectWise RMM sync (Import & export) saves those to the vault instead, with no script to deploy. The two can run together: a key is never saved twice.

## Automatic password rotation

**Administration → Password rotation** changes local administrator and Active Directory service account passwords on a schedule, through ConnectWise RMM, and keeps the new ones in the vault.

1. **Set up ConnectWise RMM.** Connect it under **Import & export** and sync the client's devices. Give its API key the **Automation read** and **Automation create** permissions as well.
2. **Add the script.** Import `deploy/rmm/Invoke-AtlasPasswordRotation.ps1` into ConnectWise RMM (**Automation → Scripts**) as a PowerShell script, and enter its ID on the Password rotation page. Tick **Rotate passwords automatically**.
3. **Add a policy** for each account type: how often (in days) and the password rules (length and kinds of character). A policy for **All clients** is the default; a client's own policy replaces it for that client. Without an active policy, nothing rotates.
4. **Choose the passwords.** Pick the client, the vault entry, and the device the script runs on. The entry's username is the account that's changed. For an AD service account, choose a domain controller (or a server with the ActiveDirectory PowerShell module).

**How a rotation works.** Atlas starts the script on the device with a token that works for that one rotation only, for two hours. The script generates a password to the policy and sends it to Atlas *before* changing anything; Atlas checks it against the policy and holds it encrypted. The script then sets the password and reports whether that worked. Only a confirmed change replaces the password in the vault; the old one moves to the entry's history.

**When a rotation fails,** the old password stays in the vault, and Atlas records the failure in the password's access history and the security log, and emails administrators (when email is set up). If a device reported a password but never confirmed setting it, that password is also kept in the entry's history, marked *unconfirmed*, in case the device did change the account. A failed account is tried again after a day.

**Revoking tokens.** Cancel one attempt from **Recent attempts**, or choose **Revoke device tokens** to stop every attempt in progress. Turning rotation off does the same.

## Keeping Atlas healthy

Check **System status** every week or so. It shows:

- **Backups:** the last good backup, the next scheduled one, and the history. **Back up now** makes one on demand, and **Download** saves a copy (you'll be asked for your password again). A red row means the last backup failed; the message says why.
- **Disk space** for the data and backup folders.
- **Email**, the **master key** in use, and whether an old key is still loaded after a rotation.
- **The security log check.** Open **Security log** and choose **Verify now**. Atlas checks that no event has been changed or removed since it was written.

## Security log and exports

- **Security log** records sign-ins, failures, lockouts, account and access changes, API key use, exports, and backups, with the address each came from.
- **Export** the security log and the vault access history as CSV from the same page. Exporting needs your password again.
- **Retention:** by default everything is kept forever. You can choose 1–7 years under **Email & alerts → Alerts and logs**.

## Branding and the client portal

- **Administration → Theme** sets your logo, an accent colour, and a welcome message for client accounts.
- **Client accounts** sign in at the same address and see only their own clients. They see documentation you've given them, and only the passwords shared with them.

## API keys

**Administration → API keys** creates keys for PSA, RMM, and scripts.

- **Scopes:** each key gets `read`, `write`, and optionally `passwords`.
- **The key acts as you:** it acts with your access, is shown once, and expires after a year unless you choose otherwise.
- **Revoke keys** you no longer use.
- The API is at `/api/v1`, documented at `/api/v1/openapi.json`. See [Data in and out](DATA.md#rest-api).

## Webhooks

**Administration → Webhooks** makes Atlas post a short message to an address you choose whenever something changes, so a chat channel, an automation, or another tool can react.

1. Choose **New webhook**, give it a name and an `https://` address, and tick the kinds of item it should hear about: clients, assets, documents, passwords, contacts, locations, checklists.
2. Copy the **signing secret** shown once. The receiver uses it to check a message came from Atlas.
3. Choose **Send test** to post a `ping`.

**What a message looks like:**

```json
{
  "id": "0b1f…",
  "event": "asset.updated",
  "occurredAt": "2026-10-07T14:03:11.000Z",
  "actor": { "id": "…", "name": "Avery Owner" },
  "client": { "id": "…", "name": "Harbor Dental Group" },
  "item": { "type": "asset", "id": "…", "title": "HDG-FW-01", "url": "https://atlas.example.com/assets/…" }
}
```

Events are named `kind.what`: for example `asset.created`, `document.updated`, `password.rotated`, `asset.archived`, `document.file_added`, `checklist.completed`. A message never carries the item's contents. A password message gives the entry's name and nothing else; use the API with a key if the receiver needs more.

**Checking a message is from Atlas.** Each request has these headers: `X-Atlas-Event`, `X-Atlas-Delivery` (the same as `id`), `X-Atlas-Timestamp` (seconds), and `X-Atlas-Signature`. The signature is `sha256=` followed by the HMAC-SHA256, in hex, of the timestamp, a full stop, and the exact body, keyed with the signing secret. Compare it, and refuse messages whose timestamp is more than a few minutes old.

**Delivery.** A message is queued together with the change it describes, so it isn't lost if the receiver is down. Anything other than a 2xx answer within 10 seconds counts as a failure and is tried again after 1 minute, 5 minutes, 30 minutes, 2 hours, and 6 hours, with the same `id` each time, so a receiver can ignore repeats. Redirects are not followed. After ten messages in a row have been given up on, the webhook is **paused**; fix the receiver and choose **Resume**. **Deliveries** shows the latest 50 and why any failed. Delivered and abandoned messages are kept for 14 days.

A bulk job such as an RMM sync changes many assets, and each change is a message. Leave Assets unticked on a webhook that posts to a chat channel if that would be noisy.

## Browser extension

The extension for Edge and Chrome (Manifest V3) fills logins from the vault for staff. Client accounts can't use it.

- **Building it:** `npm run build:extension` writes the unpacked extension to `apps/extension/dist` and a zip to `apps/extension/package`. The extension's version follows Atlas's.
- **Installing it:** for a trial, open `edge://extensions` or `chrome://extensions`, turn on developer mode, and choose **Load unpacked** with the `dist` folder. For your team, publish the zip privately to the Edge Add-ons or Chrome Web Store dashboard, or host it and force-install it with the `ExtensionInstallForcelist` group policy.
- **Permissions:** it can only read and fill the tab you open it on (`activeTab`), and it asks to reach one address: your Atlas. It has no access to other sites and runs nothing on pages until you choose **Fill**.
- **What it stores:** the Atlas address, a session token, and a signing key the browser won't let it export. No passwords, codes, or lists of logins.
- **Sign-ins:** approvals and sign-ins appear in the security log as *Device sign-in approved* and *Signed in* (naming the browser). Each fill and copy is in the vault access history, and the person's name there includes the browser.
- **Taking it away:** **Sign out everywhere** on the Users page, disabling the account, or resetting its sign-in also signs out the extension.

## Atlas for Windows

A notification-area app for staff: quick search and audited copying from anywhere in Windows. Client accounts can't use it.

- **Where people get it:** **Desktop apps** on their own account page links to `AtlasForWindowsSetup.exe` from the newest release of the repository Atlas updates from (`ATLAS_UPDATE_REPO`). Attach it, and its `.sha256`, to every release.
- **Installing:** it installs for one person, without administrator rights. To push it from your RMM, run `AtlasForWindowsSetup.exe /VERYSILENT /SUPPRESSMSGBOXES` as the signed-in person, not as SYSTEM.
- **It isn't code-signed.** Windows SmartScreen asks before the setup program runs. The `.sha256` file beside the download lets you check it.
- **Certificates:** the app refuses a certificate Windows doesn't trust, and has no way to override that. If your Atlas uses a private or self-signed certificate, put its issuer in your computers' trusted roots first, and have people use the name on the certificate as the address.
- **What it can do:** read what the person can read in the browser, and copy passwords and one-time codes. A copy appears in the password's access history as "*Name* (Atlas for Windows on *computer*)". It can't reach anyone's personal vault.
- **Taking it away:** the person's own **Desktop apps** list, **Sign out everywhere** on the Users page, disabling the account, and resetting its sign-in all end the app's session at once. A lost laptop needs nothing more.
- **Updates:** the app has its own version number. When the Atlas you're running carries a newer one, signed-in copies say so, and people run the new setup program themselves. Nothing installs on its own.

## Services

**Administration → Services** shows the services Atlas runs on (Atlas itself, the web proxy, the database, and the updater), whether each is running, and since when. It works on servers set up with the Linux installer. Docker and Windows installs see a note about restarting their own way.

- **Restart** restarts one service. Restarting Atlas takes a few seconds and signs nobody out. Restarting the web proxy drops everyone's connection for a moment. Restarting the database restarts Atlas with it.
- **Repair** is for when something won't start or can't read or write its files. It puts the owners and permissions of Atlas's settings, master key, program, and data folders back as the installer sets them, hands files created as root in the data folder back to Atlas, turns the services back on at startup, restarts them, and checks that Atlas answers. It doesn't touch your settings, your data, or the version of Atlas.
- Every action asks for your password first and is written to the security log as *Service action requested*.
- Atlas doesn't restart anything itself. It asks a small helper on the server, which only knows these four actions. See [Services](DEPLOYMENT.md#services).
- If Atlas is down you can't reach the page. The same commands for the server's console are at the bottom of the page, and in the table below.

## Remote access

**Administration → Remote access** chooses how people reach Atlas, on servers set up with the Linux installer. Atlas has one address, so each choice sets it. Administrators can see the page; only the owner can change it, after confirming their password. The step-by-step procedure for each way, with every field, what to set up first at Cloudflare, Tailscale or your proxy, how to check it works, and troubleshooting, is in the manual: [Remote access and HTTPS](https://ithealthtech.github.io/nexus-atlas/manual/remote-access.html).

| Way | What the server does | Before you start |
|---|---|---|
| **This server** | The web proxy serves Atlas on 443: a public certificate for a DNS name, its own authority for an IP address or one-word name. Port 80 redirects to HTTPS. | Point the name at the server and open 80 and 443 from the internet. |
| **Cloudflare Tunnel** | Installs `cloudflared` and runs your tunnel. No inbound ports. The server's own address redirects to the tunnel's. | Create a tunnel in **Zero Trust → Networks → Tunnels**, and give it a public hostname with the service type `HTTP` and URL `localhost:4318`. Paste its token. |
| **Tailscale** | Installs Tailscale, joins the tailnet as `atlas`, and serves Atlas at its `.ts.net` name with Serve (the tailnet) or Funnel (the internet). | Turn on MagicDNS and HTTPS certificates. For Funnel, allow it in the policy file. Paste an auth key the first time, and disable key expiry for the machine afterwards. |
| **Your own reverse proxy** | Accepts requests on port 80 (HTTP) and 443 (HTTPS with the server's own authority), only from the proxy addresses you give, and believes only them about a visitor's address. | Point nginx, Traefik, IIS or Nginx Proxy Manager at `http://<server>:80` or `https://<server>:443`, keeping the Host header and sending `X-Forwarded-For` and `X-Forwarded-Proto`. Point the address's DNS at the proxy. |

- **If Atlas, or the web proxy in front of it, doesn't answer at the new address, the previous settings are put back** and the page says why. The server can't test DNS, firewalls, Cloudflare's or Tailscale's side, or your own proxy, so set those up first.
- **Everyone signs in again at the new address.** Passkeys only work at the address they were added on, so people add them again. Update the redirect addresses for Microsoft and SAML sign-in, Microsoft 365 and Teams, re-share document and report links, redeploy the BitLocker collector, and give people the new address for the browser extension and Atlas for Windows.
- **The tunnel token** is kept in `/etc/msp-atlas/cloudflared.env`, which only root can read. Neither it nor the auth key is logged.
- The choice is saved in `/etc/msp-atlas/access.conf`, and every update applies it again. The installer takes the same choices: `--access cloudflare --tunnel-token-file FILE`, `--access tailscale [--funnel] [--tailscale-key-file FILE]`, or `--access proxy --trusted-proxy LIST`. On the server, `sudo atlas-access apply --mode … ` makes the same change, which is how to get back in if the new address doesn't work. The last change's log is `/var/lib/msp-atlas-updater/last-access.log`.
- **Docker and Windows:** set `PUBLIC_URL` to the address your tunnel or proxy serves and `TRUST_PROXY` to the addresses that connect to Atlas, then restart it.

## Certificate

**Administration → Certificate** shows the certificate Atlas is served with, read the way a visitor's computer reads it: by connecting to Atlas's own address. Each status, and how to install the server's own authority on Windows, a Mac or through Group Policy, is explained in the manual's [The certificate](https://ithealthtech.github.io/nexus-atlas/manual/remote-access.html#the-certificate).

- **Trusted everywhere** means a public certificate authority issued it, as happens when Atlas has a public DNS name. There is nothing to do.
- **Not trusted until installed** is what you get when Atlas was installed at an IP address or a one-word name. No public authority can issue a certificate for those, so the installer has the web proxy act as its own certificate authority. The connection is encrypted, but browsers warn and Atlas for Windows refuses to connect until that authority is installed on the computer.
- **Download** gives you the authority's certificate. It is a public certificate, not a key. The page lists the PowerShell command to install it for a whole computer (as an administrator) or only for yourself, and where it goes in Group Policy. Check the file's thumbprint against the one on the page before installing it; the page gives the command.
- **Use the address on the certificate.** A certificate for `192.168.1.20` doesn't cover a name that points to the same server.
- **Think before you install an authority.** A computer that trusts it accepts any certificate it issues, for any website. Its key is on your Atlas server and is used only for Atlas, but someone who took the server over could misuse it. Install it only on computers you manage. A public DNS name with a public certificate avoids the question altogether.
- The page also says when the certificate has expired or is for another address. The web proxy renews its own certificates by itself; if one ever looks stale, restart the web proxy on the **Services** page.

## If something goes wrong

| Problem | What to do |
|---|---|
| Someone is locked out after too many attempts | Wait 15 minutes, or use **Reset sign-in** on their account. |
| The owner lost their phone and recovery codes | Another owner or admin can reset their sign-in. If there is none, contact whoever runs the server. |
| Atlas says it can't read or write a file, or a service is stopped | **Administration → Services**: restart the service, or use **Repair**. If you can't reach Atlas at all, run `sudo systemctl restart msp-atlas` on the server, then `sudo journalctl -u msp-atlas -n 50` to see why it stopped. |
| Browsers warn about Atlas's certificate, or Atlas for Windows says it doesn't trust it | **Administration → Certificate**: download the authority and install it on the computer, then open Atlas at the address the certificate covers. |
| Backups are failing | Read the error on **System status**. Check that the backup folder exists and Atlas can write to it, and that the disk isn't full. |
| **Verify now** reports a break | Someone changed the database directly. Keep the server as it is, export the security log, and investigate. Restore from a backup if needed. |
| Restoring from a backup | The owner restores from **Administration → System status → Restore from a backup**. If Atlas won't start, stop it and follow [Restoring](DEPLOYMENT.md#restoring). Both are in the manual's [Restore a backup](https://ithealthtech.github.io/nexus-atlas/manual/looking-after-atlas.html#restore-a-backup). You need the master key the backup was made with. |
| Atlas doesn't open after changing how it's reached | Follow [Getting back in from the server](https://ithealthtech.github.io/nexus-atlas/manual/remote-access.html#getting-back-in-from-the-server). |
