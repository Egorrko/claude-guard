#!/usr/bin/env sh
# shellcheck disable=SC2015,SC2016  # ok()/bad() always return 0; single quotes are deliberate
# Integration tests. Runs in a throwaway HOME with a fake claude and fake curl.
set -u

REPO=$(cd "$(dirname "$0")/.." && pwd -P)
SANDBOX=$(mktemp -d)
export HOME="$SANDBOX/home"
export CLAUDE_GUARD_HOME="$HOME/.claude-guard"
export XDG_CACHE_HOME="$HOME/.cache"
FAKEBIN="$SANDBOX/fakebin"
mkdir -p "$HOME" "$FAKEBIN"

PASS=0
FAIL=0

ok()   { PASS=$((PASS+1)); printf '  ok   %s\n' "$1"; }
bad()  { FAIL=$((FAIL+1)); printf '  FAIL %s\n' "$1"; }
check() { # check <name> <expected substring> <actual>
    case "$3" in
        *"$2"*) ok "$1" ;;
        *)      bad "$1"; printf '       expected to contain: %s\n       got: %s\n' "$2" "$3" ;;
    esac
}

# fake claude
cat > "$FAKEBIN/claude" <<'EOF'
#!/bin/sh
echo "REAL_CLAUDE args=[$*]"
EOF

# fake curl driven by FAKE_CC; file:// URLs are served from disk (tarball fetch)
cat > "$FAKEBIN/curl" <<'EOF'
#!/bin/sh
for a in "$@"; do
    case "$a" in file://*) exec cat "${a#file://}" ;; esac
done
[ "${FAKE_NET:-up}" = "down" ] && exit 7
# last arg is the URL; FAKE_HANG / FAKE_FAIL are case patterns over it
url=""; maxt=5; prev=""
for a in "$@"; do
    [ "$prev" = "--max-time" ] && maxt="$a"
    prev="$a"; url="$a"
done
# shellcheck disable=SC2254
case "$url" in ${FAKE_HANG:-//none//}) sleep "$maxt"; exit 28 ;; esac
# shellcheck disable=SC2254
case "$url" in ${FAKE_FAIL:-//none//}) exit 22 ;; esac
cat <<X
country_code: ${FAKE_CC:-NL}
ip: 203.0.113.7
ua: curl/8.5.0
X
EOF
chmod +x "$FAKEBIN/claude" "$FAKEBIN/curl"
export PATH="$FAKEBIN:$PATH"

echo "sandbox: $SANDBOX"
echo

# ---------------------------------------------------------------------------
echo "install"
out=$(sh "$REPO/install.sh" --no-shell 2>&1)
check "installer finds real claude" "$FAKEBIN/claude" "$out"
check "installer places shim"       "PATH shim"       "$out"

GUARD="$CLAUDE_GUARD_HOME/libexec/claude-guard"
SHIM="$CLAUDE_GUARD_HOME/bin/claude"
echo

# ---------------------------------------------------------------------------
echo "country logic"
out=$(FAKE_CC=RU "$GUARD" 2>&1); rc=$?
check "RU is blocked"        "ru detected"  "$out"
[ "$rc" -eq 1 ] && ok "RU exit code 1" || bad "RU exit code (got $rc)"

out=$(FAKE_CC=NL "$SHIM" --version 2>&1); rc=$?
check "NL passes through"    "REAL_CLAUDE"  "$out"
check "args are forwarded"   "--version"    "$out"
out=$("$GUARD" --version 2>&1)
check "direct --version is the guard's own" "claude-guard 1.1.0" "$out"
[ "$rc" -eq 0 ] && ok "NL exit code 0" || bad "NL exit code (got $rc)"

out=$(FAKE_CC=BY CLAUDE_GUARD_BLOCK="RU BY" "$GUARD" 2>&1)
check "multi-country block"  "by detected"  "$out"

out=$(FAKE_NET=down "$GUARD" 2>&1); rc=$?
check "fail closed on no net" "UNKNOWN"     "$out"
[ "$rc" -eq 1 ] && ok "no-net exit code 1" || bad "no-net exit code (got $rc)"

out=$(FAKE_NET=down CLAUDE_GUARD_FAILOPEN=1 "$GUARD" 2>&1)
check "fail open honoured"   "REAL_CLAUDE"  "$out"
echo

# ---------------------------------------------------------------------------
echo "endpoint race"
EP="https://slow.example/ https://dead.example/ https://ok.example/"
t0=$(date +%s)
out=$(FAKE_CC=RU FAKE_HANG='*slow*' FAKE_FAIL='*dead*' CLAUDE_GUARD_ENDPOINTS="$EP" "$GUARD" 2>&1)
t1=$(date +%s)
check "hung + failed endpoints, one ok -> answer" "ru detected" "$out"
[ $((t1 - t0)) -le 2 ] && ok "does not wait for the hung endpoint" || bad "waited $((t1 - t0))s for hung endpoint"

t0=$(date +%s)
out=$(FAKE_HANG='*' CLAUDE_GUARD_TIMEOUT=1 CLAUDE_GUARD_ENDPOINTS="$EP" "$GUARD" 2>&1); rc=$?
t1=$(date +%s)
check "all hung -> UNKNOWN" "UNKNOWN" "$out"
[ "$rc" -eq 1 ] && ok "all hung exit code 1" || bad "all hung exit code (got $rc)"
[ $((t1 - t0)) -le 3 ] && ok "gives up after TIMEOUT" || bad "took $((t1 - t0))s with TIMEOUT=1"

t0=$(date +%s)
out=$(FAKE_FAIL='*' CLAUDE_GUARD_ENDPOINTS="$EP" "$GUARD" 2>&1)
t1=$(date +%s)
check "all failing -> UNKNOWN" "UNKNOWN" "$out"
[ $((t1 - t0)) -le 1 ] && ok "fast fail when all refuse" || bad "took $((t1 - t0))s to fail"

cf=$(printf 'fl=1\nip=198.51.100.1\nloc=DE\nwarp=off\n' | sh -c "$(sed -n '/^parse_geo()/,/^}/p' "$GUARD"); parse_geo")
check "parses cloudflare trace" "DE 198.51.100.1" "$cf"
js=$(printf '{"ip":"198.51.100.2","country":"FI"}' | sh -c "$(sed -n '/^parse_geo()/,/^}/p' "$GUARD"); parse_geo")
check "parses country.is json" "FI 198.51.100.2" "$js"
echo

# ---------------------------------------------------------------------------
echo "interception via PATH shim"
export PATH="$CLAUDE_GUARD_HOME/bin:$PATH"

out=$(FAKE_CC=RU sh -c 'claude' 2>&1)
check "plain PATH lookup hits shim"     "ru detected" "$out"

out=$(FAKE_CC=RU sh -c 'command claude' 2>&1)
check "\`command claude\` hits shim"      "ru detected" "$out"

out=$(FAKE_CC=RU env claude 2>&1)
check "\`env claude\` hits shim"          "ru detected" "$out"

cat > "$SANDBOX/script.sh" <<'EOF'
#!/bin/sh
claude --print hello
EOF
chmod +x "$SANDBOX/script.sh"
out=$(FAKE_CC=RU "$SANDBOX/script.sh" 2>&1)
check "non-interactive script hits shim" "ru detected" "$out"

out=$(FAKE_CC=NL sh -c 'claude foo' 2>&1)
check "shim forwards to real claude"     "args=[foo]"  "$out"

out=$(FAKE_CC=RU "$FAKEBIN/claude" 2>&1)
check "absolute path BYPASSES shim (known gap)" "REAL_CLAUDE" "$out"
echo

# ---------------------------------------------------------------------------
echo "no recursion"
out=$(FAKE_CC=NL "$SHIM" x 2>&1)
check "shim does not resolve to itself" "args=[x]" "$out"
case "$out" in *"loop detected"*) bad "loop guard tripped" ;; *) ok "no loop" ;; esac

# `claude doctor` must reach the real binary, not the guard subcommand
out=$(FAKE_CC=NL sh -c 'claude doctor' 2>&1)
check "\`claude doctor\` passes through" "args=[doctor]" "$out"
out=$("$GUARD" doctor 2>&1)
check "\`claude-guard doctor\` is the CLI" "real claude" "$out"
echo

# ---------------------------------------------------------------------------
echo "cache"
out=$(FAKE_CC=NL CLAUDE_GUARD_CACHE_TTL=300 "$GUARD" a 2>&1)
check "cache warm-up passes"  "args=[a]" "$out"
out=$(FAKE_CC=RU CLAUDE_GUARD_CACHE_TTL=300 "$GUARD" b 2>&1)
check "cached value reused"   "args=[b]" "$out"
out=$(FAKE_CC=RU CLAUDE_GUARD_CACHE_TTL=0 "$GUARD" c 2>&1)
check "ttl=0 always rechecks" "ru detected" "$out"
rm -rf "$HOME/.cache/claude-guard"
out=$(FAKE_CC=RU CLAUDE_GUARD_CACHE_TTL=300 "$GUARD" d 2>&1)
check "blocked result shown"   "ru detected" "$out"
out=$(FAKE_CC=NL CLAUDE_GUARD_CACHE_TTL=300 "$GUARD" e 2>&1)
check "blocked result not cached" "args=[e]" "$out"
echo

# ---------------------------------------------------------------------------
echo "shell wiring"
out=$(sh "$REPO/install.sh" 2>&1)
check "bashrc hooked" ".bashrc" "$out"
n=$(grep -c "claude-guard" "$HOME/.bashrc")
sh "$REPO/install.sh" >/dev/null 2>&1
n2=$(grep -c "claude-guard" "$HOME/.bashrc")
[ "$n" -eq "$n2" ] && ok "reinstall is idempotent" || bad "duplicate rc block ($n -> $n2)"

# PATH snippet must put the shim first even if something else prepends
res=$(env PATH="/usr/bin:/bin" HOME="$HOME" sh -c '
    PATH="/some/other/bin:$PATH"
    . "$HOME/.bashrc" 2>/dev/null
    printf "%s" "$PATH" | cut -d: -f1')
check "snippet forces shim dir first" ".claude-guard/bin" "$res"
echo

# ---------------------------------------------------------------------------
echo "curl | sh install"
tar czf "$SANDBOX/src.tgz" --exclude .git -C "$(dirname "$REPO")" "$(basename "$REPO")"
rm -rf "$CLAUDE_GUARD_HOME"
out=$(CLAUDE_GUARD_TARBALL="file://$SANDBOX/src.tgz" \
      sh -s -- --no-shell < "$REPO/install.sh" 2>&1)
check "piped installer downloads payload" "downloading" "$out"
[ -x "$SHIM" ] && ok "shim installed from tarball" || bad "shim missing after piped install"
out=$(FAKE_CC=RU "$SHIM" 2>&1)
check "shim from tarball works" "ru detected" "$out"
echo

echo "uninstall"
out=$(sh "$REPO/install.sh" --uninstall 2>&1)
out=$(FAKE_CC=RU "$FAKEBIN/claude" 2>&1)
check "real binary untouched" "REAL_CLAUDE" "$out"
[ -d "$CLAUDE_GUARD_HOME" ] && bad "guard home left behind" || ok "guard home removed"
grep -q "claude-guard" "$HOME/.bashrc" && bad "rc block left behind" || ok "rc block removed"
echo

echo "----------------------------------------"
printf 'passed: %s   failed: %s\n' "$PASS" "$FAIL"
rm -rf "$SANDBOX"
[ "$FAIL" -eq 0 ]
