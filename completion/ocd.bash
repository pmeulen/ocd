# bash completion for ocd. Add to ~/.bashrc (or ~/.bash_profile on macOS):
#   . ~/.ocd/completion/ocd.bash
# Works in bash 3.2 (the version macOS ships) and later.
#
# What to complete comes from "ocd __complete" (cli_complete in lib/cli.bash), made from the
# same table as the parser and the help. This file only hands its reply to bash.
#
# For directories bash needs "-o filenames", to escape them and add their "/". In bash 4 and
# later, compopt switches it on for the directory replies only. bash 3.2 has no compopt, so there
# it is on for every reply. A side effect: a command word that is also the name of a directory in
# the current directory gets a "/" too.

_ocd() {
    local type line cur=${COMP_WORDS[COMP_CWORD]}
    COMPREPLY=()
    {
        IFS= read -r type || return 0
        case "$type" in
            words) while IFS= read -r line; do COMPREPLY+=("$line"); done ;;
            dirs)
                [ -z "$_ocd_compopt" ] || compopt -o filenames
                while IFS= read -r line; do COMPREPLY+=("$line"); done < <(compgen -d -- "$cur") ;;
        esac
    } < <(command ocd __complete "$COMP_CWORD" "${COMP_WORDS[@]}" 2>/dev/null)
}

if type compopt >/dev/null 2>&1; then
    _ocd_compopt=1
    complete -F _ocd ocd
else
    _ocd_compopt=
    complete -o filenames -F _ocd ocd
fi
