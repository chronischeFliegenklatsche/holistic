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
#   4. A per-service route file that would answer at the root is refused by name.
#
# It builds a fixture host under a temporary directory and runs the REAL edge body on a spare port —
# the same text `holistic setup dashboard` writes — so nothing here is a re-description of the edge.
# Nothing on the host is touched: no ports of the running instance, no /etc, no service.
#
# Usage: tools/verify-instance-root.sh          (no root needed; exit 0 = every check passed)

set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
FIXTURE="$(mktemp -d)"
CADDY_PID=""
FAILED=0

command -v caddy >/dev/null || { echo "verify-instance-root: caddy is not installed — this check measures a real webserver, it does not simulate one" >&2; exit 4; }
command -v curl  >/dev/null || { echo "verify-instance-root: curl is not installed" >&2; exit 4; }

cleanup() {
    [[ -n "$CADDY_PID" ]] && kill "$CADDY_PID" 2>/dev/null || true
    [[ -n "$CADDY_PID" ]] && wait "$CADDY_PID" 2>/dev/null || true
    rm -rf "$FIXTURE"
}
trap cleanup EXIT

# The fixture host: the serve convention and the drop-in directory point into the temporary tree, so
# the edge under test is the real one and only its ground is borrowed.
export HOLISTIC_SERVICE_ROOT="$FIXTURE/opt"
export HOLISTIC_EDGE_CONF_DIR="$FIXTURE/conf.d"
export XDG_DATA_HOME="$FIXTURE/caddy-data" XDG_CONFIG_HOME="$FIXTURE/caddy-config"
mkdir -p "$HOLISTIC_EDGE_CONF_DIR" "$XDG_DATA_HOME" "$XDG_CONFIG_HOME"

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
{ printf '{\n\tadmin off\n}\n'   # the fixture must not claim the running instance's admin socket
  holistic_edge_app_snippet_text
  printf 'http://127.0.0.1:%s {\n\timport holistic_app\n}\n' "$PORT"
} > "$FIXTURE/edge.caddy"
caddy validate --adapter caddyfile --config "$FIXTURE/edge.caddy" >/dev/null 2>&1 \
    || { echo "verify-instance-root: the generated edge is not valid Caddy configuration:" >&2
         caddy validate --adapter caddyfile --config "$FIXTURE/edge.caddy" 2>&1 | tail -20 >&2; exit 1; }
caddy run --adapter caddyfile --config "$FIXTURE/edge.caddy" >"$FIXTURE/caddy.log" 2>&1 &
CADDY_PID=$!
for _ in $(seq 1 50); do
    curl -s -o /dev/null "http://127.0.0.1:$PORT/" && break
    sleep 0.2
done

echo "the root application is NOT installed on this host:"
check    "the instance root answers 503, not 404 and not a page"        "503" "$(code /)"
contains "the answer names the missing root application"               "$HOLISTIC_ROOT_APP dashboard is not installed" "$(body /)"
contains "the answer states that no other service stands in for it"    "No other service's interface is served in its place" "$(body /)"
check    "a deep link answers the same way"                            "503" "$(code /settings/users)"
# The API keeps its own route: whatever the backend answers (or 502 when it is not running), the
# missing face never swallows /api/*, so a service reachable through this edge stays reachable.
lacks    "the API prefix is not answered by the instance-root block"   "has no root application" "$(body /api/instance)"

# Now the face arrives, exactly as a delivery or `holistic setup dashboard` puts it there.
mkdir -p "$WWW/assets"
printf '<!doctype html><title>Holistic</title><div id="root">holistic-dashboard-fixture</div>\n' > "$WWW/index.html"
printf 'console.log("holistic-asset-fixture");\n' > "$WWW/assets/app.js"
chmod -R go-rwx "$WWW"   # a build's private tree: the proof below must reject it before it is fixed
echo
echo "a face is present but unreadable by the webserver:"
if holistic_serve_root_check "$WWW" >/dev/null 2>&1; then
    printf '  FAIL  an unreadable serve root is reported as servable\n'; FAILED=1
else
    printf '  ok    an unreadable serve root is named, not passed over\n'
fi
holistic_serve_root_readable "$WWW"
if holistic_serve_root_check "$WWW" >/dev/null 2>&1; then
    printf '  ok    after the public role is applied, the serve root proves readable\n'
else
    printf '  FAIL  the serve root is still not readable after holistic_serve_root_readable\n'; FAILED=1
fi

echo
echo "the root application IS installed on this host:"
check    "the instance root answers 200"                               "200" "$(code /)"
contains "the instance root serves the holistic dashboard"             "holistic-dashboard-fixture" "$(body /)"
check    "a deep link answers 200 (reload keeps the user in place)"    "200" "$(code /settings/users)"
contains "a deep link serves the dashboard, not a 404 page"            "holistic-dashboard-fixture" "$(body /settings/users)"
check    "the dashboard's assets are served"                           "200" "$(code /assets/app.js)"

echo
echo "a per-service route that would answer at the instance root:"
printf 'handle /api/services/example/* {\n\treverse_proxy 127.0.0.1:9999\n}\n' > "$HOLISTIC_EDGE_CONF_DIR/example.caddy"
if holistic_edge_root_claims >/dev/null; then
    printf '  ok    a route under its own path is accepted\n'
else
    printf '  FAIL  a path-scoped route is wrongly reported as claiming the root\n'; FAILED=1
fi
printf 'handle {\n\troot * /opt/example/www\n\tfile_server\n}\n' > "$HOLISTIC_EDGE_CONF_DIR/greedy.caddy"
if holistic_edge_root_claims >/dev/null; then
    printf '  FAIL  a route claiming the instance root is accepted\n'; FAILED=1
else
    printf '  ok    a route claiming the instance root is named and refused\n'
fi

echo
if [[ "$FAILED" == 0 ]]; then
    echo "verify-instance-root: every check passed (measured against caddy $(caddy version | head -n1))"
else
    echo "verify-instance-root: FAILED — see the checks above" >&2
fi
exit "$FAILED"
