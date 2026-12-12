# Stock macOS zsh (no oh-my-zsh)
export PATH="$HOME/.local/bin:$PATH"
eval "$(mise activate zsh)"

export LESS=-FR
setopt AUTO_CD HIST_IGNORE_DUPS SHARE_HISTORY

[ -r ~/.config/shell/aliases ] && source ~/.config/shell/aliases
command -v scw >/dev/null 2>&1 && eval "$(scw autocomplete script shell=zsh)"
