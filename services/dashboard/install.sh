#!/usr/bin/env bash
set -euo pipefail

# Runs as root via `holistic setup dashboard`. system_prep has already created the
# `holistic` user + groups, /etc/holistic + /var/lib/holistic, and installed the user
# wrappers + sudoers (including the holistic-fs line) + the PAM service. This script
# adds the file broker, builds the frontend, installs the backend, and wires systemd + Caddy.

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$HERE/../.." && pwd)"

# Where the instance root answers from, and with which application — declared ONCE and read here
# rather than restated: the directory this install copies the built face into and the directory the
# edge written below reads it from are then the same fact, and cannot drift apart into a host that
# serves nothing while its face sits in place (see lib/holistic-serve.sh for what was measured).
# shellcheck source=lib/holistic-serve.sh
source "$HERE/lib/holistic-serve.sh"
# This script runs as root, empties a serve root and hands directories to the service account. The
# check seams that let a fixture host be built elsewhere must not survive into that, whoever exported
# them and however this script was reached.
holistic_refuse_test_seam || { echo "[dashboard] ERROR: refusing to install against a fixture path (reason above)" >&2; exit 1; }
APP="$HOLISTIC_SERVICE_ROOT/$HOLISTIC_ROOT_APP"
WWW="$(holistic_root_app_www)"
VENV="$APP/venv"

echo "[dashboard] installing system packages..."
# Caddy is not in Ubuntu's default repos — add the official Caddy apt repo first,
# otherwise `apt-get install caddy` fails and the dashboard has no reverse proxy.
if ! command -v caddy >/dev/null; then
    apt-get install -y -qq debian-keyring debian-archive-keyring apt-transport-https curl gnupg >/dev/null
    curl -fsSL https://dl.cloudsmith.io/public/caddy/stable/gpg.key \
        | gpg --dearmor -o /usr/share/keyrings/caddy-stable-archive-keyring.gpg
    curl -fsSL https://dl.cloudsmith.io/public/caddy/stable/debian.deb.txt \
        > /etc/apt/sources.list.d/caddy-stable.list
    apt-get update -qq
fi
apt-get install -y -qq python3-venv caddy openssl >/dev/null

# Node 22+ for the frontend build (the pnpm/corepack toolchain uses node:sqlite, added in
# Node 22.5). Install/upgrade via NodeSource if node is missing OR too old — note an existing
# old node must NOT be left in place, so we check the major version, not just presence.
NODE_MAJOR="$(node -v 2>/dev/null | sed -n 's/^v\([0-9][0-9]*\).*/\1/p')"
if [ -z "$NODE_MAJOR" ] || [ "$NODE_MAJOR" -lt 22 ]; then
    curl -fsSL https://deb.nodesource.com/setup_24.x | bash - >/dev/null 2>&1 || true
    apt-get install -y -qq nodejs >/dev/null
fi
corepack enable >/dev/null 2>&1 || npm install -g pnpm >/dev/null 2>&1

# File broker — root-owned, group smbusers, not group/other-writable. It runs AS the target
# family user (`sudo -u <user>`), so that user must be able to EXECUTE it; group MUST be the
# sudoers runas ceiling (%smbusers), NOT holistic — family users aren't in holistic, so a
# holistic-group binary fails to exec with EACCES ("cannot execute … Permission denied").
install -m 0750 -o root -g smbusers "$HERE/sbin/holistic-fs" /usr/local/sbin/holistic-fs

# Validate the sudoers drop-in written by system_prep before relying on it.
visudo -cf /etc/sudoers.d/holistic >/dev/null

# JWT signing secret (32 bytes), readable only by the backend user.
if [[ ! -s /etc/holistic/jwt-secret ]]; then
    ( umask 077; openssl rand -hex 32 > /etc/holistic/jwt-secret )
    chown holistic:holistic /etc/holistic/jwt-secret
    chmod 600 /etc/holistic/jwt-secret
fi

echo "[dashboard] building frontend..."
# The pnpm workspace root is the REPO ROOT: it spans the project-neutral SDK (holisdk/*) and
# the dashboard app (frontend/app), and the build intentionally reaches sibling paths
# (e.g. services/*/ui), so it must run inside the repo — not an isolated copy.
# Building in-tree as root would otherwise leave root-owned node_modules/dist in the
# user's working copy, and a pre-existing one then blocks the next `pnpm install` with
# a no-TTY purge prompt. Guard both: CI=true keeps pnpm non-interactive, and an EXIT
# trap hands every generated tree (root + package node_modules, dist) back to the repo owner
# even if the build fails — so nothing root-owned is ever left behind (this also self-heals
# trees from older installs).
REPO_OWNER="$(stat -c '%u:%g' "$REPO_ROOT")"
trap 'chown -R "$REPO_OWNER" "$REPO_ROOT/node_modules" "$REPO_ROOT/holisdk" "$REPO_ROOT/frontend" 2>/dev/null || true' EXIT
# export (not just a prefix) so CI=true covers BOTH pnpm calls — the build step runs
# an implicit deps-status-check that would otherwise re-enter install interactively and
# abort on the no-TTY purge prompt.
( cd "$REPO_ROOT" && export CI=true && pnpm install --silent && pnpm --filter @holistic/app build )
install -d -o holistic -g holistic "$WWW"
rm -rf "${WWW:?}/"*
cp -r "$REPO_ROOT/frontend/app/dist/." "$WWW/"
# A COPIED FACE IS NOT YET A SERVED FACE. The browser fetches every byte of this tree through the
# edge, which runs under a different account than the build; a tree the edge cannot read answers 404
# over a start page that is present. So the permissions follow the public role, and that the edge can
# read it is PROVEN here — a face that did not become servable ends this install with the reason,
# instead of a green run over a dashboard nobody can open.
holistic_serve_root_readable "$WWW"
if ! reason="$(holistic_serve_root_check "$WWW" 2>&1)"; then
    echo "[dashboard] ERROR: the built dashboard did not become servable at $WWW: $reason" >&2
    echo "[dashboard] the instance root has no face — this install is incomplete, not done" >&2
    exit 1
fi
echo "[dashboard] instance root: the $HOLISTIC_ROOT_APP dashboard is installed and readable at $WWW"

echo "[dashboard] installing backend (venv)..."
python3 -m venv "$VENV"
"$VENV/bin/pip" install -q --upgrade pip
# The ONE installable package definition lives at the repo root (see /pyproject.toml): the
# delivery chain builds the artifact from there, so this hand install uses the same source.
"$VENV/bin/pip" install -q "$REPO_ROOT"
chown -R holistic:holistic "$APP"

echo "[dashboard] configuring systemd..."
# The unit is the delivery package's source of truth (setup/<unit>.service — the same file the
# chain installs on a fresh host), so this hand install installs that very file.
install -m 0644 "$REPO_ROOT/setup/holistic-dashboard.service" /etc/systemd/system/holistic-dashboard.service
systemctl daemon-reload
systemctl enable holistic-dashboard >/dev/null 2>&1 || true
systemctl restart holistic-dashboard

# Rights standard: declare samba's permissions (drop-in) + create their backing groups.
# `holistic setup` reconciles default-on rights for existing users afterwards.
echo "[dashboard] declaring samba permissions..."
install -d -o holistic -g holistic -m 0755 /etc/holistic/permissions.d
install -m 0644 "$HERE/permissions/samba.json" /etc/holistic/permissions.d/samba.json
python3 "$HERE/lib/holistic-perms.py" ensure-groups /etc/holistic/permissions.d

# Configuration standard (the mirror of the rights standard): services DECLARE their settings
# in config.d drop-ins; the dashboard's Configuration tab WRITES the admin-set values, one file
# per service, into /var/lib/holistic/config — which every service daemon (group `holistic`)
# reads live. Only the two directories belong to the dashboard; the manifests are the services'.
echo "[dashboard] preparing configuration drop-ins..."
install -d -o holistic -g holistic -m 0755 /etc/holistic/config.d
install -d -o holistic -g holistic -m 0750 /var/lib/holistic/config
# The dashboard delegates its OWN admin-tunable settings (upload/session limits) to the central
# Configuration tab like every other service, instead of keeping them env-only.
install -m 0644 "$HERE/config/dashboard.json" /etc/holistic/config.d/dashboard.json
python3 "$HERE/lib/holistic-config.py" validate /etc/holistic/config.d

# Consumption standard (the third mirror of the rights standard): services DECLARE which metrics
# they report in usage.d drop-ins; each service WRITES its current values into the passive report
# pool /var/lib/holistic/usage (one file per service), which the dashboard's Consumption tab READS
# and aggregates. It unifies AI-token, compute and storage telemetry behind one surface.
echo "[dashboard] declaring consumption metrics..."
install -d -o holistic -g holistic -m 0755 /etc/holistic/usage.d
install -d -o holistic -g holistic -m 0750 /var/lib/holistic/usage
install -m 0644 "$HERE/usage/dashboard.json" /etc/holistic/usage.d/dashboard.json
install -m 0644 "$HERE/usage/samba.json" /etc/holistic/usage.d/samba.json
python3 "$HERE/lib/holistic-usage.py" validate /etc/holistic/usage.d

# MCP standard (backend-only): services DECLARE the capabilities they expose over MCP in mcp.d
# drop-ins (name + backing right + description). The central /api/mcp server serves the in-code
# registry; these manifests are the auditable declaration of the surface, so the invariant "every
# MCP capability is covered by the rights system" is checked at install time.
echo "[dashboard] declaring MCP capabilities..."
install -d -o holistic -g holistic -m 0755 /etc/holistic/mcp.d
install -m 0644 "$HERE/mcp/samba.json" /etc/holistic/mcp.d/samba.json
python3 "$HERE/lib/holistic-mcp.py" validate /etc/holistic/mcp.d

echo "[dashboard] configuring Caddy..."
install -d /etc/caddy
install -d "$HOLISTIC_EDGE_CONF_DIR"   # drop-in dir for per-service routes (e.g. hostek); imported by the edge

# NO OTHER SERVICE ANSWERS AT THE INSTANCE ROOT. The drop-ins are imported inside this host's one
# site block, so a route file that serves without a path of its own would answer the root before the
# edge's own root block does — a browser asking for the instance would get that service's interface.
# The files are therefore judged BEFORE the edge is written, each by name, and a refusal is reported
# to its owner rather than silently overwritten or served. A judgement that could not be made is not
# a pass either: the edge is not written on a host where the routes could not be read.
judged=0; claims="$(holistic_edge_root_claims)" || judged=$?
if [[ "$judged" != 0 ]]; then
    if [[ "$judged" == 1 ]]; then
        echo "[dashboard] ERROR: a per-service route file cannot be imported by this host's edge. A" >&2
        echo "[dashboard]        route serves only under its own path (handle /api/services/<id>/*);" >&2
        echo "[dashboard]        the instance root belongs to the $HOLISTIC_ROOT_APP dashboard:" >&2
        printf '%s\n' "$claims" | sed 's/^/[dashboard]        /' >&2
    else
        echo "[dashboard] ERROR: the per-service route files could not be judged (reason above) —" >&2
        echo "[dashboard]        refusing to write an edge whose instance root cannot be shown to be" >&2
        echo "[dashboard]        this dashboard's." >&2
    fi
    exit 1
fi

# The edge is generated from the one declaration (lib/holistic-serve.sh), and PROVEN to load before
# it is put in place: `systemctl reload caddy` keeps the running config and reports success when the
# new file is broken, so an unvalidated write is exactly how a host keeps answering with yesterday's
# edge while the install claims to have changed it. The validation runs against a throwaway data
# directory: validating a site with `tls internal` otherwise materialises a local certificate
# authority — a private key this install has no business creating in root's home.
holistic_edge_caddyfile_text > /etc/caddy/Caddyfile.new
chmod 0644 /etc/caddy/Caddyfile.new
caddyhome="$(mktemp -d)"
if ! out="$(HOME="$caddyhome" XDG_DATA_HOME="$caddyhome" XDG_CONFIG_HOME="$caddyhome" \
            caddy validate --adapter caddyfile --config /etc/caddy/Caddyfile.new 2>&1)"; then
    rm -rf "$caddyhome"; rm -f /etc/caddy/Caddyfile.new
    echo "[dashboard] ERROR: this host's edge — the generated site and the route files it imports —" >&2
    echo "[dashboard]        is not a loadable Caddy configuration; nothing was installed. The error" >&2
    echo "[dashboard]        below names the file and line at fault:" >&2
    printf '%s\n' "$out" | tail -20 | sed 's/^/[dashboard]        /' >&2
    exit 1
fi
rm -rf "$caddyhome"
mv /etc/caddy/Caddyfile.new /etc/caddy/Caddyfile
systemctl reload caddy 2>/dev/null || systemctl restart caddy \
    || { echo "[dashboard] ERROR: caddy did not take the new edge (reload and restart both failed) — the instance root still answers with the previous configuration" >&2; exit 1; }

echo "[dashboard] installed and started"
