# >>> claude-guard >>>
# Put the shim dir first in PATH, stripping any earlier copy so repeated
# sourcing (.zshenv + .zshrc, tmux, nested shells) can never demote it.
if [ -d "$HOME/.claude-guard/bin" ]; then
    PATH="$(printf '%s' "$PATH" | tr ':' '\n' \
            | grep -vx "$HOME/.claude-guard/bin" | paste -sd: -)"
    PATH="$HOME/.claude-guard/bin:$PATH"
    export PATH
fi

# Second layer: a shell function beats PATH lookup entirely, so this still
# fires even if something later prepends its own directory.
claude() { "$HOME/.claude-guard/libexec/claude-guard" "$@"; }
# <<< claude-guard <<<
