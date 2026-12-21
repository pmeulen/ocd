# Shared setup and assertions for the ocd bats tests.
#
# Every test gets a private sandbox in $BATS_TEST_TMPDIR:
#   home/              $HOME (with .config/opencode)
#   home/projects/proj the default project directory ($PROJECT), cwd for the test
#   ocdhome/           $OCD_HOME (ocd's state: the secrets enable-lists, config/opencode, config/claude)
#   mock/              state of the fake docker and security tools ($MOCK_DIR)
#   bin/               the only directory on PATH when ocd runs: the mocks plus
#                      symlinks to the real tools ocd needs, so a test can remove
#                      a tool (e.g. "security") to simulate it being absent.

# "run --separate-stderr" (e.g. in status.bats) needs bats 1.5.0; without this declaration bats
# warns (BW02) on every use. The bundled bats in tests/bats is newer.
bats_require_minimum_version 1.5.0

TESTS_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)
OCD_SCRIPT=${OCD_SCRIPT:-$(cd "$TESTS_DIR/.." && pwd -P)/bin/ocd}
OCD_ROOT=$(cd "$(dirname "$OCD_SCRIPT")/.." && pwd -P)

# Source the libraries, in the order bin/ocd does (its "for _lib in" line), for tests that call
# functions directly. OCD_SCRIPT is what bin/ocd sets before sourcing them.
load_libs() {
    local lib libs
    libs=$(sed -n 's/^for _lib in \(.*\); do$/\1/p' "$OCD_ROOT/bin/ocd")
    [ -n "$libs" ] || { echo "test setup: no 'for _lib in' line in bin/ocd" >&2; return 1; }
    for lib in $libs; do
        # shellcheck source=/dev/null
        . "$OCD_ROOT/lib/$lib.bash"
    done
    PATH=$SANDBOX_BIN:$PATH
}

# Real tools ocd and the mocks use.
SANDBOX_TOOLS="git sed tr grep awk basename dirname readlink mkdir mktemp chmod mv rm cat sort touch env cp head tail base64 od find wc"

# Create <dir> with symlinks to the real SANDBOX_TOOLS and the mocks. A process start costs
# milliseconds (much more in a container on macOS), so this resolves the tools and links them
# with one ln, and only once per file (setup_file): building it for each test took ~150ms.
make_sandbox_bin() {
    local dir=$1 t p links=()
    for t in $SANDBOX_TOOLS; do
        p=$(command -v "$t") || { echo "test setup: '$t' not found" >&2; return 1; }
        links+=("$p")
    done
    mkdir -p "$dir" &&
        ln -s "${links[@]}" "$TESTS_DIR/mocks/docker" "$TESTS_DIR/mocks/security" "$TESTS_DIR/mocks/sleep" \
            "$TESTS_DIR/mocks/date" "$TESTS_DIR/mocks/pwd" "$dir/"
}

# Each test gets its own copy of this bin/ (setup_sandbox), as without_tool removes from it.
setup_file() { make_sandbox_bin "$BATS_FILE_TMPDIR/bin"; }

setup_sandbox() {
    local root
    root=$(cd "$BATS_TEST_TMPDIR" && pwd -P)
    # shellcheck disable=SC2034 # used by the .bats files
    SANDBOX_ROOT=$root   # resolved: on macOS $BATS_TEST_TMPDIR is under the /var -> /private/var symlink
    export HOME=$root/home
    export OCD_HOME=$root/ocdhome
    export MOCK_DIR=$root/mock
    SANDBOX_BIN=$root/bin
    PROJECT=$HOME/projects/proj
    mkdir -p "$HOME/.config/opencode" "$OCD_HOME/config/opencode" "$OCD_HOME/config/claude" "$MOCK_DIR" "$PROJECT"

    # Copy the bin/ that setup_file made; build it here if a test file has its own setup_file.
    if [ -d "$BATS_FILE_TMPDIR/bin" ]; then
        cp -RP "$BATS_FILE_TMPDIR/bin" "$SANDBOX_BIN"
    else
        make_sandbox_bin "$SANDBOX_BIN" || return 1
    fi

    # Terminal settings the tests expect to start out unset.
    unset TERM_PROGRAM COLORTERM OCD_IMAGE
    export TERM=xterm-test
    # A fixed timezone, so "ocd run" doesn't pass on the test machine's /etc/localtime.
    export TZ=UTC
    cd "$PROJECT" || return 1
}

setup() { setup_sandbox; }

# Run ocd with only the sandbox on PATH and no terminal (stdin is /dev/null, so is_tty is
# false, whatever bats itself runs in). Output (stdout + stderr) lands in $output.
run_ocd() {
    run /usr/bin/env PATH="$SANDBOX_BIN" "$OCD_SCRIPT" "$@" </dev/null
}

# Like run_ocd, but ocd runs on a pseudo terminal (is_tty is true) and <input> is typed
# into it, e.g. run_ocd_tty 'y\n' stop. Needs python3.
run_ocd_tty() {
    local input=$1
    shift
    run python3 "$BATS_TEST_DIRNAME/pty_run.py" "$input" /usr/bin/env PATH="$SANDBOX_BIN" "$OCD_SCRIPT" "$@"
}

# Copy ocd's installed files (bin, lib, completion, opencode, claude, codex) to <dir> and use that
# copy for run_ocd, e.g. to test the install layout or a missing file.
use_install_copy() {
    local dir=$1
    mkdir -p "$dir"
    cp -R "$OCD_ROOT/bin" "$OCD_ROOT/lib" "$OCD_ROOT/completion" "$OCD_ROOT/opencode" "$OCD_ROOT/claude" \
        "$OCD_ROOT/codex" "$dir/"
    OCD_SCRIPT=$dir/bin/ocd
}

# Remove a tool from the sandbox PATH, e.g. without_tool security.
without_tool() { rm -f "$SANDBOX_BIN/$1"; }

# The project id in the default .ocd written by write_settings.
TEST_ID=0123456789abcdef0123456789abcdef

# Write a .ocd file (default: the id TEST_ID) to $PROJECT or the given dir.
# shellcheck disable=SC2120 # the .bats files pass the arguments; ready_project uses the defaults
write_settings() {
    local dir=${2:-$PROJECT}
    printf '%s\n' "${1:-id=$TEST_ID}" > "$dir/.ocd"
}

# set_project_settings [<content>] [<id>]: write the settings file in the project data of <id>
# (default TEST_ID); the default content is image ocd-img and container ocd-proj.
set_project_settings() {
    local id=${2:-$TEST_ID}
    printf '%s\n' "${1:-image=ocd-img
container=ocd-proj}" > "$OCD_HOME/projects/$id/settings"
}

# Create the data dir of project id <id> (default TEST_ID), recording <path> (default $PROJECT),
# with the default settings (set_project_settings).
# shellcheck disable=SC2120 # the .bats files pass the arguments; ready_project uses the defaults
make_project_data() {
    local id=${1:-$TEST_ID} path=${2:-$PROJECT}
    mkdir -p "$OCD_HOME/projects/$id/data" "$OCD_HOME/projects/$id/state" "$OCD_HOME/projects/$id/cache"
    printf '%s\n' "$path" > "$OCD_HOME/projects/$id/path"
    set_project_settings '' "$id"
}

mock_image()     { echo "$1" >> "$MOCK_DIR/images"; }

# mock_now <days>: the clock of the date mock (tests/mocks/date) <days> days after the build date
# of the mock images (2026-11-20, 00:00 UTC), e.g. mock_now 15 for an image 15 days old.
mock_now() { echo $(( (20777 + $1) * 86400 )) > "$MOCK_DIR/now"; }

# setup_id <agent>: the id steps of "ocd setup" for $PROJECT, as cmd_setup runs them, without the
# questions about the image and the container. Sets SETUP_ID.
setup_id() {
    current_settings "$PROJECT/.ocd"
    setup_claim_id "$PROJECT/.ocd" "$PROJECT"
    setup_project_data "$PROJECT" "$1"
}

# mock_ocd_image <name> [<agent>] [<base>] [<packages>] [<ocd.image>]: an image built by ocd,
# with its labels (default: opencode on debian:stable, no extra packages, ocd.image is <name>).
# Give "-" as <ocd.image> for an image built before that label existed.
mock_ocd_image() {
    local name=$1 agent=${2:-opencode} base=${3:-debian:stable} packages=${4:-} image=${5:-} ref f
    mock_image "$name"
    ref=$name
    case "${ref##*/}" in *:*) ;; *) ref=$ref:latest ;; esac
    [ -f "$MOCK_DIR/ocd_images" ] && grep -q "	$ref\$" "$MOCK_DIR/ocd_images" \
        || printf 'id-%s\t%s\n' "$ref" "$ref" >> "$MOCK_DIR/ocd_images"
    mkdir -p "$MOCK_DIR/labels"
    f=$MOCK_DIR/labels/$(printf '%s' "$ref" | tr '/:@' '___')
    printf '%s\n' ocd.managed=true "ocd.agent=$agent" "ocd.base=$base" \
        "ocd.base.digest=${base%%:*}@sha256:0123456789abcdef0123" \
        created=2026-11-20T10:11:12.123456789Z "ocd.packages=$packages" > "$f"
    case "$image" in
        -) ;;
        '') printf 'ocd.image=%s\n' "$ref" >> "$f" ;;
        *) printf 'ocd.image=%s\n' "$image" >> "$f" ;;
    esac
}
# A running (mock_running) or stopped but kept (mock_exited) container <name>, with labels
# ocd.project=<id> (default TEST_ID: the project's own) and ocd.managed=<managed> (default
# true). Pass "" for a label the container doesn't have.
mock_running()   { printf '%s\t%s\t%s\n' "$1" "${2-$TEST_ID}" "${3-true}" >> "$MOCK_DIR/running"; }
mock_exited()    { printf '%s\t%s\t%s\n' "$1" "${2-$TEST_ID}" "${3-true}" >> "$MOCK_DIR/exited"; }
# After "docker stop", the container stays (being removed) for <n> more "docker inspect" calls.
mock_remove_delay() { echo "$1" > "$MOCK_DIR/remove_delay"; }
mock_keychain()  { printf 'ocd\t%s\t%s\n' "$1" "$2" >> "$MOCK_DIR/keychain"; }
enable_secrets() { printf '%s\n' "$@" >> "$OCD_HOME/secrets.opencode"; }
enable_claude_secrets() { printf '%s\n' "$@" >> "$OCD_HOME/secrets.claude"; }
enable_codex_secrets() { printf '%s\n' "$@" >> "$OCD_HOME/secrets.codex"; }

# A project with valid settings and an existing (opencode) image: ready for "ocd" / "ocd shell".
ready_project() {
    write_settings
    make_project_data
    mock_ocd_image ocd-img
}

# ---- assertions ----------------------------------------------------------------

# Bats fails a test on a failing command the way "set -e" does, so it misses a failing assertion
# that is negated (! cmd), that is followed by && (only the last command of a && list counts),
# or, on bash 3.2, that is a [[ ]] or (( )) other than the test's last command. Write such an
# assertion as "<assertion> || fail <message>", and split a && chain into one assertion per
# line. ShellCheck only warns about the "!" (SC2314).
fail() { printf '%s\n' "$@" >&2; return 1; }

assert_success() {
    # shellcheck disable=SC2154 # status and output are set by bats' "run"
    [ "$status" -eq 0 ] || fail "expected success, got status $status" "output:" "$output"
}

assert_failure() {
    [ "$status" -ne 0 ] || fail "expected failure, got status 0" "output:" "$output"
}

assert_output_contains() {
    [[ $output == *"$1"* ]] || fail "expected output to contain: $1" "output:" "$output"
}

refute_output_contains() {
    [[ $output != *"$1"* ]] || fail "expected output NOT to contain: $1" "output:" "$output"
}

# Print the logged calls of the mocks, one per line, tab separated.
mock_calls() { [ -f "$MOCK_DIR/calls" ] && cat "$MOCK_DIR/calls"; true; }

# Load the arguments of the last mock call starting with the given words
# (e.g. "docker run") into the array CALL, without those words.
last_call() {
    local prefix line found=''
    prefix=$(printf '%s\t' "$@")
    while IFS= read -r line; do
        case "$line	" in "$prefix"*) found=$line ;; esac
    done < <(mock_calls)
    [ -n "$found" ] || fail "no call '$*' found; calls were:" "$(mock_calls)" || return 1
    CALL=()
    local rest=${found#"$prefix"} a
    if [ "$rest" != "$found" ]; then
        IFS=$'\t' read -r -a CALL <<< "$rest"
    fi
}

# True when a mock call starts with the given words.
has_call() {
    local prefix line
    prefix=$(printf '%s\t' "$@")
    while IFS= read -r line; do
        case "$line	" in "$prefix"*) return 0 ;; esac
    done < <(mock_calls)
    return 1
}

assert_called() { has_call "$@" || fail "expected call: $*" "calls were:" "$(mock_calls)"; }
refute_called() { ! has_call "$@" || fail "unexpected call: $*" "calls were:" "$(mock_calls)"; }

# assert_args <arg>...: the arguments appear consecutively in CALL.
assert_args() {
    local want=("$@") n=$# i j ok
    for ((i = 0; i + n <= ${#CALL[@]}; i++)); do
        ok=1
        for ((j = 0; j < n; j++)); do
            [ "${CALL[i+j]}" = "${want[j]}" ] || { ok=0; break; }
        done
        [ "$ok" = 1 ] && return 0
    done
    fail "expected consecutive args: $*" "got: ${CALL[*]}"
}

refute_arg() {
    local a
    for a in "${CALL[@]}"; do
        [ "$a" != "$1" ] || fail "unexpected arg: $1" "got: ${CALL[*]}"
    done
}

# Remove the "ocd: $ <command>" lines (the commands ocd shows before running them)
# from the bats "lines" array, to check the remaining output line by line.
drop_shown_cmds() {
    local l kept=()
    for l in ${lines[@]+"${lines[@]}"}; do
        case "$l" in 'ocd: $ '*) ;; *) kept+=("$l") ;; esac
    done
    lines=(${kept[@]+"${kept[@]}"})
}
