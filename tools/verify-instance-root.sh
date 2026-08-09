#!/usr/bin/env bash
# verify-instance-root.sh — PROVE what a host answers at the instance root, against a real webserver.
#
# The instance root is the one thing a user meets before anything else, and it was wrong on every
# host at once (2026-08-09): production answered with a different service's login screen, the
# workbench answered with nothing, and neither state was reported by anything. What follows is the
# measurement that would have caught it, runnable by anyone on any machine that has caddy:
#
#   1. WITHOUT the root application's face, the root answers 503 and SAYS the dashboard is missing —
#      not 404, not silence, and above all not another service's files.
#   2. Deep links (a reloaded /settings) answer the same way, so the deficiency cannot hide behind
#      the one path somebody happens to test.
#   3. WITH the face installed at the declared serve root, the root answers 200 with that dashboard,
#      deep links included, and its assets are served.
#   4. A per-service route file that would answer at the root is refused BY NAME, while the ordinary
#      path-scoped route of a service is accepted — a guard that refuses the innocent is as unusable
#      as one that lets the guilty through, so both directions are measured.
#
# It builds a fixture host under a temporary directory and runs the REAL edge body on a spare port —
# the same text `holistic setup dashboard` writes — so nothing here is a re-description of the edge.
# The host itself is left alone: no file outside the temporary directory is written, no service is
# touched, no port of the running instance is taken, and the fixture webserver keeps its own admin
# socket off. The one request that leaves the fixture is a read of this host's own API through the
# edge under test (`/api/instance`), which is how the check knows the API route still wins over the
# instance root; on a host where nothing answers there, it measures the same thing through the 502.
#
# Usage: tools/verify-instance-root.sh          (root not needed, and it works either way;
#                                                exit 0 = every check passed)

set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
CADDY_PID=""
FIXTURE=""
FAILED=0

# Everything this check needs is named BEFORE the fixture exists, so a missing tool leaves nothing
# behind and says which tool it was.
for tool in caddy curl python3; do
    command -v "$tool" >/dev/null || {
        echo "verify-instance-root: $tool is not installed — this check measures a real webserver on a real host, it does not simulate one" >&2
        exit 4
    }
done

cleanup() {
    if [[ -n "$CADDY_PID" ]]; then
        kill "$CADDY_PID" 2>/dev/null || true
        # Bounded: the fixture sets a one-second grace period, but a webserver that refuses to go is
        # not worth hanging a check on.
        for _ in $(seq 1 30); do kill -0 "$CADDY_PID" 2>/dev/null || break; sleep 0.2; done
        kill -9 "$CADDY_PID" 2>/dev/null || true
        wait "$CADDY_PID" 2>/dev/null || true
    fi
    [[ -n "$FIXTURE" ]] && rm -rf "$FIXTURE"
}
trap cleanup EXIT

FIXTURE="$(mktemp -d)"
# The fixture host: the serve convention and the drop-in directory point into the temporary tree, so
# the edge under test is the real one and only its ground is borrowed. The temporary directory is
# made traversable because the readability proof below asks whether an UNPRIVILEGED reader reaches
# the start page — under root, `mktemp -d` alone would answer no for the fixture's sake, not the
# dashboard's.
chmod 0755 "$FIXTURE"
export HOLISTIC_SERVICE_ROOT="$FIXTURE/opt"
export HOLISTIC_EDGE_CONF_DIR="$FIXTURE/conf.d"
export XDG_DATA_HOME="$FIXTURE/caddy-data" XDG_CONFIG_HOME="$FIXTURE/caddy-config"
mkdir -p "$HOLISTIC_SERVICE_ROOT" "$HOLISTIC_EDGE_CONF_DIR" "$XDG_DATA_HOME" "$XDG_CONFIG_HOME"
chmod 0755 "$HOLISTIC_SERVICE_ROOT"

# shellcheck source=../services/dashboard/lib/holistic-serve.sh
source "$REPO_ROOT/services/dashboard/lib/holistic-serve.sh"

WWW="$(holistic_root_app_www)"
PORT="$(python3 -c 'import socket;s=socket.socket();s.bind(("127.0.0.1",0));print(s.getsockname()[1]);s.close()')"

check() {  # <name> <expected> <actual>
    if [[ "$2" == "$3" ]]; then
        printf '  ok    %s\n' "$1"
    else
        printf '  FAIL  %s\n        expected: %s\n        actual:   %s\n' "$1" "$2" "$3"
        FAILED=1
    fi
}
contains() {  # <name> <needle> <haystack>
    if [[ "$3" == *"$2"* ]]; then
        printf '  ok    %s\n' "$1"
    else
        printf '  FAIL  %s\n        expected to contain: %s\n        actual: %s\n' "$1" "$2" "${3:0:200}"
        FAILED=1
    fi
}
lacks() {  # <name> <needle> <haystack>
    if [[ "$3" != *"$2"* ]]; then
        printf '  ok    %s\n' "$1"
    else
        printf '  FAIL  %s\n        expected NOT to contain: %s\n        actual: %s\n' "$1" "$2" "${3:0:200}"
        FAILED=1
    fi
}
code() { curl -s -o /dev/null -w '%{http_code}' "http://127.0.0.1:$PORT$1"; }
body() { curl -s "http://127.0.0.1:$PORT$1"; }

# The edge body under test, on a spare port. The site ADDRESSES of a real host (its LAN name with a
# certificate, its tunnel port) need root and would collide with the running instance; the body —
# everything the instance answers — is what these checks are about, and it is byte-for-byte the text
# the install writes.
{ printf '{\n\tadmin off\n\tgrace_period 1s\n}\n'   # no admin socket of the running instance, and a
                                                  # shutdown that ends
  holistic_edge_app_snippet_text
  printf 'http://127.0.0.1:%s {\n\timport holistic_app\n}\n' "$PORT"
} > "$FIXTURE/edge.caddy"
caddy validate --adapter caddyfile --config "$FIXTURE/edge.caddy" >/dev/null 2>&1 \
    || { echo "verify-instance-root: the generated edge is not valid Caddy configuration:" >&2
         caddy validate --adapter caddyfile --config "$FIXTURE/edge.caddy" 2>&1 | tail -20 >&2; exit 1; }
caddy run --adapter caddyfile --config "$FIXTURE/edge.caddy" >"$FIXTURE/caddy.log" 2>&1 &
CADDY_PID=$!
# THE WEBSERVER MUST BE UP BEFORE ANYTHING IS MEASURED. Without this, every request answers `000`
# and the checks below report a wrong edge where the truth is that nothing was ever asked — and one
# of them (an answer that must NOT contain something) would even pass on that emptiness.
up=0
for _ in $(seq 1 50); do
    if curl -s -o /dev/null "http://127.0.0.1:$PORT/"; then up=1; break; fi
    sleep 0.2
done
[[ "$up" == 1 ]] || {
    echo "verify-instance-root: the fixture webserver never came up on 127.0.0.1:$PORT — nothing was measured:" >&2
    tail -20 "$FIXTURE/caddy.log" >&2
    exit 1
}

echo "the root application is NOT installed on this host:"
check    "the instance root answers 503, not 404 and not a page"        "503" "$(code /)"
contains "the answer names the missing root application"               "$HOLISTIC_ROOT_APP dashboard is not installed" "$(body /)"
contains "the answer states that no other service stands in for it"    "No other service's interface is served in its place" "$(body /)"
check    "a deep link answers the same way"                            "503" "$(code /settings/users)"
# The API keeps its own route: whatever this host's backend answers (or 502 when nothing listens),
# the missing face never swallows /api/*, so a service reachable through this edge stays reachable.
# The status code carries the proof — 503 is the instance-root block, anything else is the API route
# — because an empty body would also "not contain" the root-application message and prove nothing.
api_code="$(code /api/instance)"
if [[ "$api_code" != "503" && "$api_code" != "000" ]]; then
    printf '  ok    the API prefix keeps its own route (answered %s, not the instance root)\n' "$api_code"
else
    printf '  FAIL  the API prefix was answered by the instance-root block (%s)\n' "$api_code"; FAILED=1
fi

# Now the face arrives, exactly as a delivery or `holistic setup dashboard` puts it there.
mkdir -p "$WWW/assets"
printf '<!doctype html><title>Holistic</title><div id="root">holistic-dashboard-fixture</div>\n' > "$WWW/index.html"
printf 'console.log("holistic-asset-fixture");\n' > "$WWW/assets/app.js"
chmod -R go-rwx "$WWW"   # a build's private tree: the proof below must reject it before it is fixed
echo
# THE READABILITY PROOF IS THE INSTALL'S, NOT THE EDGE'S. A webserver asked for a page it cannot read
# answers 404 over a page that is present — there is no configuration that tells those two apart, so
# the state is caught where it arises: the install refuses to finish, and the status line says so.
# This is that proof, run on the same tree, first as a build leaves it and then as the install
# leaves it.
echo "a face that is present but not readable by the webserver's role:"
if holistic_serve_root_check "$WWW" >/dev/null 2>&1; then
    printf '  FAIL  a serve root no unprivileged reader can read is reported as servable\n'; FAILED=1
else
    printf '  ok    a serve root no unprivileged reader can read is refused, with the reason\n'
fi
holistic_serve_root_readable "$WWW"
if holistic_serve_root_check "$WWW" >/dev/null 2>&1; then
    printf '  ok    after the public role is applied, the same tree proves readable\n'
else
    printf '  FAIL  the serve root is still not readable after holistic_serve_root_readable: %s\n' \
        "$(holistic_serve_root_check "$WWW" 2>&1 || true)"; FAILED=1
fi
# A parent nobody can enter makes a perfectly readable serve root unreachable, and the reason must
# name the parent — this is the shape that wedges an install with an error pointing at the wrong end.
chmod go-x "$(dirname -- "$WWW")"
if reason="$(holistic_serve_root_check "$WWW" 2>&1)"; then
    printf '  FAIL  an unreachable parent directory is reported as servable\n'; FAILED=1
elif [[ "$reason" == *"$(dirname -- "$WWW")"* ]]; then
    printf '  ok    an unreachable parent directory is refused, and the answer names that directory\n'
else
    printf '  FAIL  an unreachable parent is refused, but the reason names something else: %s\n' "$reason"; FAILED=1
fi
holistic_serve_root_readable "$WWW"   # the install repairs its own territory, and only its own
holistic_serve_root_check "$WWW" >/dev/null 2>&1 \
    && printf '  ok    the install repairs the parent inside its own territory\n' \
    || { printf '  FAIL  the parent was not repaired: %s\n' "$(holistic_serve_root_check "$WWW" 2>&1 || true)"; FAILED=1; }

echo
echo "the root application IS installed on this host:"
check    "the instance root answers 200"                               "200" "$(code /)"
contains "the instance root serves the holistic dashboard"             "holistic-dashboard-fixture" "$(body /)"
check    "a deep link answers 200 (reload keeps the user in place)"    "200" "$(code /settings/users)"
contains "a deep link serves the dashboard, not a 404 page"            "holistic-dashboard-fixture" "$(body /settings/users)"
check    "the dashboard's assets are served"                           "200" "$(code /assets/app.js)"

echo
# THE ROUTE FILES OF THE OTHER SERVICES, judged in both directions. The shapes that reach the root
# look nothing alike — a block with no matcher, a block whose matcher is everything, a named matcher
# that matches everything, a bare redirect — and the shapes that merely LOOK dangerous are ordinary:
# a fallback nested inside a path-scoped block, a wrapper that only groups other routes. Both lists
# are measured, because a guard that refuses the innocent stops a dashboard from being installed just
# as surely as one that lets the guilty through lets a service take the instance root.
echo "the per-service route files of the other services:"
judge_case() {  # <verdict: refused|accepted> <name> <caddyfile text>
    local want="$1" name="$2" text="$3" got
    printf '%s\n' "$text" > "$HOLISTIC_EDGE_CONF_DIR/case.caddy"
    if holistic_edge_root_claims >/dev/null 2>&1; then got="accepted"; else got="refused"; fi
    rm -f "$HOLISTIC_EDGE_CONF_DIR/case.caddy"
    if [[ "$got" == "$want" ]]; then
        printf '  ok    %-42s %s\n' "$name" "$got"
    else
        printf '  FAIL  %-42s %s (expected %s)\n' "$name" "$got" "$want"; FAILED=1
    fi
}
judge_case accepted "a route under its own path"            'handle /api/services/example/* {
	reverse_proxy 127.0.0.1:9999
}'
judge_case accepted "a fallback nested inside its own path" 'handle /api/services/example/* {
	handle /api/services/example/ui/* {
		respond "ui" 200
	}
	handle {
		reverse_proxy 127.0.0.1:9999
	}
}'
judge_case accepted "a wrapper that only groups routes"     'route {
	handle /api/services/example/* {
		reverse_proxy 127.0.0.1:9999
	}
}'
judge_case accepted "a path-scoped responder"               'respond /api/services/example/health "ok" 200'
judge_case refused  "a block with no matcher at all"        'handle {
	root * /opt/example/www
	file_server
}'
judge_case refused  "a block whose matcher is everything"   'handle /* {
	respond "another service" 200
}'
judge_case refused  "a named matcher that matches all"      '@all path /*
handle @all {
	respond "another service" 200
}'
judge_case refused  "a bare redirect at the root"           'redir / /example/ 302'
judge_case refused  "a responder with no path of its own"   'respond "another service" 200'
judge_case refused  "a file that Caddy cannot even read"    'this_is_not_a_directive foo'

echo
if [[ "$FAILED" == 0 ]]; then
    echo "verify-instance-root: every check passed (measured against caddy $(caddy version | head -n1))"
else
    echo "verify-instance-root: FAILED — see the checks above" >&2
fi
exit "$FAILED"
