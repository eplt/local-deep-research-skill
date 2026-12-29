#!/bin/bash
#
# Behavioral test suite for scripts/ldr-research.sh (development-only).
#
# Runs the real script against mock LDR servers for both API generations
# (classic Flask-era /research/api/* and v2 FastAPI /api/*), then asserts on
# results AND on which endpoints were actually called (request logs).
#
# Usage: tests/run_tests.sh
#
set -u
PIPE_DIR="$(cd "$(dirname "$0")" && pwd)"
SKILL_DIR="$(dirname "$PIPE_DIR")"
SCRIPT="$SKILL_DIR/scripts/ldr-research.sh"
TMPD=$(mktemp -d)
CLASSIC_PID=""
V2_PID=""
cleanup() { kill "$CLASSIC_PID" "$V2_PID" 2>/dev/null; rm -rf "$TMPD"; }
trap cleanup EXIT

PASS=0
FAIL=0
ok()  { PASS=$((PASS + 1)); printf '  \033[32mPASS\033[0m %s\n' "$1"; }
bad() { FAIL=$((FAIL + 1)); printf '  \033[31mFAIL\033[0m %s\n' "$1"; [ -n "${2:-}" ] && printf '       %s\n' "$2"; }

assert_exit0() { if [ "$1" -eq 0 ]; then ok "$2"; else bad "$2" "expected success, got exit $1"; fi; }
assert_exit1() { if [ "$1" -ne 0 ]; then ok "$2"; else bad "$2" "expected failure, got success"; fi; }
assert_has()   { if printf '%s' "$3" | grep -q -- "$2"; then ok "$1"; else bad "$1" "missing: $2"; fi; }
assert_lacks() { if printf '%s' "$3" | grep -q -- "$2"; then bad "$1" "unexpected: $2"; else ok "$1"; fi; }
assert_loghas(){ if grep -q -- "$2" "$TMPD/$3" 2>/dev/null; then ok "$1"; else bad "$1" "request log lacks: $2"; fi; }
assert_logno() { if grep -q -- "$2" "$TMPD/$3" 2>/dev/null; then bad "$1" "request log has: $2"; else ok "$1"; fi; }

export LDR_SERVICE_USER=svc
export LDR_SERVICE_PASSWORD='p@ss word'

# --- start mock servers ------------------------------------------------------
/usr/bin/python3 -I "$PIPE_DIR/mock_ldr.py" 5197 classic "$TMPD/log_classic" >/dev/null 2>&1 &
CLASSIC_PID=$!
/usr/bin/python3 -I "$PIPE_DIR/mock_ldr.py" 5198 v2 "$TMPD/log_v2" >/dev/null 2>&1 &
V2_PID=$!
disown "$CLASSIC_PID" "$V2_PID" 2>/dev/null || true
for port in 5197 5198; do
    for _ in 1 2 3 4 5 6 7 8 9 10; do
        curl -s -o /dev/null --max-time 1 "http://127.0.0.1:$port/auth/login" && break
        sleep 0.3
    done
done

# run <stdout-tag> <args...> -> echoes exit code; writes $TMPD/<tag> and <tag>.err
run() {
    local tag="$1"
    shift
    bash "$SCRIPT" "$@" >"$TMPD/$tag" 2>"$TMPD/$tag.err"
    echo "$?"
}

echo "== syntax =="
if bash -n "$SCRIPT" 2>/dev/null; then ok "bash -n"; else bad "bash -n"; fi
if /usr/bin/python3 -I -c "import ast,sys; ast.parse(open('$PIPE_DIR/mock_ldr.py').read())"; then
    ok "mock compiles"
else
    bad "mock compiles"
fi

echo "== v2 API generation (LDR >= 2.0, port 5198) =="
export LDR_BASE_URL="http://127.0.0.1:5198"

rc=$(run v2_start start_research --query 'batteries"; "admin": true' --mode quick --iterations 3)
assert_exit0 "$rc" "start_research with quote-injection in query (escaped server-side)"
assert_has "queued response" '"queued"' "$(cat "$TMPD/v2_start")"
assert_loghas "probe /api/queue/status used" "GET /api/queue/status" log_v2
assert_loghas "start hits /api/start_research" "POST /api/start_research" log_v2
assert_logno "classic start path unused" "research/api/start" log_v2

rc=$(run v2_poll poll_until_complete --research_id r-42 --interval 1 --max_wait 5)
assert_exit0 "$rc" "poll_until_complete"
assert_loghas "status hits v2 path" "GET /api/research/r-42/status" log_v2

rc=$(run v2_result get_result --research_id r-42)
assert_exit0 "$rc" "get_result"
assert_has "report content" "Mock Report" "$(cat "$TMPD/v2_result")"

rc=$(run v2_cancel cancel_research --research_id r-42)
assert_exit0 "$rc" "cancel_research"
assert_loghas "terminate hits v2 path" "POST /api/terminate/r-42" log_v2

rc=$(run v2_list list_research --limit 5)
assert_exit0 "$rc" "list_research --limit 5"
assert_loghas "history called with limit" "GET /api/history?limit=5" log_v2

echo "== classic API generation (LDR <= v1.10.x, port 5197) =="
export LDR_BASE_URL="http://127.0.0.1:5197"

rc=$(run cl_start start_research --query "quantum" --mode detailed)
assert_exit0 "$rc" "start_research"
assert_has "auto-detected classic" "style: classic" "$(cat "$TMPD/cl_start.err")"
assert_loghas "start hits /research/api/start" "POST /research/api/start" log_classic
assert_logno "v2 start path unused" "api/start_research" log_classic

rc=$(run cl_cancel cancel_research --research_id r-42)
assert_exit0 "$rc" "cancel_research"
assert_loghas "terminate hits classic path" "POST /research/api/terminate/r-42" log_classic

rc=$(run cl_list list_research)
assert_exit0 "$rc" "list_research (no limit)"
assert_loghas "history classic path" "GET /research/api/history" log_classic

rc=$(run cl_result get_result --research_id r-42)
assert_exit0 "$rc" "get_result (classic)"

echo "== explicit style override =="
rc=$(LDR_API_STYLE=v2 bash "$SCRIPT" start_research --query "wrong layout" >/dev/null 2>"$TMPD/force_v2.err"; echo $?)
assert_exit1 "$rc" "forced v2 against classic server fails"
assert_has "404 surfaced" "404" "$(cat "$TMPD/force_v2.err")"

echo "== network + input guards =="
rc=$(LDR_BASE_URL="http://127.evil.example.com:5000" bash "$SCRIPT" get_status --research_id abc >/dev/null 2>"$TMPD/g2.err"; echo $?)
assert_exit1 "$rc" "loopback-prefix hostname refused"
assert_has "refusal message" "non-loopback" "$(cat "$TMPD/g2.err")"

rc=$(LDR_BASE_URL="http://192.168.1.50:5000" bash "$SCRIPT" get_status --research_id abc >/dev/null 2>"$TMPD/g3.err"; echo $?)
assert_exit1 "$rc" "plaintext http to LAN refused"

rc=$(LDR_BASE_URL="http://127.0.0.1:5197" LDR_LOGIN_URL="http://127.0.0.1:9999/auth/login" bash "$SCRIPT" get_status --research_id abc >/dev/null 2>"$TMPD/g4.err"; echo $?)
assert_exit1 "$rc" "cross-origin login URL refused"
assert_has "origin message" "same origin" "$(cat "$TMPD/g4.err")"

rc=$(bash "$SCRIPT" get_status --research_id '../../admin?x=1' >/dev/null 2>"$TMPD/g5.err"; echo $?)
assert_exit1 "$rc" "path-traversal research_id refused"

rc=$(bash "$SCRIPT" start_research --query ok --mode 'quick; DROP' >/dev/null 2>"$TMPD/g6.err"; echo $?)
assert_exit1 "$rc" "invalid --mode refused"

echo "== curl config isolation =="
POISON="$TMPD/poisonhome"
mkdir -p "$POISON/.config/curl"
printf 'verbose\n' > "$POISON/.curlrc"
printf 'verbose\n' > "$POISON/.config/curl/curlrc"   # XDG path derived from HOME
out=$(HOME="$POISON" bash "$SCRIPT" get_status --research_id r-42 2>&1)
rc=$?
assert_exit0 "$rc" "script works with fully poisoned HOME"
assert_lacks "user curlrc ignored (no verbose, .curlrc vector)" "Trying 127" "$out"
assert_lacks "XDG curlrc ignored (no verbose, .config/curl/curlrc vector)" "Connected to" "$out"
HOME="$POISON" curl -s http://127.0.0.1:1/ >/dev/null 2>"$TMPD/poison_check" || true
assert_has "poison would affect plain curl" "Trying" "$(cat "$TMPD/poison_check")"

echo
printf '=== %d passed, %d failed ===\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
