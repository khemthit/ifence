#!/bin/bash
# Installs the command line tool ifence into ~/.local/bin, with Tab completion for zsh. No sudo needed.
set -euo pipefail
unset CDPATH GREP_OPTIONS   # from the settings of a shell: they would change what cd and grep do here
cd "$(dirname "$0")"
folder="$HOME/.local/bin"
tool="$folder/ifence"

if [ "$(id -u)" = 0 ]; then
    echo "Please run this without sudo. It installs into your own home folder." >&2
    exit 1
fi
if [ -e "$tool" ] && ! grep -qF local.ifence "$tool"; then
    echo "$tool is another program with the same name. Nothing was changed. Move it away, then run this again." >&2
    exit 1
fi

swift build -c release --product ifence
program="$(swift build -c release --product ifence --show-bin-path)/ifence"
mkdir -p "$folder"
cp "$program" "$tool.new"
mv -f "$tool.new" "$tool"   # in one step, so that one that is running goes on undisturbed
echo
echo "Installed $tool"

if [ "${SHELL##*/}" = zsh ]; then   # Tab completion
    zshrc="$("$SHELL" -c 'print; print -rD -- ${ZDOTDIR:-~}/.zshrc' | tail -1)"   # only zsh knows where it reads its settings
    line='autoload -Uz compinit; (( $+_comps )) || compinit -i; if [[ -r FILE ]]; then autoload -Uz FILE; compdef _ifence ifence; fi'   # as in the app's Settings
    functions="${HOMEBREW_PREFIX:-}/share/zsh/site-functions"; file="$functions/_ifence"
    [ -w "$functions" ] || functions="$HOME/.local/share/zsh/site-functions" file='~/.local/share/zsh/site-functions/_ifence'
    [ ! -e "$functions/_ifence" ] || line=""   # named before
    if [ -e "$functions/_ifence" ] && ! grep -qF local.ifence "$functions/_ifence"; then
        echo "Note: Tab does not complete ifence, because $functions/_ifence belongs to another program."
    else
        mkdir -p "$functions"
        /bin/cp -X installer/_ifence "$functions/_ifence.new"
        mv -f "$functions/_ifence.new" "$functions/_ifence"
        echo "Installed $functions/_ifence, so that Tab completes ifence in a new Terminal window"
        [ -z "$line" ] || printf '\nIf it does not, add this line at the end of %s:\n\n    %s\n' "$zshrc" "${line//FILE/$file}"
    fi
fi

path=":$PATH:"
case "${path//\/:/:}" in   # the folder may be listed with a slash at its end
*":$folder:"*)
    first="$(command -v ifence || true)"
    [ "$first" -ef "$tool" ] || echo "Note: typing ifence starts $first, because its folder comes first in your PATH."
    exit
    ;;
esac

line='export PATH="$HOME/.local/bin:$PATH"'
case "${SHELL##*/}" in
zsh) file="$zshrc" ;;
bash) file="~/.bash_profile"; for name in .profile .bash_login .bash_profile; do [ ! -e "$HOME/$name" ] || file="~/$name"; done ;;   # it reads only one of them
fish) file="~/.config/fish/config.fish" line='fish_add_path "$HOME/.local/bin"' ;;
*) file="" ;;
esac
echo
echo "Your shell does not look for programs in $folder yet."
if [ -z "$file" ]; then
    echo "To change that, add this folder to the PATH in the settings of your shell."
else
    echo "To change that, add this line at the end of $file:"
    echo
    echo "    $line"
    echo
    echo "Then open a new Terminal window and type: ifence"
fi
