# claude-guard — installed by install.sh, local edits will be overwritten
set -l __cg_bin "$HOME/.claude-guard/bin"

if test -d "$__cg_bin"
    if type -q fish_add_path
        fish_add_path --global --move --prepend "$__cg_bin"
    else
        set -gx PATH "$__cg_bin" (string match --invert -- "$__cg_bin" $PATH)
    end
end

function claude --description "country check before launching claude"
    "$HOME/.claude-guard/libexec/claude-guard" $argv
end
