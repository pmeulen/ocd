# Common helpers and settings for ocd. Sourced by bin/ocd; bash 3.2 compatible.
# Library files only define constants and functions: nothing runs when they are sourced.

OCD_HOME="${OCD_HOME:-$HOME/.ocd}" # Where ocd keeps the user's state (enabled secrets, ...)

# The settings below are read by the other lib files and install.sh. ShellCheck checks each
# file on its own, so it sees them as unused here; the directive covers only this group.
# shellcheck disable=SC2034
{
OCD_PROJECTS_DIR="$OCD_HOME/projects" # per-project agent data (sessions, history), one dir per project id
DEFAULT_BASE="debian:stable"
OCD_LABEL=ocd.managed=true # on every image and container ocd creates, so prune can find them
# The user the container runs as: created by the Dockerfiles, always a new one with a group of
# its own (never a user the base image has, which may be allowed to sudo). Its uid is whatever
# useradd picked; Docker Desktop presents the bind mounts as owned by the container user.
OCD_USER=ocd
# Home directory of the container user (created in the image)
OCD_CONTAINER_HOME=/home/ocd
}

# Everything ocd says goes to stderr with an "ocd: " prefix, to tell it apart from the
# output of the commands ocd runs (and to keep stdout clean for e.g. "ocd secret list").
# The prefix is dimmed; the text after it is colored separately.
# Colors are off when stderr is not a terminal or NO_COLOR is set (https://no-color.org).
# A function so tests can replace it.
use_color() { [ -z "${NO_COLOR:-}" ] && [ -t 2 ]; }

# emit_raw <sgr-code> <text>: print a dim "ocd: " and <text> in the given color, without newline.
# An empty code means no color for the text (status, info and questions keep the terminal's normal color).
emit_raw() {
    local prefix='ocd: ' pre='' post=''
    if use_color; then
        prefix=$'\033[2mocd: \033[0m'
        if [ -n "$1" ]; then
            pre=$'\033['"$1"m
            post=$'\033[0m'
        fi
    fi
    printf '%s%s%s%s' "$prefix" "$pre" "$2" "$post" >&2
}
emit() { emit_raw "$1" "$2"; echo >&2; }

log() { emit "" "$*"; }          # status, info: the terminal's normal color
die() { emit 31 "$*"; print_stack 1; exit 1; }  # errors: red
warn() { emit 33 "warning: $*"; } # warnings: yellow
# Something the user should act on that is not a problem with the command they ran (e.g. an image
# that is due for a rebuild): bold cyan, to stand out from the log without reading as a warning.
notice() { emit "1;36" "$*"; }

# print_stack <skip>: with "ocd -v", where an error came from: the functions that were running,
# innermost first, each with the file and line it was at. <skip> is the number of error helpers
# to leave out (die: 1), so the first line is the function that failed. The whole chain rather
# than only the caller: many dies are in small checks (require_ocd_image, agent_call), and the
# message already names the check; the interesting part is who called it.
# FUNCNAME[i] is at line BASH_LINENO[i-1] of BASH_SOURCE[i]. The last frame of a script is its
# top level (bash calls it "main"), which only calls ocd's main: left out ("bash -c" has no such
# frame). In a $(...) subshell these arrays still hold the stack of the parent, so a die there
# is shown the same way.
print_stack() {
    local i=$(( $1 + 1 )) last=${#FUNCNAME[@]} file
    is_verbose || return 0
    if [ "${FUNCNAME[last - 1]}" = main ]; then last=$((last - 1)); fi
    while [ "$i" -lt "$last" ]; do
        # Empty for a function defined outside a file (bash -c, a test): it must not fail inside die.
        file=${BASH_SOURCE[i]:-?}
        if [ -n "${OCD_ROOT:-}" ]; then file=${file#"$OCD_ROOT"/}; fi
        emit 2 "  at ${FUNCNAME[i]} ($file:${BASH_LINENO[i - 1]})"
        i=$((i + 1))
    done
}

# requires_globals <name>...: die when a global the calling function depends on was never set,
# i.e. its setter wasn't called first. Functions return results in globals (bash 3.2 has no
# namerefs), so this is how a function states which setter must run before it; grep for it to
# see the dependencies. Checks "set", not "non-empty": empty can be a valid value (e.g. an
# empty PROJECT_ID makes container_owner match nothing, an empty array lists nothing).
requires_globals() {
    local v
    for v in "$@"; do
        [ -z "${!v+x}" ] || continue
        # bash 3.2 takes an empty array for unset above; declare -p still shows it was assigned.
        case $(declare -p "$v" 2>/dev/null) in
            "declare -a"*) continue ;;
        esac
        die "internal error: ${FUNCNAME[1]} needs $v; call its setter first"
    done
}

# Print <arg>... as a shell command line that can be copied and pasted: arguments
# with characters the shell would interpret are single-quoted.
quote_cmd() {
    local a out='' sep='' sq="'" esc="'\\''"
    for a in "$@"; do
        case "$a" in
            "") a="''" ;;
            *[!A-Za-z0-9_./:=@%+,-]*) a="'${a//$sq/$esc}'" ;;
        esac
        out="$out$sep$a"
        sep=' '
    done
    printf '%s' "$out"
}

# Show the command <arg>... that ocd is about to run, so the user can follow along.
show_cmd() { emit 2 "\$ $(quote_cmd "$@")"; } # dim: less prominent than ocd's own messages

# "ocd -v" / OCD_VERBOSE=1 (anything but empty or 0): also report the failures that ocd expects.
is_verbose() { [ -n "${OCD_VERBOSE:-}" ] && [ "$OCD_VERBOSE" != 0 ]; }

# Show, then run, a command. docker, security, and the commands that create, copy or remove the
# user's files and directories (mkdir, cp, rm) go through one of these, so nothing happens without
# being shown. Not shown: text tools (sed, tr, od, head) and the steps of a file write that ocd
# logs as a whole ("wrote <file>"), e.g. the mktemp, chmod and mv of write_settings_file.
#
# How a failure is reported depends on what it means:
#   run_cmd     the command's output (stderr included) goes to the terminal as it runs
#   run_checked a failure is an error: its stderr and exit status are shown (as a warning),
#               and the caller usually dies with what ocd was trying to do
#   run_quiet   a failure is an expected answer that ocd handles itself ("is there an image
#   run_noerr   named x?"): it is not shown, except with "ocd -v". run_quiet also hides
#               stdout (only the exit status matters); run_noerr passes it on to be captured
#   run_expect  for tools that have an exit status for the expected answer: only that status
#               is handled as with run_noerr; any other failure is reported as with run_checked
run_cmd()     { show_cmd "$@"; "$@"; }
run_checked() { show_cmd "$@"; run_reporting none "$@"; }
run_quiet() {
    show_cmd "$@"
    if is_verbose; then run_reporting any "$@" >/dev/null; else "$@" >/dev/null 2>&1; fi
}
run_noerr() {
    show_cmd "$@"
    if is_verbose; then run_reporting any "$@"; else "$@" 2>/dev/null; fi
}
# run_expect <status> <cmd>...: e.g. 44 for "security find-generic-password" of a missing item.
# Returns the command's own status, so the caller can tell the expected answer from an error.
run_expect() {
    local expected=$1
    shift
    show_cmd "$@"
    run_reporting "$expected" "$@"
}
exec_cmd()  { show_cmd "$@"; exec "$@"; }

# run_reporting <expected> <cmd>...: run <cmd> with its stdout passed on and its stderr
# captured. A failure with the <expected> exit status ("any": all of them, "none": none) is
# an answer, only reported with "ocd -v"; any other failure is reported as an error. On
# success the stderr is dropped, as in run_noerr. The stderr is captured in a variable
# rather than a temp file: fd 3 carries stdout past the inner $(...) to wherever our stdout
# goes (often a caller's $(...)).
# The stderr shows only after the command exits, so this is for short, non-interactive
# commands; anything with progress output or prompts goes through run_cmd.
run_reporting() {
    local expected=$1 err status=0
    shift
    { err=$("$@" 2>&1 1>&3 3>&-); } 3>&1 || status=$?
    if [ "$status" -eq 0 ]; then
        return 0
    elif [ "$expected" = any ] || [ "$status" = "$expected" ]; then
        if is_verbose; then report_failure "" " (handled by ocd)" "$status" "$err" "$1"; fi
    else
        report_failure 33 "" "$status" "$err" "$1"
    fi
    return "$status"
}

# report_failure <sgr-code> <note> <status> <stderr> <cmd>: "<cmd> failed (exit status N)<note>",
# then the non-empty lines of <stderr>, indented.
report_failure() {
    local color=$1 note=$2 status=$3 err=$4 cmd=$5 line
    if [ -n "$err" ]; then note="$note:"; fi
    emit "$color" "$cmd failed (exit status $status)$note"
    while IFS= read -r line; do
        if [ -n "$line" ]; then emit "$color" "  $line"; fi
    done <<< "$err"
}

# True when stdin is a terminal. A function so tests can replace it.
is_tty() { [ -t 0 ]; }

# require_tty [<why>]: die unless stdin is a terminal, for the commands that ask questions.
# <why> defaults to "needs an interactive terminal". OCD_COMMAND is set by main (lib/cli.bash).
require_tty() {
    is_tty || die "'ocd${OCD_COMMAND:+ $OCD_COMMAND}' ${1:-needs an interactive terminal}; run it in your terminal"
}

# The cheapest call that needs the docker daemon: "docker version" fails when it can't
# reach it (and only prints the client's version).
DOCKER_PING=(docker version --format '{{.Server.Version}}')

# docker_state [checked]: print whether docker can be used: ok, missing (not on PATH) or down
# (its daemon can't be reached). Checked up front because the probes that follow can't tell
# "daemon down" from "no": image_info would report a missing image, container_owner no
# container. With "checked" the ping's error is shown, for the commands that fail on it.
docker_state() {
    command -v docker >/dev/null 2>&1 || { printf missing; return 0; }
    if [ "${1:-}" = checked ]; then
        run_checked "${DOCKER_PING[@]}" >/dev/null || { printf down; return 0; }
    else
        run_quiet "${DOCKER_PING[@]}" || { printf down; return 0; }
    fi
    printf ok
}

# Fail when docker can't be used (docker_state).
require_docker() {
    case $(docker_state checked) in
        missing) die "docker is not available (not installed or not on PATH)" ;;
        down)    die "the docker daemon is not available; start (or unpause) Docker Desktop or your docker engine" ;;
    esac
}

# physical_dir <dir>: print <dir> as an absolute path, with symlinks resolved and every component
# spelled as it is on disk. Use it for every path that is compared (the refused directories, the
# path recorded for a project's data): macOS filesystems are usually case-insensitive, so
# "cd /users/me" works, and bash's own "pwd -P" prints it as typed: it resolves the symlinks
# itself, from the path it was given. /users/me then doesn't compare equal to $HOME (/Users/me),
# and the home directory would not be refused. The pwd tool asks the kernel (getcwd), which
# gives the names on disk; "env" runs that tool rather than bash's builtin.
# CDPATH is cleared: with it, "cd proj" may go to a "proj" elsewhere, and prints where it went.
physical_dir() { (CDPATH='' cd -- "$1" && env pwd -P); }

# path_within <path> <dir>: true when <path> is <dir> or inside it. Both without a trailing
# '/' (except "/" itself); the '/' added here keeps a common prefix (~/.ocd-other) from matching.
# "/" is handled apart: bash 5.2 doesn't match an empty quoted string followed by /* in a case
# pattern (3.2 does).
path_within() {
    local dir=${2%/}
    [ -n "$dir" ] || return 0
    case "${1%/}/" in
        "$dir"/*) return 0 ;;
    esac
    return 1
}

# Print <string> without leading and trailing whitespace.
trim() {
    local s=$1
    s=${s#"${s%%[![:space:]]*}"}
    s=${s%"${s##*[![:space:]]}"}
    printf '%s' "$s"
}

# Image references: registry/path:tag@digest, never starting with '-' (a docker option).
valid_image_name() { [[ $1 =~ ^[A-Za-z0-9][A-Za-z0-9._/:@-]*$ ]]; }

# Extra packages for an image: space separated names for the base's package manager, with
# optional version or repository (pkg=1.2, pkg@edge). Empty is valid. They end up unquoted in
# the Dockerfile's install command, so this is also what keeps shell syntax out of it.
# Split with read -a, not an unquoted $1: that would also expand globs, so "lib*" could be
# checked as some file name here and still reach the Dockerfile as "lib*".
valid_packages() {
    local p words=()
    read -r -a words <<< "$1"
    for p in ${words[@]+"${words[@]}"}; do
        [[ $p =~ ^[A-Za-z0-9][A-Za-z0-9._+:=@~-]*$ ]] || return 1
    done
}

# normalize_packages <list>: the words of <list> separated by single spaces, as stored in the
# ocd.packages label (so comparing two lists compares their words).
normalize_packages() {
    local words=()
    read -r -a words <<< "$1"
    printf '%s' "${words[*]+"${words[*]}"}"
}

# Container names as docker accepts them, but at least 3 characters (docker accepts 1): a
# one- or two-character name is more likely a typo at the setup prompt than a choice.
valid_container_name() { [[ $1 =~ ^[a-zA-Z0-9][a-zA-Z0-9_.-]{2,}$ ]]; }

# Project ids: 32 lowercase hex characters (128 random bits). Checked strictly
# because the id comes from the agent-writable .ocd and becomes part of a host path.
valid_project_id() { [[ $1 =~ ^[0-9a-f]{32}$ ]]; }

# Print a new random project id. The id is the only thing that ties a project to its
# data in $OCD_PROJECTS_DIR, so it must be unguessable: an agent that could guess
# another project's id could write it into its own .ocd and get that project's history.
new_project_id() {
    local id
    id=$(od -An -N16 -tx1 /dev/urandom | tr -d ' \n')
    valid_project_id "$id" || die "could not generate a project id from /dev/urandom"
    printf '%s' "$id"
}

# Turn an arbitrary string into a lowercase, docker-name-safe fragment:
# "debian:stable" -> "debian-stable", "Some_Project" -> "some-project"
sanitize_name() {
    printf '%s' "$1" \
        | tr '[:upper:]' '[:lower:]' \
        | sed -e 's/[^a-z0-9.-]/-/g' -e 's/--*/-/g' -e 's/^-*//' -e 's/-*$//'
}

# read_reply: read a line from the terminal into REPLY.
read_reply() { IFS= read -r REPLY || die "could not read input from the terminal"; }

# ask <prompt> <default>: read a line from the terminal into REPLY; empty input takes the default.
ask() {
    local prompt=$1 default=$2
    while true; do
        if [ -n "$default" ]; then emit_raw "" "$prompt [$default]: "; else emit_raw "" "$prompt: "; fi
        read_reply
        REPLY=${REPLY:-$default}
        if [ -z "$REPLY" ]; then
            log "a value is required"
            continue
        fi
        return 0
    done
}

# ask_optional <prompt>: like ask, without a default, and Enter (an empty REPLY) is an answer.
ask_optional() {
    emit_raw "" "$1: "
    read_reply
}

# ask_yes_no <prompt> <y|n>: return 0 for yes, 1 for no.
ask_yes_no() {
    local prompt=$1 default=$2
    while true; do
        if [ "$default" = y ]; then emit_raw "" "$prompt [Y/n]: "; else emit_raw "" "$prompt [y/N]: "; fi
        read_reply
        case $(printf '%s' "${REPLY:-$default}" | tr '[:upper:]' '[:lower:]') in
            y|yes) return 0 ;;
            n|no)  return 1 ;;
            *)     log "please answer 'y' or 'n'" ;;
        esac
    done
}

# choose_from <prompt> <default> <choice>...: list the choices, numbered from 1, and ask for
# one by its number until the answer is one of them; Enter takes the number <default>.
# Sets: REPLY (the number of the choice)
choose_from() {
    local prompt=$1 default=$2 c n=0
    shift 2
    for c in "$@"; do
        n=$((n + 1))
        log "  $n) $c"
    done
    while true; do
        ask "$prompt" "$default"
        case "$REPLY" in
            *[!0-9]*|0*) ;;
            *) [ "$REPLY" -gt "$n" ] || return 0 ;;
        esac
        log "'$REPLY' is not one of the choices"
    done
}

# epoch_day <date>: the number of days from 1970-01-01 to <date>, a date as docker reports it
# (2026-11-20T10:11:12.123Z; only the YYYY-MM-DD at the start is read). Returns 1 when <date>
# doesn't start with a date.
# Arithmetic rather than "date": BSD date (macOS) and busybox/GNU date share no option to parse a
# date. This is the days-from-civil algorithm (Howard Hinnant): the year is counted from March,
# so the leap day is the last day of the year, and a 400-year era always has 146097 days.
epoch_day() {
    local y m d era yoe doy doe
    [[ $1 =~ ^([0-9]{4})-([0-9]{2})-([0-9]{2}) ]] || return 1
    # 10#: a field such as 08 would otherwise be read as an (invalid) octal number.
    y=$((10#${BASH_REMATCH[1]}))
    m=$((10#${BASH_REMATCH[2]}))
    d=$((10#${BASH_REMATCH[3]}))
    if [ "$m" -le 2 ]; then y=$((y - 1)); fi
    era=$((y / 400))
    yoe=$((y - (era * 400)))
    # The day of the year counted from March 1st (153 days per 5 months).
    doy=$(( (((153 * ((m + 9) % 12)) + 2) / 5) + (d - 1) ))
    doe=$(( (yoe * 365) + (yoe / 4) - (yoe / 100) + doy ))
    # 719468: the days from 0000-03-01 to 1970-01-01.
    printf '%s' $(( (era * 146097) + doe - 719468 ))
}

# plural <n> <word>: "1 project", "2 projects".
plural() { if [ "$1" = 1 ]; then printf '1 %s' "$2"; else printf '%s %ss' "$1" "$2"; fi; }
