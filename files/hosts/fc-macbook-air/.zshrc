# Stock macOS zsh (no oh-my-zsh)
export PATH="$PATH:$HOME/.local/bin"
eval "$(mise activate zsh)"

export LESS=-FR
export LANG=en_US.UTF-8
export HOMEBREW_NO_ANALYTICS=1
export EDITOR="codium --wait"
export BUNDLER_EDITOR="$EDITOR"
export CONSOLE_USER="François Catuhe"

# Ridecell
export AWS_PROFILE=ridecell
export AWS_REGION=us-west-2

setopt AUTO_CD HIST_IGNORE_DUPS SHARE_HISTORY

[ -r ~/.config/shell/aliases ] && source ~/.config/shell/aliases
command -v scw >/dev/null 2>&1 && eval "$(scw autocomplete script shell=zsh)"
