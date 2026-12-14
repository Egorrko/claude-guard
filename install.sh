#!/usr/bin/env sh
#
# claude-guard installer.
#
#   sh install.sh                 install (PATH shim + shell functions)
#   sh install.sh --block "RU BY" set blocked country codes
#   sh install.sh --no-shell      do not touch shell rc files
#   sh install.sh --uninstall     remove everything
#
set -eu

# Empty when piped from curl ($0 is not a file) — payload gets downloaded below.
SRC=""
[ -f "$0" ] && SRC=$(cd "$(dirname "$0")" && pwd -P)
TARBALL="${CLAUDE_GUARD_TARBALL:-https://codeload.github.com/Egorrko/claude-guard/tar.gz/refs/heads/main}"

GUARD_HOME="${CLAUDE_GUARD_HOME:-$HOME/.claude-guard}"
GUARD_BIN="$GUARD_HOME/bin"
LIBEXEC="$GUARD_HOME/libexec"
CONF="$GUARD_HOME/config"
REAL_FILE="$GUARD_HOME/real_path"
FISH_CONF="$HOME/.config/fish/conf.d/claude-guard.fish"

BLOCK="RU"
DO_UNINSTALL=0
PATCH_SHELLS=1

usage() {
    cat <<USAGE
claude-guard installer

  --block "RU BY"   blocked country codes
  --no-shell        do not touch shell rc files
  --uninstall       remove everything
USAGE
}

while [ $# -gt 0 ]; do
    case "$1" in
        --uninstall) DO_UNINSTALL=1 ;;
        --no-shell)  PATCH_SHELLS=0 ;;
        --block)     shift; BLOCK="${1:?--block needs a value}" ;;
        -h|--help)   usage; exit 0 ;;
        *) echo "unknown option: $1" >&2; exit 2 ;;
    esac
    shift
done

say() { printf '  %s\n' "$*"; }

strip_block() {
    _rc="$1"
    [ -f "$_rc" ] || return 0
    grep -q "claude-guard" "$_rc" 2>/dev/null || return 0
    _tmp="$_rc.cgtmp.$$"
    sed '/# >>> claude-guard >>>/,/# <<< claude-guard <<</d' "$_rc" > "$_tmp"
    mv "$_tmp" "$_rc"
}

RC_FILES="$HOME/.bashrc $HOME/.bash_profile $HOME/.zshrc $HOME/.zshenv"

# ---------------------------------------------------------------- uninstall --
if [ "$DO_UNINSTALL" = "1" ]; then
    echo "Uninstalling claude-guard"

    for rc in $RC_FILES; do
        strip_block "$rc" && [ -f "$rc" ] && say "cleaned  $rc"
    done
    rm -f "$FISH_CONF" && say "removed  $FISH_CONF"
    rm -rf "$GUARD_HOME" && say "removed  $GUARD_HOME"
    rm -rf "${XDG_CACHE_HOME:-$HOME/.cache}/claude-guard"

    echo
    echo "Done. Restart your shell."
    exit 0
fi

# ------------------------------------------------------- find real claude ----
# Must happen before the shim lands in PATH.
find_real() {
    _old_ifs="$IFS"
    IFS=:
    for _dir in $PATH; do
        [ -n "$_dir" ] || _dir="."
        case "$_dir" in "$GUARD_BIN") continue ;; esac
        _c="$_dir/claude"
        if [ -f "$_c" ] && [ -x "$_c" ]; then
            IFS="$_old_ifs"
            printf '%s\n' "$_c"
            return 0
        fi
    done
    IFS="$_old_ifs"
    return 1
}

echo "Installing claude-guard"

if [ -n "${CLAUDE_GUARD_REAL:-}" ]; then
    REAL="$CLAUDE_GUARD_REAL"
elif REAL=$(find_real); then
    :
else
    echo "  ! no \`claude\` found in PATH." >&2
    echo "  ! install it first, or re-run with CLAUDE_GUARD_REAL=/path/to/claude" >&2
    exit 1
fi
say "real claude: $REAL"

# --------------------------------------------------------------- payload -----
# Piped straight from curl — no repo next to us, fetch it.
if [ -z "$SRC" ] || [ ! -f "$SRC/bin/claude-guard" ]; then
    TMP=$(mktemp -d)
    trap 'rm -rf "$TMP"' EXIT INT TERM
    say "downloading $TARBALL"
    curl -fsSL "$TARBALL" | tar -xzf - -C "$TMP" || {
        echo "  ! download failed" >&2
        exit 1
    }
    set -- "$TMP"/*/
    SRC="${1%/}"
    [ -f "$SRC/bin/claude-guard" ] || { echo "  ! bad tarball layout" >&2; exit 1; }
fi

# ------------------------------------------------------------- lay out files --
mkdir -p "$GUARD_BIN" "$LIBEXEC"
cp "$SRC/bin/claude-guard" "$LIBEXEC/claude-guard"
cp "$SRC/bin/claude"       "$GUARD_BIN/claude"
chmod +x "$LIBEXEC/claude-guard" "$GUARD_BIN/claude"
say "installed $LIBEXEC/claude-guard"
say "installed $GUARD_BIN/claude  (PATH shim)"

# convenience: expose the CLI under its own name too
ln -sf "$LIBEXEC/claude-guard" "$GUARD_BIN/claude-guard"

if [ ! -f "$CONF" ]; then
    cat > "$CONF" <<CONF_EOF
# claude-guard config — sourced as POSIX sh.
# Every value can be overridden by the matching CLAUDE_GUARD_* env var.

BLOCK="$BLOCK"        # space separated ISO country codes
TIMEOUT=3             # per-request timeout, seconds (endpoints race in parallel)
FAILOPEN=0            # 1 = launch anyway when lookup fails
CACHE_TTL=0           # seconds to reuse a previous lookup, 0 = always check
# ENDPOINTS="https://www.cloudflare.com/cdn-cgi/trace https://api.country.is/ https://ifconfig.io/all"
CONF_EOF
    say "wrote     $CONF"
else
    # migrate 1.0 configs: drop the launch pause and the single endpoint,
    # lower the old default timeout
    _tmp="$CONF.cgtmp.$$"
    sed -e '/^DELAY=/d' -e '/^ENDPOINT=/d' \
        -e 's/^TIMEOUT=5 .*$/TIMEOUT=3             # per-request timeout, seconds (endpoints race in parallel)/' \
        "$CONF" > "$_tmp" && mv "$_tmp" "$CONF"
    say "kept      $CONF (already exists, migrated)"
fi

printf '%s\n' "$REAL" > "$REAL_FILE"
say "recorded  $REAL_FILE"

# ---------------------------------------------------------- shell wiring -----
if [ "$PATCH_SHELLS" = "1" ]; then
    SNIPPET=$(cat "$SRC/shell/claude-guard.sh")

    for rc in $RC_FILES; do
        case "$rc" in
            *bash*) command -v bash >/dev/null 2>&1 || [ -f "$rc" ] || continue ;;
            *zsh*)  command -v zsh  >/dev/null 2>&1 || [ -f "$rc" ] || continue ;;
        esac
        strip_block "$rc"
        printf '%s\n' "$SNIPPET" >> "$rc"
        say "hooked    $rc"
    done

    if command -v fish >/dev/null 2>&1 || [ -d "$HOME/.config/fish" ]; then
        mkdir -p "$(dirname "$FISH_CONF")"
        cp "$SRC/shell/claude-guard.fish" "$FISH_CONF"
        say "hooked    $FISH_CONF"
    fi
fi

echo
echo "Done. Restart your shell, then run:  claude-guard doctor"
