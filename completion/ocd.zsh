# zsh completion for ocd. Add to ~/.zshrc, after compinit if it runs there:
#   . ~/.ocd/completion/ocd.zsh
#
# What to complete comes from "ocd __complete" (cli_complete in lib/cli.bash), made from the
# same table as the parser and the help. This file only hands its reply to zsh.

(( $+functions[compdef] )) || { autoload -Uz compinit && compinit }

_ocd() {
    local -a reply
    # words is 1-based with "ocd" first; ocd wants the 0-based index of the current word.
    reply=("${(@f)$(command ocd __complete $((CURRENT - 1)) "${words[@]}" 2>/dev/null)}")
    case $reply[1] in
        words)
            # zsh keeps "--agent=cl" one word; ocd replies with the values, so match those.
            [[ $PREFIX == --*=* ]] && compset -P '*='
            compadd -- "${(@)reply[2,-1]}" ;;
        dirs)
            _files -/ ;;
    esac
}
compdef _ocd ocd
