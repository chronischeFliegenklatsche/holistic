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

# Where services are installed on a host (/opt/<repo>/venv, /opt/<repo>/www). The environment
# override is a TEST SEAM only — it lets a check build a whole fixture host under a temporary root
# without a second copy of the serve convention. `sudo` resets the environment for the real install,
# so nothing on a live host can be pointed elsewhere by an exported variable.
HOLISTIC_SERVICE_ROOT="${HOLISTIC_SERVICE_ROOT:-/opt}"

# The directory the other services drop their own routes into, imported by the edge below and judged
# before it is written. One name, three readers (the edge, the judge, the installer). The override is
# the same test seam as above.
HOLISTIC_EDGE_CONF_DIR="${HOLISTIC_EDGE_CONF_DIR:-/etc/caddy/conf.d}"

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
holistic_serve_root_readable() {  # <serve-root>
    chmod -R a+rX "$1"
}

# holistic_serve_root_check <serve-root> — PROVE the edge can read the start page. A face the
# webserver cannot read is a 404 over a page that is present, which is not a delivered face either;
# an install that copied files and stopped there has proven nothing. Running as root we DROP to
# `nobody` — the nologin account every host has — and read index.html: if `nobody` can read it, the
# edge can too, whatever account it runs under. Unprivileged (the status path, and the fixture check)
# we prove the same role property on the mode bits. The named reason goes to stderr and the function
# RETURNS non-zero — it never exits — so each caller decides what to report first.
holistic_serve_root_check() {  # <serve-root> → 0 if the edge can read the start page, else 1
    local root="$1" index="$1/index.html" mode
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
        echo "the start page $index is NOT readable by an unprivileged reader ('nobody') — the webserver would answer 404 over a present page; the serve root's permissions do not match its public role" >&2
        return 1
    fi
    mode="$(stat -c %a "$index" 2>/dev/null || echo 0)"
    [[ "$(( 8#${mode:-0} & 4 ))" == 4 ]] && return 0
    echo "the start page $index lacks other-read (mode $mode) — the webserver could not read it (404 over a present page)" >&2
    return 1
}

# ── NO OTHER SERVICE ANSWERS AT THE INSTANCE ROOT ────────────────────────────────────────────────
# Per-service route files (conf.d drop-ins) are imported INSIDE this host's one site block, so a
# drop-in that serves without a path matcher answers before the edge's own root block and hands a
# browser another service's interface at the instance root. That is precisely the state measured on
# production. A route file therefore serves only UNDER ITS OWN PATH; the two shapes that break that
# rule are a block with no matcher (`handle {` / `route {`) and a top-level file server or responder.
#
# holistic_edge_root_claims [<conf-dir>] — print every offending file with its line, return 1 if any,
# 0 when the directory is clean or absent. Nothing is rewritten here: a foreign file is named to its
# owner, never silently edited.
holistic_edge_root_claims() {  # [<conf-dir>] → 0 clean, 1 with the claims on stdout
    local dir="${1:-$HOLISTIC_EDGE_CONF_DIR}" hits
    [[ -d "$dir" ]] || return 0
    # -H: name the FILE even when the directory holds exactly one — the point of the report is whose
    # route file it is, and a lone "handle {" tells its owner nothing.
    hits="$(grep -HnE '^[[:space:]]*(handle|route)[[:space:]]*\{|^(root|file_server|respond)([[:space:]]|$)' \
        "$dir"/*.caddy 2>/dev/null || true)"
    [[ -n "$hits" ]] || return 0
    printf '%s\n' "$hits"
    return 1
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
