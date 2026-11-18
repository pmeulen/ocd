# Command line parsing and dispatch. Sourced by bin/ocd; bash 3.2 compatible.
# Requires OCD_SCRIPT (set by bin/ocd): the path of bin/ocd, whose header is the usage.
#
# Every command is a row of CLI_COMMANDS, and the row is all there is to know about its
# arguments: the parser (cli_call), the usage ("ocd help", cli_usage) and the error messages are
# made from it, so they can't disagree. Shell completion ("ocd __complete", cli_complete) is made
# from it the same way: the kinds of the arguments say what to complete.

# One row per command: "<words>|<spec>|<description>". <spec> lists the arguments before "--",
# in order, then what the arguments after "--" are for:
#   kind            a required argument of that kind (see cli_kind)
#   [kind]          an optional argument
#   --name=kind     an option with a value, given as "--name value" or "--name=value"
#   --name          a flag: an option without a value (its kind is "flag")
#   -- <target>     the arguments after "--" are passed on to <target> (as in "arguments for
#                   <target>"); without it the command takes none
# The command is the function cmd_<words joined by _>. It gets the values in the order of the
# spec: an argument as one word (empty when not given), an option as two: y or n (whether it was
# given, as "--packages ''" is a value) and the value, a flag as one: y or n. Then the arguments
# after "--".
# The project directory ("dir") is not passed: it sets OCD_PROJECT_ARG, see locate_project.
# "list" can be typed as "ls" (cli_word).
CLI_COMMANDS=(
    "status|[dir]|Show the project's image (agent, base, build date) and whether its container runs"
    "run|[dir] -- the agent|Run the project's agent (opencode or claude)"
    "shell|[dir] --root --privileged -- bash|Open a shell in the project's container (--root: as root, in the running one)"
    "stop|[dir]|Stop the project's container (e.g. after a hung terminal); also ends \"ocd shell\" sessions"
    "setup|[dir]|Create or change the project's settings: choose or build its image"
    "image list||List the ocd images: agent, base, build date and the projects using them"
    "image build|-- docker build|Build a new ocd image (asks for the agent, base image, extra packages and name)"
    "image rebuild|[image] --packages=packages -- docker build|Pull the image's base (unless it is a local one), then rebuild it without cache (default: this project's image)"
    "project list||List the projects ocd keeps agent data for, and their status"
    "prune||Remove orphaned project data, unused ocd images and stray containers (asks first)"
    "secret list||List the secrets ocd supports, and the agents they are enabled for"
    "secret add|secret|Store a secret in the macOS keychain and enable it for the agents that support it"
    "secret rm|secret|Delete it from the keychain and disable it for every agent"
    "secret enable|--agent=agent secret|Pass it to an agent (default: the agent of this project)"
    "secret disable|--agent=agent secret|Stop passing it to an agent; it stays in the keychain"
    "help||Show this help"
)
# Bare "ocd", which takes no arguments (see main).
CLI_BARE="Show the status of the project in the current directory, and what to do next"
# The line in the header of bin/ocd that "ocd help" replaces with the commands.
CLI_COMMANDS_MARKER='<commands: "ocd help" lists them here, from CLI_COMMANDS in lib/cli.bash>'

# cli_kind <kind>: what an argument of <kind> is, for the usage and the error messages.
# KIND_ARG is its placeholder in the usage, KIND_WHAT what it is.
# Every kind also has a function cli_check_<kind> <value>, which dies when <value> is not valid,
# and a function cli_complete_<kind> (see below).
# Sets: KIND_ARG KIND_WHAT
cli_kind() {
    case "$1" in
        dir)      KIND_ARG='<dir>'     KIND_WHAT='the project directory' ;;
        image)    KIND_ARG='<image>'   KIND_WHAT='the image' ;;
        secret)   KIND_ARG='<ENV_VAR>' KIND_WHAT='the env var of the secret' ;;
        agent)    KIND_ARG='<agent>'   KIND_WHAT="the agent ($OCD_AGENTS)" ;;
        packages) KIND_ARG='<list>'    KIND_WHAT='the extra packages' ;;
        flag)     KIND_ARG=''          KIND_WHAT='a flag' ;;
        *)        die "internal error: unknown kind of argument '$1'" ;;
    esac
}

cli_check_dir() { :; } # locate_project checks it, with the rest of the project
cli_check_image() { valid_image_name "$1" || die "'$1' is not a valid image name"; }
cli_check_secret() {
    secret_known "$1" || die "unknown secret '$1'; run 'ocd secret list' for the variables ocd supports"
}
cli_check_agent() { valid_agent "$1" || die "unknown agent '$1' (allowed: $OCD_AGENTS)"; }
cli_check_packages() {
    valid_packages "$1" || die "'$1' is not a list of package names (space separated, e.g.: shellcheck jq)"
}
cli_check_flag() { :; } # y or n, set by cli_call

# Every kind also has a function cli_complete_<kind>, which prints the reply of "ocd __complete"
# for an argument of that kind (see cli_complete): "dirs", or "words" and the candidates.
cli_complete_dir() { echo dirs; }
cli_complete_image() {
    local ref
    echo words
    # Without docker there is nothing to offer; the error goes nowhere (see cli_complete).
    while IFS= read -r ref; do short_ref "$ref"; echo; done < <(list_ocd_image_refs || true)
}
cli_complete_secret() { echo words; all_secret_names; }
cli_complete_agent() {
    local agent
    echo words
    for agent in $OCD_AGENTS; do printf '%s\n' "$agent"; done
}
cli_complete_packages() { echo none; } # any package name of the base image's package manager
cli_complete_flag() { echo none; } # a flag has no value; cli_complete never asks for one

# cli_word <word>: the command word <word> stands for: "ls" is "list".
cli_word() {
    case "$1" in
        ls) printf list ;;
        *)  printf '%s' "$1" ;;
    esac
}

# cli_row <words>: print the row of CLI_COMMANDS of the command <words>; fails when there is none.
cli_row() {
    local row
    for row in "${CLI_COMMANDS[@]}"; do
        if [ "${row%%|*}" = "$1" ]; then printf '%s' "$row"; return 0; fi
    done
    return 1
}

# cli_is_group <word>: true when <word> is the first of the words of commands (e.g. "image").
cli_is_group() {
    local row
    for row in "${CLI_COMMANDS[@]}"; do
        case "${row%%|*}" in "$1 "*) return 0 ;; esac
    done
    return 1
}

# cli_spec <spec>: parse a <spec> of CLI_COMMANDS. One element per argument before "--", in the
# order of the spec: SPEC_KINDS its kind, SPEC_NAMES the option name ("--agent"; empty for a
# positional argument), SPEC_REQUIRED y or n. SPEC_TARGET is the <target> of "-- <target>", empty
# when the command takes no arguments after "--".
# Sets: SPEC_KINDS SPEC_NAMES SPEC_REQUIRED SPEC_TARGET
cli_spec() {
    local spec=$1 tok
    SPEC_KINDS=() SPEC_NAMES=() SPEC_REQUIRED=() SPEC_TARGET=''
    case " $spec" in *' -- '*) SPEC_TARGET=${spec#*-- }; spec=${spec%%-- *} ;; esac
    for tok in $spec; do
        case "$tok" in
            --*=*) SPEC_KINDS+=("${tok#*=}") SPEC_NAMES+=("${tok%%=*}") SPEC_REQUIRED+=(n) ;;
            --*)   SPEC_KINDS+=(flag) SPEC_NAMES+=("$tok") SPEC_REQUIRED+=(n) ;;
            \[*\]) SPEC_KINDS+=("${tok:1:${#tok}-2}") SPEC_NAMES+=('') SPEC_REQUIRED+=(n) ;;
            *)     SPEC_KINDS+=("$tok") SPEC_NAMES+=('') SPEC_REQUIRED+=(y) ;;
        esac
    done
}

# cli_synopsis <words> <spec>: the command as the usage shows it, e.g.
# "ocd image rebuild [<image>] [--packages <list>] [-- args for docker build]".
cli_synopsis() {
    local i out="ocd $1"
    cli_spec "$2"
    for i in ${SPEC_KINDS[@]+"${!SPEC_KINDS[@]}"}; do
        cli_kind "${SPEC_KINDS[i]}"
        if [ "${SPEC_KINDS[i]}" = flag ]; then
            out="$out [${SPEC_NAMES[i]}]"
        elif [ -n "${SPEC_NAMES[i]}" ]; then
            out="$out [${SPEC_NAMES[i]} $KIND_ARG]"
        elif [ "${SPEC_REQUIRED[i]}" = n ]; then
            out="$out [$KIND_ARG]"
        else
            out="$out $KIND_ARG"
        fi
    done
    [ -z "$SPEC_TARGET" ] || out="$out [-- args for $SPEC_TARGET]"
    printf '%s' "$out"
}

# cli_commands_help [<group>]: print the commands (those of <group>, e.g. "image") and what they do.
cli_commands_help() {
    local row words spec desc syn
    [ -n "${1:-}" ] || printf '  %-42s%s\n' ocd "$CLI_BARE"
    for row in "${CLI_COMMANDS[@]}"; do
        IFS='|' read -r words spec desc <<< "$row"
        case "$words" in "${1:-}"*) ;; *) continue ;; esac
        syn=$(cli_synopsis "$words" "$spec")
        if [ "${#syn}" -le 40 ]; then
            printf '  %-42s%s\n' "$syn" "$desc"
        else
            printf '  %s\n  %-42s%s\n' "$syn" "" "$desc"
        fi
    done
}

# ocd help: print the comment block on top of bin/ocd (line 2 up to the first blank line), with
# the commands in place of CLI_COMMANDS_MARKER. To stdout and without the "ocd: " prefix, like
# the other output that was asked for ("ocd status", "ocd project list"), so it can be piped
# into less or grep. "$OCD" in the header stands for OCD_HOME, shown with ~ for $HOME.
usage() {
    local line home=$OCD_HOME
    case "$home" in "$HOME"/*) home="~${home#"$HOME"}" ;; esac
    while IFS= read -r line; do
        line=${line//\$OCD/$home}
        if [ "$line" = "$CLI_COMMANDS_MARKER" ]; then cli_commands_help; else printf '%s\n' "$line"; fi
    done < <(sed -n '2,/^$/p' "$OCD_SCRIPT" | sed 's/^# \{0,1\}//')
}
cmd_help() { usage; }

# Split "$@" at the first literal "--": OCD_ARGS holds ocd's own arguments (before the
# "--"), OCD_PASSTHROUGH holds everything after it, to be forwarded untouched.
# Bash 3.2 compatible: plain array globals, no namerefs.
split_at_ddash() {
    OCD_ARGS=()
    OCD_PASSTHROUGH=()
    local seen=0 a
    for a in "$@"; do
        if [ "$seen" -eq 0 ] && [ "$a" = "--" ]; then
            seen=1
            continue
        fi
        if [ "$seen" -eq 0 ]; then
            OCD_ARGS+=("$a")
        else
            OCD_PASSTHROUGH+=("$a")
        fi
    done
}

# cli_resolve <arg>...: find the command that the first words of <arg>... name. Returns 0 with
# RESOLVE_ROW its row of CLI_COMMANDS and RESOLVE_USED the number of words it took (1 or 2).
# Returns 1 when the first word is no command and no group, 2 when it is a group but the second
# word (RESOLVE_USED=2) is missing or no command of it.
# Sets: RESOLVE_ROW RESOLVE_USED
cli_resolve() {
    local first second
    RESOLVE_ROW='' RESOLVE_USED=1
    first=$(cli_word "${1:-}")
    if RESOLVE_ROW=$(cli_row "$first"); then return 0; fi
    cli_is_group "$first" || return 1
    RESOLVE_USED=2
    second=$(cli_word "${2:-}")
    if [ -z "$second" ]; then return 2; fi
    if RESOLVE_ROW=$(cli_row "$first $second"); then return 0; fi
    return 2
}

# cli_next_words [<group>]: print the words that can follow "ocd" (or "ocd <group>"), one per
# line, in the order of CLI_COMMANDS: the commands and groups ("image"), or the commands of
# <group> ("list", "build", ...). Not "ls", which is only another way to type "list".
cli_next_words() {
    local row words word seen=' '
    for row in "${CLI_COMMANDS[@]}"; do
        words=${row%%|*}
        if [ -n "${1:-}" ]; then
            case "$words" in "$1 "*) word=${words#"$1 "} ;; *) continue ;; esac
        else
            word=${words%% *}
        fi
        case "$seen" in *" $word "*) continue ;; esac
        seen="$seen$word "
        printf '%s\n' "$word"
    done
}

# cli_dispatch <arg>...: find the command that the first words of <arg>... name, and call it
# with the rest.
cli_dispatch() {
    local rc=0 spec line
    cli_resolve "$@" || rc=$?
    case "$rc" in
        1)
            # A typo shouldn't scroll the error off screen: a hint rather than the whole help.
            log "unknown command or option '$1'"
            log "arguments for the agent go after '--', e.g.: ocd run -- --continue"
            log "'ocd help' lists all commands"
            exit 1 ;;
        2)
            [ -z "${2:-}" ] || log "unknown $1 command '$2'"
            log "usage:"
            while IFS= read -r line; do log "$line"; done < <(cli_commands_help "$(cli_word "$1") ")
            exit 1 ;;
    esac
    shift "$RESOLVE_USED"
    IFS='|' read -r OCD_COMMAND spec _ <<< "$RESOLVE_ROW"
    cli_call "$OCD_COMMAND" "$spec" "$@"
}

# cli_call <words> <spec> [<arg>...]: check the arguments before "--" (<arg>...) and those after
# it (OCD_PASSTHROUGH) against <spec>, and call the command (see CLI_COMMANDS).
cli_call() {
    local words=$1 syn a i n kind msg target others='' pos=() given=() values=() call=() npos=0
    syn=$(cli_synopsis "$words" "$2")
    cli_spec "$2"
    shift 2
    target=$SPEC_TARGET
    # given[i] and values[i] belong to argument i of the spec. pos lists the indexes of the
    # positional arguments, in order.
    for i in ${SPEC_KINDS[@]+"${!SPEC_KINDS[@]}"}; do
        given+=(n) values+=('')
        if [ -n "${SPEC_NAMES[i]}" ]; then others="$others ${SPEC_NAMES[i]}"; else pos+=("$i"); fi
    done

    # cli_complete (below) walks the arguments the same way: change both together. There are two
    # walks because this one dies on the first wrong argument, with a message, and completion
    # must stay silent and handle a half-typed command line. tests/completion.bats checks that
    # they agree.
    while [ $# -gt 0 ]; do
        a=$1
        shift
        case "$a" in
            -?*)
                n=-1
                for i in ${SPEC_NAMES[@]+"${!SPEC_NAMES[@]}"}; do
                    [ -n "${SPEC_NAMES[i]}" ] || continue
                    case "$a" in "${SPEC_NAMES[i]}"|"${SPEC_NAMES[i]}="*) n=$i ;; esac
                done
                if [ "$n" -lt 0 ]; then
                    if [ -n "$target" ]; then
                        log "'ocd $words' takes no options before '--'${others:+ other than${others}}"
                        die "arguments for $target go after '--', e.g.: ocd $words -- $a${1:+ $*}"
                    fi
                    die "'ocd $words' takes no option '$a'; usage: $syn"
                fi
                [ "${given[n]}" = n ] || die "${SPEC_NAMES[n]} is given more than once; usage: $syn"
                given[n]=y
                if [ "${SPEC_KINDS[n]}" = flag ]; then
                    [ "$a" = "${SPEC_NAMES[n]}" ] || die "${SPEC_NAMES[n]} takes no value; usage: $syn"
                elif [ "$a" = "${SPEC_NAMES[n]}" ]; then
                    [ $# -gt 0 ] || die "${SPEC_NAMES[n]} needs a value; usage: $syn"
                    values[n]=$1
                    shift
                else
                    values[n]=${a#*=}
                fi ;;
            *)
                if [ "$npos" -ge "${#pos[@]}" ]; then
                    # The specs have at most one positional argument.
                    if [ "${#pos[@]}" -eq 0 ]; then
                        msg="'ocd $words' takes no arguments${target:+ before '--'}"
                    else
                        cli_kind "${SPEC_KINDS[pos[0]]}"
                        msg="'ocd $words' takes at most one argument${target:+ before '--'}: $KIND_WHAT"
                    fi
                    if [ -n "$target" ]; then
                        log "$msg"
                        die "arguments for $target go after '--', e.g.: ocd $words -- $a${1:+ $*}"
                    fi
                    die "$msg; usage: $syn"
                fi
                given[pos[npos]]=y values[pos[npos]]=$a
                npos=$((npos + 1)) ;;
        esac
    done
    if [ -z "$target" ] && [ "${#OCD_PASSTHROUGH[@]}" -gt 0 ]; then
        die "'ocd $words' takes no arguments after '--'"
    fi

    # Check the values and pass them on, in the order of the spec.
    for i in ${SPEC_KINDS[@]+"${!SPEC_KINDS[@]}"}; do
        kind=${SPEC_KINDS[i]}
        if [ "$kind" = flag ]; then
            call+=("${given[i]}")
            continue
        fi
        if [ "${given[i]}" = y ]; then
            "cli_check_$kind" "${values[i]}"
        elif [ "${SPEC_REQUIRED[i]}" = y ]; then
            cli_kind "$kind"
            die "'ocd $words' needs $KIND_WHAT; usage: $syn"
        fi
        if [ -n "${SPEC_NAMES[i]}" ]; then
            call+=("${given[i]}" "${values[i]}")
        elif [ "$kind" = dir ]; then
            # shellcheck disable=SC2034 # read by locate_project (lib/project.bash)
            OCD_PROJECT_ARG=${values[i]}
        else
            call+=("${values[i]}")
        fi
    done
    "cmd_${words// /_}" ${call[@]+"${call[@]}"} ${OCD_PASSTHROUGH[@]+"${OCD_PASSTHROUGH[@]}"}
}

# cli_complete <cword> <word>...: shell completion, for the wrappers in completion/. <word>... is
# the command line as the shell split it ("ocd" first), <cword> the index of the word being
# completed. Prints the reply: "dirs" (the shell completes directories itself), or "words" and the
# candidates, one per line, those that start with the word being completed; "none" when there is
# nothing to offer. bash splits "--agent=cl" into "--agent" "=" "cl"; zsh keeps it one word, and
# its wrapper strips "--agent=" itself: either way the candidates are the values, without the
# option.
cli_complete() {
    local cword=$1 cur args=() a i n kind opt='' npos=0 used=' '
    shift
    case "$cword" in ''|*[!0-9]*) echo none; return 0 ;; esac
    if [ "$cword" -lt 1 ] || [ "$cword" -gt $# ]; then echo none; return 0; fi
    shift  # "ocd"
    args=("$@")
    cur=${args[cword - 1]:-}
    args=(${args[@]+"${args[@]:0:cword-1}"})
    # Arguments after "--" are for the agent, bash or docker build.
    for a in ${args[@]+"${args[@]}"}; do
        [ "$a" != -- ] || { echo none; return 0; }
    done
    case "${args[0]:-}" in -v|--verbose) args=(${args[@]+"${args[@]:1}"}) ;; esac
    if [ "${#args[@]}" -eq 0 ]; then
        case "$cur" in
            -*) cli_complete_filter "$cur" <<< "$(printf 'words\n-v\n--verbose\n-h\n--help\n')" ;;
            *)  cli_complete_filter "$cur" < <(echo words; cli_next_words) ;;
        esac
        return 0
    fi
    if ! cli_resolve ${args[@]+"${args[@]}"}; then
        if [ "${#args[@]}" -eq 1 ] && cli_is_group "$(cli_word "${args[0]}")"; then
            cli_complete_filter "$cur" < <(echo words; cli_next_words "$(cli_word "${args[0]}")")
        else
            echo none
        fi
        return 0
    fi
    IFS='|' read -r _ a _ <<< "$RESOLVE_ROW"
    cli_spec "$a"
    args=(${args[@]+"${args[@]:RESOLVE_USED}"})

    # Walk the arguments as cli_call (above) does, up to the word being completed: which options
    # are given, how many positional arguments, and whether the last one is an option that wants
    # its value (opt: its index in the spec). Change both walks together; see cli_call for why
    # there are two.
    for a in ${args[@]+"${args[@]}"}; do
        if [ -n "$opt" ]; then
            # bash's split of "--agent=x": "=" is not the value but the word before it.
            [ "$a" = = ] || opt=''
            continue
        fi
        case "$a" in
            -?*)
                for i in ${SPEC_NAMES[@]+"${!SPEC_NAMES[@]}"}; do
                    [ -n "${SPEC_NAMES[i]}" ] || continue
                    case "$a" in
                        "${SPEC_NAMES[i]}")
                            used="$used$i "
                            # A flag has no value to complete after it.
                            [ "${SPEC_KINDS[i]}" = flag ] || opt=$i ;;
                        "${SPEC_NAMES[i]}="*) used="$used$i " ;;
                    esac
                done ;;
            *)  npos=$((npos + 1)) ;;
        esac
    done
    case "$cur" in
        =)                                         # bash: "--agent=" with nothing after it yet
            if [ -n "$opt" ]; then cur=''; fi ;;
        --*=*)                                     # zsh: "--agent=cl"
            for i in ${SPEC_NAMES[@]+"${!SPEC_NAMES[@]}"}; do
                if [ -n "${SPEC_NAMES[i]}" ] && [ "${cur%%=*}" = "${SPEC_NAMES[i]}" ]; then opt=$i; fi
            done
            cur=${cur#*=} ;;
    esac
    if [ -n "$opt" ]; then
        cli_complete_filter "$cur" < <("cli_complete_${SPEC_KINDS[opt]}")
        return 0
    fi

    # The positional argument still open, if any (the specs have at most one).
    kind='' n=0
    for i in ${SPEC_KINDS[@]+"${!SPEC_KINDS[@]}"}; do
        [ -z "${SPEC_NAMES[i]}" ] || continue
        [ "$n" -lt "$npos" ] || { kind=${SPEC_KINDS[i]}; break; }
        n=$((n + 1))
    done
    case "$cur" in -*) kind='' ;; esac
    if [ -n "$kind" ]; then
        cli_complete_filter "$cur" < <("cli_complete_$kind")
        return 0
    fi
    # Otherwise the options not given yet, and "--" for a command that passes arguments on.
    {
        echo words
        for i in ${SPEC_NAMES[@]+"${!SPEC_NAMES[@]}"}; do
            [ -n "${SPEC_NAMES[i]}" ] || continue
            case "$used" in *" $i "*) ;; *) printf '%s\n' "${SPEC_NAMES[i]}" ;; esac
        done
        [ -z "$SPEC_TARGET" ] || echo --
    } | cli_complete_filter "$cur"
}

# cli_complete_filter <prefix>: pass a reply of cli_complete_<kind> (on stdin) through, keeping
# only the candidates that start with <prefix>. "none" when no candidate is left.
cli_complete_filter() {
    local type line out=''
    IFS= read -r type || type=none
    if [ "$type" != words ]; then echo "$type"; return 0; fi
    while IFS= read -r line; do
        case "$line" in "$1"*) [ -z "$line" ] || out="$out$line"$'\n' ;; esac
    done
    if [ -n "$out" ]; then printf 'words\n%s' "$out"; else echo none; fi
}

# Everything before the first "--" is for ocd itself: the command, its arguments and options.
# Everything after "--" is forwarded untouched to the underlying tool (opencode or claude, bash,
# or docker build), and only commands that have one accept it.
main() {
    # Shell completion, for completion/ocd.bash and completion/ocd.zsh: never an error, never a
    # message. Before split_at_ddash: the "--" on the command line is part of what to complete.
    if [ "${1:-}" = __complete ]; then
        shift
        cli_complete "$@" 2>/dev/null || true
        return 0
    fi
    # ocd never cd's, so a relative OCD_HOME would be another one in every directory: project
    # data created inside a project, and mount sources docker takes for volume names.
    case "$OCD_HOME" in
        /*) ;;
        *) die "OCD_HOME must be an absolute path, not '$OCD_HOME'" ;;
    esac
    split_at_ddash "$@"
    # No project directory unless the command takes one, and never one from the environment:
    # commands that work on the current directory rely on it being empty.
    # shellcheck disable=SC2034 # read by locate_project (lib/project.bash)
    OCD_PROJECT_ARG=
    # The words of the command being run, for messages (require_tty).
    OCD_COMMAND=
    # The one global option, only before the command: "ocd -v run". After the command it
    # would be ambiguous with the options that go to the agent after "--".
    case "${OCD_ARGS[0]:-}" in
        -v|--verbose)
            # shellcheck disable=SC2034 # read by is_verbose (lib/common.bash)
            OCD_VERBOSE=1
            OCD_ARGS=(${OCD_ARGS[@]+"${OCD_ARGS[@]:1}"}) ;;
    esac
    case "${OCD_ARGS[0]:-}" in
        -h|--help) usage ;;
        "")
            # Bare "ocd": the status of the project in the current directory and what to do
            # next. It takes no directory: "ocd setup" would be ambiguous with a project
            # directory named "setup". Running the agent is "ocd run".
            if [ "${#OCD_PASSTHROUGH[@]}" -gt 0 ]; then
                die "to pass arguments to the agent use: ocd run -- ${OCD_PASSTHROUGH[*]}"
            fi
            cmd_status
            status_hint ;;
        *)  cli_dispatch "${OCD_ARGS[@]}" ;;
    esac
}
