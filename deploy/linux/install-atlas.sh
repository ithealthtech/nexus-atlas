#!/usr/bin/env bash
# MSP Atlas installer and upgrader for Ubuntu 22.04/24.04 and Debian 12, without Docker.
# Installs Node.js (NodeSource), PostgreSQL 16 (PGDG), and Caddy (HTTPS), then installs an Atlas release
# and runs it as a systemd service with nightly backups and the web updater.
#
# One script for every release: by default it installs the newest published release.
#
# Releases are ready-made packages on Syndicate's download page, which needs no account or key. (From a
# repository that holds the source instead, the script builds Atlas on this server.)
#
#   curl -fsSLO https://syndicate.syntrali.com/winamp/atlas-releases/releases/download/latest/install-atlas.sh
#   sudo bash install-atlas.sh --public-url https://atlas.yourmsp.com
#
# Safe to re-run: existing settings, master key, database password, and data are kept.
set -euo pipefail

usage() {
  cat <<'EOF'
Usage: sudo bash install-atlas.sh [options]

  --public-url URL   Address people use (https:// only). A DNS name gets a real certificate;
                     an IP address gets a self-signed one. Default: kept from the last install,
                     otherwise https://<this server's IP>.
  --version VERSION  latest (default): the newest published release.
                     Or a release tag such as v1.0.2, or a branch such as main (testing only).
  --repo URL         Repository to install and update from. Default: the one used last time, otherwise
                     https://syndicate.syntrali.com/winamp/atlas-releases.
  --repo-token-file FILE
                     A file holding a read-only access token, when that repository is private. Kept for updates.
  -h, --help         Show this help.

How people reach Atlas (the same choices as Administration -> Remote access; kept across updates):
  --access MODE                direct (default), cloudflare, tailscale, or proxy.
  --tunnel-token-file FILE     cloudflare: a file holding the Cloudflare Tunnel's token. In the Cloudflare
                               dashboard, point the tunnel's public hostname at http://localhost:4318.
  --tailscale-key-file FILE    tailscale: a file holding a Tailscale auth key (not needed once signed in).
  --funnel                     tailscale: serve Atlas on the internet with Funnel, not just your tailnet.
  --trusted-proxy LIST         proxy: your reverse proxy's addresses or ranges, comma-separated. It sends
                               requests to this server on port 80, keeping the Host header.

Examples:
  sudo bash install-atlas.sh --public-url https://atlas.yourmsp.com   # first install, newest release
  sudo bash install-atlas.sh                                          # upgrade to the newest release
  sudo bash install-atlas.sh --version v1.0.2                         # a specific release
  sudo bash install-atlas.sh --access tailscale --tailscale-key-file ./key   # reached over Tailscale
EOF
}

ATLAS_VERSION="latest"
DEFAULT_REPO="https://syndicate.syntrali.com/winamp/atlas-releases"
REPO=""
REPO_TOKEN_FILE=""
PUBLIC_URL=""
APP_DIR="/opt/msp-atlas"
DATA_DIR="/var/lib/msp-atlas"
CONF_DIR="/etc/msp-atlas"
UPDATER_DIR="/var/lib/msp-atlas-updater"
SERVICE_USER="atlas"
DB_NAME="atlas"
DB_USER="atlas"
PORT="4318"
ACCESS=""
TUNNEL_TOKEN_FILE=""
TAILSCALE_KEY_FILE=""
FUNNEL=""
TRUSTED_PROXY=""

while [[ $# -gt 0 ]]; do
  case "$1" in
    --version) ATLAS_VERSION="${2:?--version needs a value}"; shift 2 ;;
    --public-url) PUBLIC_URL="${2:?--public-url needs a value}"; shift 2 ;;
    --repo) REPO="${2:?--repo needs a value}"; shift 2 ;;
    --repo-token-file) REPO_TOKEN_FILE="${2:?--repo-token-file needs a file}"; shift 2 ;;
    --access) ACCESS="${2:?--access needs a value}"; shift 2 ;;
    --tunnel-token-file) TUNNEL_TOKEN_FILE="${2:?--tunnel-token-file needs a file}"; shift 2 ;;
    --tailscale-key-file) TAILSCALE_KEY_FILE="${2:?--tailscale-key-file needs a file}"; shift 2 ;;
    --funnel) FUNNEL=1; shift ;;
    --trusted-proxy) TRUSTED_PROXY="${2:?--trusted-proxy needs a value}"; shift 2 ;;
    -h|--help) usage; exit 0 ;;
    *) echo "Unknown option: $1" >&2; usage >&2; exit 2 ;;
  esac
done

log() { printf '\n==> %s\n' "$*"; }
die() { echo "ERROR: $*" >&2; exit 1; }

[[ $EUID -eq 0 ]] || die "Run as root (sudo $0 ...)."
. /etc/os-release
case "$ID:${VERSION_ID:-}" in
  ubuntu:22.04 | ubuntu:24.04 | debian:12) ;;
  *) die "Supported systems: Ubuntu 22.04 or 24.04, Debian 12 (found ${PRETTY_NAME:-$ID})." ;;
esac

ENV_FILE="$CONF_DIR/atlas.env"
KEY_FILE="$CONF_DIR/master.key"
TOKEN_FILE="$CONF_DIR/update-token"

# Keep updating from the repository used last time unless another is given.
SAVED_REPO=""
[[ -f "$CONF_DIR/updater.conf" ]] && SAVED_REPO="$(. "$CONF_DIR/updater.conf" && echo "${REPO:-}")"
# Atlas left GitHub after 2.6.1. A server that still has the old address saved moves to Syndicate by itself.
shopt -s nocasematch
[[ "$SAVED_REPO" =~ ^https://github\.com/ithealthtech/nexus-atlas(\.git)?/?$ ]] && SAVED_REPO="$DEFAULT_REPO"
shopt -u nocasematch
REPO="${REPO:-${SAVED_REPO:-$DEFAULT_REPO}}"
origin_of() { [[ "$1" =~ ^(https://[^/@]+)/ ]] && echo "${BASH_REMATCH[1]}" || true; }
REPO_ORIGIN="$(origin_of "$REPO")"
REPO_TOKEN=""
if [[ -n "$REPO_TOKEN_FILE" ]]; then
  [[ -n "$REPO_ORIGIN" ]] || die "--repo-token-file only works with an https:// repository."
  [[ -r "$REPO_TOKEN_FILE" ]] || die "Can't read $REPO_TOKEN_FILE."
  REPO_TOKEN="$(tr -d '[:space:]' < "$REPO_TOKEN_FILE")"
  [[ "$REPO_TOKEN" =~ ^[A-Za-z0-9_-]+$ ]] || die "$REPO_TOKEN_FILE doesn't hold an access token."
elif [[ -f "$TOKEN_FILE" && -n "$REPO_ORIGIN" ]]; then
  if [[ "$(origin_of "$SAVED_REPO")" == "$REPO_ORIGIN" ]]; then
    REPO_TOKEN="$(tr -d '[:space:]' < "$TOKEN_FILE")"
  else
    # Never hand one server's token to another.
    rm -f "$TOKEN_FILE"
    echo "Removed the saved access token: it belonged to a different server than $REPO_ORIGIN."
  fi
fi
# git, with the token sent only to the repository's own server. It goes through git's environment, not its
# command line, where other users on this server could read it.
repo_git() {
  if [[ -n "$REPO_TOKEN" ]]; then
    GIT_TERMINAL_PROMPT=0 GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0="http.$REPO_ORIGIN/.extraHeader" \
      GIT_CONFIG_VALUE_0="Authorization: Basic $(printf 'atlas:%s' "$REPO_TOKEN" | base64 -w0)" git "$@"
  else
    GIT_TERMINAL_PROMPT=0 git "$@"
  fi
}

# Downloads one file of a release into $2 and prints the HTTP status ("000" when the server can't be reached).
# The token goes in on standard input, for the same reason.
release_file() {
  { [[ -z "$REPO_TOKEN" ]] || printf 'header = "Authorization: token %s"\n' "$REPO_TOKEN"; } \
    | curl -sSL --proto '=https' --retry 3 --connect-timeout 20 -K - -o "$2" -w '%{http_code}' \
      "${REPO%.git}/releases/download/$ATLAS_VERSION/$1" || true
}

# Keep the existing public URL on upgrades unless a new one is given.
if [[ -z "$PUBLIC_URL" && -f "$ENV_FILE" ]]; then
  PUBLIC_URL="$(grep -E '^PUBLIC_URL=' "$ENV_FILE" | cut -d= -f2- || true)"
fi
if [[ -z "$PUBLIC_URL" ]]; then
  PUBLIC_URL="https://$(hostname -I | awk '{print $1}')"
fi
[[ "$PUBLIC_URL" == https://* ]] || die "--public-url must start with https:// (Atlas refuses http in production)."
SITE_HOST="${PUBLIC_URL#https://}"; SITE_HOST="${SITE_HOST%%/*}"
HOST_ONLY="${SITE_HOST%%:*}"

log "Installing base packages"
export DEBIAN_FRONTEND=noninteractive
# Servers installed from an ISO often keep the install media as an apt source, which breaks apt-get update.
if grep -qsE '^deb .*(cdrom:|file:///cdrom)' /etc/apt/sources.list; then
  sed -i -E 's|^(deb .*(cdrom:\|file:///cdrom).*)$|# \1|' /etc/apt/sources.list
  echo "Disabled the install-media (cdrom) apt source."
fi
apt-get update -q
apt-get install -yq ca-certificates curl gnupg git openssl debian-keyring debian-archive-keyring apt-transport-https

log "Choosing the Atlas version"
# Releases are tags like v1.2.3 (a leading v is optional). "latest" is the highest one; pre-release tags
# (v1.3.0-rc1) are never picked automatically. Anything else must exist as a tag or branch.
REMOTE_TAGS="$(repo_git ls-remote --tags --refs "$REPO" | sed 's#.*refs/tags/##')" \
  || die "Can't read $REPO. If it's private, give a read-only access token with --repo-token-file."
if [[ "$ATLAS_VERSION" == latest ]]; then
  ATLAS_VERSION="$(grep -E '^v?[0-9]+\.[0-9]+\.[0-9]+$' <<<"$REMOTE_TAGS" | sort -V | tail -n 1 || true)"
  [[ -n "$ATLAS_VERSION" ]] || die "No published release was found on $REPO."
elif ! grep -qxF "$ATLAS_VERSION" <<<"$REMOTE_TAGS"; then
  repo_git ls-remote --exit-code --heads "$REPO" "$ATLAS_VERSION" >/dev/null \
    || die "\"$ATLAS_VERSION\" isn't a release or branch on $REPO. Releases: $(grep -E '^v?[0-9]+\.[0-9]+\.[0-9]+$' <<<"$REMOTE_TAGS" | sort -V | tail -n 5 | tr '\n' ' ')"
  echo "Note: $ATLAS_VERSION is a branch, not a release. Use it for testing only."
fi
INSTALLED="$(cat "$CONF_DIR/installed-version" 2>/dev/null || true)"
echo "Installing $ATLAS_VERSION${INSTALLED:+ (currently $INSTALLED)}."

log "PostgreSQL 16 (PGDG repository)"
if ! dpkg -s postgresql-16 >/dev/null 2>&1; then
  apt-get install -yq postgresql-common
  /usr/share/postgresql-common/pgdg/apt.postgresql.org.sh -y
  apt-get install -yq postgresql-16
fi
systemctl enable --now postgresql

# New servers get Node.js 24 (supported to April 2028). A server that already runs Node.js 22 keeps it, so an update
# never swaps the runtime underneath Atlas; System status says when to move, and the manual says how.
log "Node.js (NodeSource repository)"
if ! command -v node >/dev/null || [[ "$(node -p 'process.versions.node.split(".")[0]')" -lt 22 ]]; then
  install -d -m 0755 /etc/apt/keyrings
  curl -fsSL https://deb.nodesource.com/gpgkey/nodesource-repo.gpg.key | gpg --dearmor --yes -o /etc/apt/keyrings/nodesource.gpg
  echo "deb [signed-by=/etc/apt/keyrings/nodesource.gpg] https://deb.nodesource.com/node_24.x nodistro main" > /etc/apt/sources.list.d/nodesource.list
  apt-get update -q
  apt-get install -yq nodejs
fi
node -v

log "Caddy (official repository)"
if ! command -v caddy >/dev/null; then
  curl -fsSL https://dl.cloudsmith.io/public/caddy/stable/gpg.key | gpg --dearmor --yes -o /usr/share/keyrings/caddy-stable-archive-keyring.gpg
  curl -fsSL https://dl.cloudsmith.io/public/caddy/stable/debian.deb.txt > /etc/apt/sources.list.d/caddy-stable.list
  apt-get update -q
  apt-get install -yq caddy
fi

log "Service account and folders"
id "$SERVICE_USER" >/dev/null 2>&1 || useradd --system --home "$DATA_DIR" --shell /usr/sbin/nologin "$SERVICE_USER"
install -d -m 0750 -o "$SERVICE_USER" -g "$SERVICE_USER" "$DATA_DIR" "$DATA_DIR/backups"
install -d -m 0750 -o root -g "$SERVICE_USER" "$CONF_DIR"
# The updater's folder is root's; Atlas can only read it, and write update requests to inbox/.
install -d -m 0750 -o root -g "$SERVICE_USER" "$UPDATER_DIR"
install -d -m 0700 -o "$SERVICE_USER" -g "$SERVICE_USER" "$UPDATER_DIR/inbox"

log "Master key"
if [[ ! -f "$KEY_FILE" ]]; then
  openssl rand 32 | base64 | tr '+/' '-_' | tr -d '=\n' > "$KEY_FILE"
  NEW_KEY=1
fi
chown root:"$SERVICE_USER" "$KEY_FILE"; chmod 0640 "$KEY_FILE"

log "Database"
if [[ -f "$ENV_FILE" ]] && grep -q '^DATABASE_URL=' "$ENV_FILE"; then
  DATABASE_URL="$(grep -E '^DATABASE_URL=' "$ENV_FILE" | cut -d= -f2-)"
else
  DB_PASS="$(openssl rand -hex 24)"
  if sudo -u postgres psql -tAc "SELECT 1 FROM pg_roles WHERE rolname='$DB_USER'" | grep -q 1; then
    sudo -u postgres psql -q -c "ALTER ROLE $DB_USER WITH LOGIN PASSWORD '$DB_PASS'"
  else
    sudo -u postgres psql -q -c "CREATE ROLE $DB_USER WITH LOGIN PASSWORD '$DB_PASS'"
  fi
  DATABASE_URL="postgres://$DB_USER:$DB_PASS@127.0.0.1:5432/$DB_NAME"
fi
sudo -u postgres psql -tAc "SELECT 1 FROM pg_database WHERE datname='$DB_NAME'" | grep -q 1 \
  || sudo -u postgres createdb -O "$DB_USER" "$DB_NAME"

log "Settings ($ENV_FILE)"
declare -A SETTINGS=()
if [[ -f "$ENV_FILE" ]]; then
  while IFS='=' read -r k v; do [[ "$k" =~ ^[A-Z_]+$ ]] && SETTINGS["$k"]="$v"; done < "$ENV_FILE"
fi
SETTINGS[NODE_ENV]=production
SETTINGS[DATABASE_URL]="$DATABASE_URL"
SETTINGS[PUBLIC_URL]="$PUBLIC_URL"
SETTINGS[HOST]=127.0.0.1
SETTINGS[PORT]="$PORT"
# Only Caddy on this server is trusted to say who the visitor is. atlas-access widens this for a reverse proxy.
[[ -z "${SETTINGS[TRUST_PROXY]:-}" || "${SETTINGS[TRUST_PROXY]}" == true ]] && SETTINGS[TRUST_PROXY]="127.0.0.1,::1"
SETTINGS[ATLAS_MASTER_KEY_FILE]="$KEY_FILE"
SETTINGS[ATLAS_DATA_DIR]="$DATA_DIR"
SETTINGS[ATLAS_UPDATER_DIR]="$UPDATER_DIR"
if [[ "$REPO" =~ ^https://github\.com/([A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+)$ ]]; then
  SETTINGS[ATLAS_UPDATE_REPO]="${BASH_REMATCH[1]%.git}"
elif [[ "$REPO" =~ ^https://[A-Za-z0-9.-]+(:[0-9]+)?/[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$ ]]; then
  SETTINGS[ATLAS_UPDATE_REPO]="${REPO%.git}"
fi
# Atlas reads the token to look for new releases; the updater reads it to fetch them.
if [[ -n "$REPO_TOKEN" ]]; then
  (umask 077; printf '%s\n' "$REPO_TOKEN" > "$TOKEN_FILE.tmp")
  chown root:"$SERVICE_USER" "$TOKEN_FILE.tmp"; chmod 0640 "$TOKEN_FILE.tmp"; mv "$TOKEN_FILE.tmp" "$TOKEN_FILE"
fi
if [[ -f "$TOKEN_FILE" ]]; then
  SETTINGS[ATLAS_UPDATE_TOKEN_FILE]="$TOKEN_FILE"
else
  unset 'SETTINGS[ATLAS_UPDATE_TOKEN_FILE]'
fi
: "${SETTINGS[LOG_LEVEL]:=info}"
umask 027
{ for k in $(printf '%s\n' "${!SETTINGS[@]}" | sort); do echo "$k=${SETTINGS[$k]}"; done; } > "$ENV_FILE.tmp"
mv "$ENV_FILE.tmp" "$ENV_FILE"
chown root:"$SERVICE_USER" "$ENV_FILE"; chmod 0640 "$ENV_FILE"

log "Getting Atlas $ATLAS_VERSION"
BUILD_DIR="$(mktemp -d)"
trap 'rm -rf "$BUILD_DIR"' EXIT
mkdir "$BUILD_DIR/src"
PACKAGE="msp-atlas-${ATLAS_VERSION#v}.tar.gz"
PACKAGE_STATUS=404
if [[ "$REPO" == https://* && "$REPO_ORIGIN" != https://github.com && "$ATLAS_VERSION" =~ ^v?[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
  PACKAGE_STATUS="$(release_file "$PACKAGE" "$BUILD_DIR/$PACKAGE")"
fi
if [[ "$PACKAGE_STATUS" == 200 ]]; then
  [[ "$(release_file "$PACKAGE.sha256" "$BUILD_DIR/$PACKAGE.sha256")" == 200 ]] \
    || die "The checksum for $PACKAGE couldn't be downloaded, so nothing was installed."
  EXPECTED="$(awk 'NR == 1 { print tolower($1) }' "$BUILD_DIR/$PACKAGE.sha256")"
  [[ "$EXPECTED" =~ ^[0-9a-f]{64}$ && "$(sha256sum "$BUILD_DIR/$PACKAGE" | cut -d' ' -f1)" == "$EXPECTED" ]] \
    || die "$PACKAGE doesn't match its checksum, so nothing was installed. Try again."
  tar -xzf "$BUILD_DIR/$PACKAGE" -C "$BUILD_DIR/src" --strip-components=1 --no-same-owner --no-same-permissions
  PACKAGED="$(node -p 'require(process.argv[1]).version' "$BUILD_DIR/src/package.json" 2>/dev/null || true)"
  [[ "$PACKAGED" == "${ATLAS_VERSION#v}" && -f "$BUILD_DIR/src/apps/server/dist/index.js" ]] \
    || die "$PACKAGE doesn't hold Atlas ${ATLAS_VERSION#v}, so nothing was installed."
  rm -f "$BUILD_DIR/$PACKAGE"
elif [[ "$PACKAGE_STATUS" == 404 ]]; then
  # No package with this release: build it, if the repository holds the source.
  repo_git clone -q --depth 1 --branch "$ATLAS_VERSION" "$REPO" "$BUILD_DIR/src"
  [[ -f "$BUILD_DIR/src/package-lock.json" ]] || die "Release $ATLAS_VERSION on $REPO has no $PACKAGE to install."
  ( cd "$BUILD_DIR/src" && npm ci --no-audit --no-fund && npm run build && npm prune --omit=dev --no-audit --no-fund )
else
  die "$PACKAGE couldn't be downloaded from $REPO (HTTP $PACKAGE_STATUS). Nothing was installed; try again later."
fi
STARTED_AT="$(date '+%F %T')"
systemctl stop msp-atlas 2>/dev/null || true
rm -rf "$APP_DIR.new" && mv "$BUILD_DIR/src" "$APP_DIR.new"
rm -rf "$APP_DIR.old"; [[ -d "$APP_DIR" ]] && mv "$APP_DIR" "$APP_DIR.old"
mv "$APP_DIR.new" "$APP_DIR"
# Code is root-owned and read-only to the service account.
chown -R root:"$SERVICE_USER" "$APP_DIR"; chmod -R u=rwX,g=rX,o= "$APP_DIR"

log "systemd service (msp-atlas)"
cat > /etc/systemd/system/msp-atlas.service <<EOF
[Unit]
Description=MSP Atlas
After=network-online.target postgresql.service
Wants=network-online.target
Requires=postgresql.service

[Service]
User=$SERVICE_USER
Group=$SERVICE_USER
WorkingDirectory=$APP_DIR
EnvironmentFile=$ENV_FILE
ExecStart=/usr/bin/node apps/server/dist/index.js
Restart=on-failure
RestartSec=5
NoNewPrivileges=true
ProtectSystem=strict
ProtectHome=true
PrivateTmp=true
ReadWritePaths=$DATA_DIR $UPDATER_DIR/inbox
ProtectKernelTunables=true
ProtectControlGroups=true
RestrictSUIDSGID=true

[Install]
WantedBy=multi-user.target
EOF

log "Updater (Settings -> Updates)"
# The units come from this (running, known-good) installer. The scripts they run are only replaced
# with the new release's copies once it has passed the readiness check below.
cat > /etc/systemd/system/msp-atlas-updater.path <<EOF
[Unit]
Description=Watch for MSP Atlas update requests

[Path]
PathExists=$UPDATER_DIR/inbox/request.json
Unit=msp-atlas-updater.service

[Install]
WantedBy=multi-user.target
EOF
cat > /etc/systemd/system/msp-atlas-updater.service <<EOF
[Unit]
Description=Install a requested MSP Atlas update
# Each update or service action is one start. systemd's default (5 starts in 10 seconds) would stop the watcher
# for good if an administrator restarted a few services in a row; this still stops a helper that keeps failing.
StartLimitIntervalSec=60
StartLimitBurst=20

[Service]
Type=oneshot
ExecStart=/usr/local/sbin/atlas-updater
TimeoutStartSec=30min
EOF

systemctl daemon-reload
systemctl enable --now msp-atlas
systemctl enable --now msp-atlas-updater.path

# A tunnel or reverse proxy chosen earlier keeps its own Caddy settings; atlas-access puts them back below.
SAVED_MODE="$(grep -E '^MODE=' "$CONF_DIR/access.conf" 2>/dev/null | cut -d= -f2 || true)"
TLS_LINE=""
if [[ -n "$SAVED_MODE" && "$SAVED_MODE" != direct && -z "$ACCESS" ]]; then
  log "Keeping the $SAVED_MODE settings for how Atlas is reached"
else
log "Caddy HTTPS proxy for $SITE_HOST"
if [[ "$HOST_ONLY" =~ ^[0-9.]+$ || "$HOST_ONLY" != *.* ]]; then TLS_LINE="	tls internal"; fi
cat > /etc/caddy/Caddyfile <<EOF
$SITE_HOST {
$TLS_LINE
	encode zstd gzip
	reverse_proxy 127.0.0.1:$PORT
	header -Server
}
EOF
fi
systemctl enable caddy >/dev/null
systemctl reload caddy 2>/dev/null || systemctl restart caddy

log "Waiting for Atlas"
for _ in $(seq 1 60); do
  # Atlas only answers requests addressed to its public host.
  curl -fsS -H "Host: $SITE_HOST" "http://127.0.0.1:$PORT/readyz" >/dev/null 2>&1 && READY=1 && break
  sleep 2
done
[[ "${READY:-}" == 1 ]] || { journalctl -u msp-atlas -n 40 --no-pager; die "Atlas did not become ready."; }
rm -rf "$APP_DIR.old"

# Only now that the new release is up: install its installer and updater (an update that fails before this
# point leaves the previous, working copies in place for the rollback and for later updates).
# Prefer the copies shipped with the release; fall back to the ones beside this script. (Releases before
# this one don't ship deploy/linux, and the updater runs this script as /usr/local/sbin/atlas-install.)
SELF="$(readlink -f "$0")"
SCRIPT_DIR="$(dirname "$SELF")"
INSTALL_SRC="$SELF"
UPDATER_SRC="$SCRIPT_DIR/atlas-updater.sh"; [[ -f "$UPDATER_SRC" ]] || UPDATER_SRC="$SCRIPT_DIR/atlas-updater"
if [[ -f "$APP_DIR/deploy/linux/atlas-updater.sh" ]]; then
  INSTALL_SRC="$APP_DIR/deploy/linux/install-atlas.sh"
  UPDATER_SRC="$APP_DIR/deploy/linux/atlas-updater.sh"
fi
ACCESS_SRC="$SCRIPT_DIR/atlas-access.sh"
[[ -f "$APP_DIR/deploy/linux/atlas-access.sh" ]] && ACCESS_SRC="$APP_DIR/deploy/linux/atlas-access.sh"
# `install` replaces the file rather than rewriting it, so a running copy of this script isn't disturbed.
for pair in "$INSTALL_SRC:/usr/local/sbin/atlas-install" "$UPDATER_SRC:/usr/local/sbin/atlas-updater" \
  "$ACCESS_SRC:/usr/local/sbin/atlas-access"; do
  src="${pair%%:*}"; dst="${pair#*:}"
  [[ -f "$src" ]] || continue
  [[ "$(readlink -f "$src")" == "$(readlink -f "$dst")" ]] || install -m 0755 -o root -g root "$src" "$dst"
done
printf 'REPO=%q\n' "$REPO" > "$CONF_DIR/updater.conf"; chmod 0644 "$CONF_DIR/updater.conf"

# How people reach Atlas: a choice made now, or the one saved before (Administration -> Remote access).
if [[ -n "$ACCESS" ]]; then
  log "Setting up $ACCESS access"
  ACCESS_ARGS=(apply --mode "$ACCESS" --public-url "$PUBLIC_URL")
  [[ -n "$TUNNEL_TOKEN_FILE" ]] && ACCESS_ARGS+=(--token-file "$TUNNEL_TOKEN_FILE")
  [[ -n "$TAILSCALE_KEY_FILE" ]] && ACCESS_ARGS+=(--auth-key-file "$TAILSCALE_KEY_FILE")
  [[ -n "$FUNNEL" ]] && ACCESS_ARGS+=(--funnel)
  [[ -n "$TRUSTED_PROXY" ]] && ACCESS_ARGS+=(--trusted "$TRUSTED_PROXY")
  /usr/local/sbin/atlas-access "${ACCESS_ARGS[@]}"
  PUBLIC_URL="$(grep -E '^PUBLIC_URL=' "$ENV_FILE" | cut -d= -f2-)"
elif [[ -n "$SAVED_MODE" && "$SAVED_MODE" != direct ]]; then
  /usr/local/sbin/atlas-access reapply
fi

echo
echo "$ATLAS_VERSION" > "$CONF_DIR/installed-version"; chmod 0644 "$CONF_DIR/installed-version"
echo "MSP Atlas $ATLAS_VERSION is running at $PUBLIC_URL"
SETUP_LINE="$(journalctl -u msp-atlas --no-pager --since "$STARTED_AT" | grep -o 'First-run setup code: .*' | tail -1 || true)"
[[ -n "$SETUP_LINE" ]] && echo "$SETUP_LINE  (valid until the first account is created)"
if [[ -n "${NEW_KEY:-}" ]]; then
  echo
  echo "A new master key was created at $KEY_FILE."
  echo "Copy it somewhere safe and separate from backups. Without it, encrypted data cannot be recovered."
fi
[[ -n "$TLS_LINE" ]] && echo "Caddy is using a self-signed certificate; browsers will warn until you trust Caddy's local CA."
echo "Logs: journalctl -u msp-atlas -f     Settings: $ENV_FILE"
