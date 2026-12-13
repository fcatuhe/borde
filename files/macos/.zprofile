eval "$(/opt/homebrew/bin/brew shellenv)"
[ -d "/Applications/Paseo.app/Contents/Resources/bin" ] && export PATH="$PATH:/Applications/Paseo.app/Contents/Resources/bin"
command -v mise >/dev/null 2>&1 && eval "$(mise activate zsh --shims)"
