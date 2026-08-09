# holistic-serve.sh — WHAT THE INSTANCE ROOT ANSWERS WITH, and where that face lives.
#
# Sourced by services/dashboard/install.sh (which installs the dashboard's face and writes this
# host's edge) and by the ./holistic orchestrator (which reports the state). ONE declaration, several
# readers: a second source for this one fact is how a dashboard ends up delivered where the edge does
# not look. Measured on 2026-08-09: the built dashboard lay complete inside the delivery package on
# the production host while its serve root did not exist there, and the host edge — pointed at the
# state directory of ONE service by a name it found lying around — answered the instance root with
# that other service's login screen. The absence and the wrong answer hid each other.
#
# Conventions (as in holistic-user.sh): no `set -e` here, callers own their error mode; the checking
# functions return non-zero with the named reason on stderr and never exit for their caller.

# ── THE ROOT APPLICATION ─────────────────────────────────────────────────────────────────────────
# The root of an instance is the root application of the LANDSCAPE — the dashboard through which
# every service is reached — and never whichever service happens to have laid files on the host.
# This repository IS that dashboard, so the identity is stated here as self-knowledge; it is not
# derived from a directory or repository name found on the host, because a host that reads the
# answer off a name serves whatever it finds. The delivery chain decides the same fact once on its
# own side (its shared setup library names the landscape's root application for the edge it writes),
# so a delivered host and a hand-installed host answer the root with the same application.
HOLISTIC_ROOT_APP="holistic"

# Where services are installed on a host (/opt/<repo>/venv, /opt/<repo>/www), and where the other
# services drop their own routes. Both have an environment override, and both overrides are a TEST
# SEAM: they let a check build a whole fixture host under a temporary directory without a second copy
# of the serve convention. A privileged install REFUSES to run while one is set
# (holistic_refuse_test_seam) — it deletes what stands in the serve root and hands a tree to the
# service account, and neither belongs anywhere a variable happened to point.
HOLISTIC_SERVICE_ROOT_DEFAULT="/opt"
HOLISTIC_EDGE_CONF_DIR_DEFAULT="/etc/caddy/conf.d"
HOLISTIC_SERVICE_ROOT="${HOLISTIC_SERVICE_ROOT:-$HOLISTIC_SERVICE_ROOT_DEFAULT}"
HOLISTIC_EDGE_CONF_DIR="${HOLISTIC_EDGE_CONF_DIR:-$HOLISTIC_EDGE_CONF_DIR_DEFAULT}"

# holistic_refuse_test_seam — 0 when this process addresses the host's own directories, 1 with the
# named seam on stderr otherwise. Called by anything that WRITES.
holistic_refuse_test_seam() {
    local bad=0
    if [[ "$HOLISTIC_SERVICE_ROOT" != "$HOLISTIC_SERVICE_ROOT_DEFAULT" ]]; then
        echo "HOLISTIC_SERVICE_ROOT is set to '$HOLISTIC_SERVICE_ROOT' — that is a seam for checks against a fixture host, not a setting; an install writes to $HOLISTIC_SERVICE_ROOT_DEFAULT and deletes what stands in its serve root" >&2
        bad=1
    fi
    if [[ "$HOLISTIC_EDGE_CONF_DIR" != "$HOLISTIC_EDGE_CONF_DIR_DEFAULT" ]]; then
        echo "HOLISTIC_EDGE_CONF_DIR is set to '$HOLISTIC_EDGE_CONF_DIR' — that is a seam for checks against a fixture host, not a setting; this host's routes live in $HOLISTIC_EDGE_CONF_DIR_DEFAULT" >&2
        bad=1
    fi
    return "$bad"
}

# holistic_service_www <repo> — THE serve-root convention of the landscape: a service's web face is
# served from /opt/<repo>/www, symmetric to the /opt/<repo>/venv its program is installed into. The
# delivery chain stamps this very convention into every package it builds (`web.root` beside
# `build.kind`) and its receiver installs the delivered face there. So the hand install below and an
# unattended delivery put the face in the SAME place — the place this host's edge is told to look.
holistic_service_www() {  # <repo>
    local repo="${1:-}"
    [[ -n "$repo" ]] || { echo "holistic_service_www: no service name given" >&2; return 1; }
    printf '%s/%s/www' "$HOLISTIC_SERVICE_ROOT" "$repo"
}

# holistic_root_app_www — the serve root the INSTANCE ROOT answers from: the root application's own
# serve root. The edge must know it BEFORE any face has arrived (a host is set up first and delivered
# to afterwards), so it follows from the two facts above and never from what is currently on disk.
holistic_root_app_www() {
    holistic_service_www "$HOLISTIC_ROOT_APP"
}

# ── A FACE THAT ARRIVED IS A FACE THE EDGE CAN READ ──────────────────────────────────────────────

# holistic_serve_root_readable <serve-root> — DERIVE the permissions from the public role:
# directories traversable, files readable for every reader (a+rX), whoever built the tree and under
# whatever umask. World-read needs no knowledge of the webserver's account — which is instance
# configuration this repository does not carry — and makes the tree reachable for any edge identity.
#
# The tree is not enough: a reader walks EVERY directory on the way, so one unreadable parent makes a
# perfectly readable serve root unreachable. The walk therefore continues upward — but only inside
# this service's own territory, never up to /opt itself or beyond, because opening a system directory
# is not a repair this install is entitled to make. A parent above that is only ever REPORTED.
holistic_serve_root_readable() {  # <serve-root>
    local dir
    chmod -R a+rX "$1"
    dir="$(dirname -- "$1")"
    while [[ "$dir" == "$HOLISTIC_SERVICE_ROOT"/* ]]; do
        chmod a+x "$dir" 2>/dev/null || true
        dir="$(dirname -- "$dir")"
    done
}

# holistic_serve_root_check <serve-root> — PROVE the edge can read the start page. A face the
# webserver cannot read is a 404 over a page that is present, which is not a delivered face either;
# an install that copied files and stopped there has proven nothing. Running as root we DROP to
# `nobody` — the nologin account every host has — and read index.html: if `nobody` can read it, the
# edge can too, whatever account it runs under. That single test covers the whole path at once, so
# when it FAILS the same walk the reader makes is repeated on the mode bits to name the one directory
# or file that stops it — an unnamed refusal would send somebody looking at the wrong end of the path.
# Unprivileged (the status line, and the fixture check) no drop is possible, so the walk IS the proof:
# every directory from the service root down must be traversable by others and the start page
# readable by them. The named reason goes to stderr and the function RETURNS non-zero — it never
# exits — so each caller decides what to report first.
holistic_serve_root_check() {  # <serve-root> → 0 if the edge can read the start page, else 1
    local root="$1" index="$1/index.html" mode d chain=() dropped=0
    [[ -d "$root" ]] || {
        echo "the serve root $root does not exist — the root application's face is not installed on this host (nothing to serve at the instance root)" >&2
        return 1
    }
    [[ -f "$index" ]] || {
        echo "the serve root $root has no index.html — the browser has no start page to fetch (the face is incomplete)" >&2
        return 1
    }
    if [[ "$(id -u)" == 0 ]] && command -v runuser >/dev/null 2>&1 && getent passwd nobody >/dev/null 2>&1; then
        runuser -u nobody -- test -r "$index" && return 0
        dropped=1
    fi
    d="$root"
    while [[ "$d" == "$HOLISTIC_SERVICE_ROOT"/* ]]; do
        chain=("$d" "${chain[@]}")
        d="$(dirname -- "$d")"
    done
    chain=("$HOLISTIC_SERVICE_ROOT" "${chain[@]}")
    for d in "${chain[@]}"; do
        mode="$(stat -c %a "$d" 2>/dev/null || echo 0)"
        [[ "$(( 8#${mode:-0} & 1 ))" == 1 ]] && continue
        echo "the directory $d is not traversable by other readers (mode $mode) — the webserver never reaches the start page below it (404 over a present page)" >&2
        return 1
    done
    mode="$(stat -c %a "$index" 2>/dev/null || echo 0)"
    if [[ "$(( 8#${mode:-0} & 4 ))" != 4 ]]; then
        echo "the start page $index lacks other-read (mode $mode) — the webserver could not read it (404 over a present page)" >&2
        return 1
    fi
    [[ "$dropped" == 1 ]] || return 0
    echo "the start page $index is NOT readable by an unprivileged reader ('nobody') although every mode on the way permits it — something outside the mode bits denies it (an access control list, or a mount option); the webserver would answer 404 over a present page" >&2
    return 1
}

# ── NO OTHER SERVICE ANSWERS AT THE INSTANCE ROOT ────────────────────────────────────────────────
# Per-service route files (conf.d drop-ins) are imported INSIDE this host's one site block, so a
# drop-in that serves without a path of its own answers the instance root — a browser asking for the
# instance gets that service's interface, which is precisely the state measured on production. A
# route file therefore serves only UNDER ITS OWN PATH.
#
# THE JUDGE READS THE ROUTES, NOT THE TEXT. Searching the text for suspicious words is guessing at a
# grammar: `handle /*`, `handle_path /*`, a named matcher that matches everything, and a bare
# `redir / …` all reach the root while looking nothing alike, and a path-scoped `respond` or a
# `handle` nested inside a path-scoped block look dangerous and are not. Both mistakes are expensive
# — one lets a service take the instance root, the other refuses to install a dashboard over a route
# file this repository does not own. So each file is handed to Caddy's OWN adapter and the resulting
# routes are judged: a route is acceptable when it carries a path that excludes the root, and a
# handler reachable without such a path claims the root. Blocks that merely wrap other routes
# (`route { … }`, `handle { … }`) are followed inward, so only what actually SERVES is judged.

# The route judge, run over the adapted JSON on stdin: exit 1 when some handler is reachable without
# a path of its own, 0 when every one of them is under a path that is not the root.
HOLISTIC_ROUTE_JUDGE_PY='
import json, sys

ROOT_PATHS = ("/", "*", "/*")

def scoped(route):
    """True when this route can only be reached under a path that is not the instance root."""
    sets = route.get("match") or []
    if not sets:
        return False                      # no matcher at all — every request reaches it
    for one in sets:                      # match sets are alternatives: one unscoped set is enough
        paths = one.get("path") or []
        if not paths or any(p in ROOT_PATHS for p in paths):
            return False
    return True

def claims(routes, under_path):
    for route in routes:
        here = under_path or scoped(route)
        for handler in route.get("handle") or []:
            if handler.get("handler") == "subroute":
                if claims(handler.get("routes") or [], here):
                    return True
            elif not here:
                return True
    return False

config = json.load(sys.stdin)
servers = ((config.get("apps") or {}).get("http") or {}).get("servers") or {}
sys.exit(1 if any(claims(s.get("routes") or [], False) for s in servers.values()) else 0)
'

# holistic_edge_root_claims [<conf-dir>] — judge every route file in the directory. Prints one line
# per file that may not be imported, and returns: 0 clean (or nothing to judge), 1 a file was
# refused, 2 the judgement could not be made and says why (never a silent pass — a check that cannot
# run is not a check that passed). Nothing is ever rewritten: a foreign file is named to its owner.
holistic_edge_root_claims() {  # [<conf-dir>] → 0 clean, 1 refused (reasons on stdout), 2 cannot judge
    local dir="${1:-$HOLISTIC_EDGE_CONF_DIR}" f tmp json files=() found=0
    [[ -d "$dir" ]] || return 0
    # A directory this reader cannot list is not an empty one. Reporting it clean is how a check
    # comes back green for the one host where it could not look — say so instead.
    [[ -r "$dir" && -x "$dir" ]] || { echo "the route directory $dir cannot be read by this user — the per-service routes cannot be judged" >&2; return 2; }
    files=("$dir"/*.caddy)
    [[ -e "${files[0]}" ]] || return 0
    command -v caddy   >/dev/null 2>&1 || { echo "caddy is not installed — the per-service routes cannot be judged" >&2; return 2; }
    command -v python3 >/dev/null 2>&1 || { echo "python3 is not installed — the per-service routes cannot be judged" >&2; return 2; }
    tmp="$(mktemp -d)" || { echo "no temporary directory to judge the per-service routes in" >&2; return 2; }
    for f in "${files[@]}"; do
        # Each file is judged ALONE, inside the same kind of site block the edge imports it into, so
        # the report names the file that must be fixed instead of the directory it lies in. The
        # address is a placeholder: nothing is served, the configuration is only adapted to routes.
        printf 'http://127.0.0.1:1 {\n\timport %s\n}\n' "$f" > "$tmp/probe.caddy"
        if ! json="$(HOME="$tmp" XDG_DATA_HOME="$tmp" XDG_CONFIG_HOME="$tmp" \
                     caddy adapt --adapter caddyfile --config "$tmp/probe.caddy" 2>"$tmp/err")"; then
            printf '%s: not valid Caddy configuration (%s) — this host cannot load an edge that imports it\n' \
                "$f" "$(tr '\n\t' '  ' < "$tmp/err" | cut -c1-200)"
            found=1
            continue
        fi
        if ! printf '%s' "$json" | python3 -c "$HOLISTIC_ROUTE_JUDGE_PY"; then
            printf '%s: serves without a path of its own — it would answer at the instance root, which belongs to the %s dashboard\n' \
                "$f" "$HOLISTIC_ROOT_APP"
            found=1
        fi
    done
    rm -rf "$tmp"
    return "$found"
}

# ── THE HOST EDGE ────────────────────────────────────────────────────────────────────────────────
# The edge is GENERATED from the declarations above rather than kept as a second file, so the serve
# root the face is copied into and the serve root the edge reads cannot drift into two descriptions
# of one host. It comes in two parts: the site BODY, which is everything this instance answers and is
# identical on every address the host listens on, and the ADDRESSES, which are the host's own. The
# body is a separate function because it is the part that can be proven against a real webserver on
# any spare port — the addresses below need root and the host's certificates, and a check that cannot
# run is a check nobody runs.

# holistic_edge_app_snippet_text — the `(holistic_app)` snippet: the whole body of the instance's
# site, imported by every address the host answers on.
holistic_edge_app_snippet_text() {
    local root_www
    root_www="$(holistic_root_app_www)"
    cat <<SNIPPET
(holistic_app) {
	# Per-service routes contributed by other holistic services (e.g. hostek drops a
	# \`handle /api/services/<id>/* { reverse_proxy 127.0.0.1:<port> }\` block here).
	# Caddy routes \`handle\` blocks by matcher specificity (most-specific path wins), so
	# /api/services/<id>/* takes precedence over the generic /api/* below regardless of
	# import order. A missing/empty drop-in directory matches nothing. A drop-in may not claim
	# the instance root: \`holistic setup dashboard\` refuses to write this edge while one does.
	import ${HOLISTIC_EDGE_CONF_DIR}/*.caddy

	handle /api/* {
		reverse_proxy 127.0.0.1:8770
	}

	# THE INSTANCE ROOT IS THE ROOT APPLICATION'S, and both of its states are stated out loud:
	#   * the ${HOLISTIC_ROOT_APP} dashboard's face is on this host → it is served, deep links included;
	#   * it is not → the answer SAYS so, with 503. Serving something else in its place would
	#     look like success and hide a delivery that never arrived — the state measured on
	#     production on 2026-08-09, where the instance root showed another service entirely.
	@root_app_installed file {
		root ${root_www}
		try_files /index.html
	}
	handle @root_app_installed {
		root * ${root_www}
		try_files {path} /index.html
		file_server
	}
	handle {
		respond "This Holistic instance has no root application: the ${HOLISTIC_ROOT_APP} dashboard is not installed at ${root_www} on this host, so there is nothing to serve at the instance root. No other service's interface is served in its place." 503
	}
}
SNIPPET
}

# holistic_edge_caddyfile_text — the whole edge of a hand-installed holistic host: the site body
# above, answered on this host's addresses.
holistic_edge_caddyfile_text() {
    cat <<EDGE
# Holistic — this host's edge. WRITTEN BY \`holistic setup dashboard\` from the one declaration in
# services/dashboard/lib/holistic-serve.sh; do not edit by hand, the next setup overwrites it.
#
# LAN:    https://holistic.local  (\`tls internal\`; trust Caddy's local CA once per client,
#         or swap in certs:  tls /etc/holistic/cert.pem /etc/holistic/key.pem)
# Public: via the routing layer (sxgate) → the loopback listener below. The routing layer terminates
#         public TLS, so that hop is plain HTTP on 127.0.0.1 only.

$(holistic_edge_app_snippet_text)

holistic.local {
	import holistic_app
	tls internal
}

# Tunnel origin: loopback-only HTTP, reachable only by the routing layer (sxgate routes the
# instance's public name → http://localhost:21487). Not exposed on the LAN.
#
# In Caddy the host part of a site address is a *matcher*, not a bind — \`127.0.0.1:21487\` replies
# only to a literal \`Host: 127.0.0.1:21487\` and hands every other host (the tunnel's forwarded
# hostname, or a browser opening \`localhost\`) an empty 200. So match any host with \`:21487\`, and
# use \`bind\` to actually keep the listener loopback-only.
http://:21487 {
	bind 127.0.0.1 ::1
	import holistic_app
}
EDGE
}
