#!/usr/bin/env bats
# Tests command line parsing and dispatch.

load test_helper

@test "help, -h and --help print the usage and succeed" {
    for arg in help -h --help; do
        run_ocd "$arg"
        assert_success
        assert_output_contains "ocd — run a coding agent (opencode, Claude Code or Codex) in a Docker container"
        assert_output_contains "ocd secret list"
    done
}

@test "help shows the documentation in OCD_HOME, with ~ for HOME" {
    run_ocd help
    assert_output_contains "$OCD_HOME/docs/MANUAL.md"
    # shellcheck disable=SC2016 # the help must not show an unexpanded $OCD
    refute_output_contains '$OCD'
    OCD_HOME="$HOME/inst" run_ocd help
    # shellcheck disable=SC2088 # ocd shows HOME as ~
    assert_output_contains "~/inst/docs/SECURITY.md"
}

@test "a relative OCD_HOME is refused, also when it exists in the current directory" {
    mkdir -p "$PROJECT/rel/projects"
    for args in status run help "secret list"; do
        # shellcheck disable=SC2086 # "secret list" is two words
        OCD_HOME=rel run_ocd $args
        [ "$status" -eq 1 ] || fail "ocd $args: $output"
        assert_output_contains "OCD_HOME must be an absolute path, not 'rel'"
    done
    refute_called docker run
}

@test "usage stops at the first blank line of the header comment" {
    run_ocd help
    refute_output_contains "set -euo pipefail"
}

@test "help goes to stdout, without the ocd: prefix" {
    # shellcheck disable=SC2016 # $0 is expanded by the inner bash
    run /usr/bin/env PATH="$SANDBOX_BIN" /bin/bash -c '"$0" help 2>/dev/null' "$OCD_SCRIPT" </dev/null
    assert_success
    assert_output_contains "ocd secret list"
    refute_output_contains "ocd: "
    [[ ${lines[0]} == "ocd — run a coding agent"* ]] || fail "first line: ${lines[0]}"
}

@test "an unknown command is rejected with a hint, not the whole usage" {
    run_ocd sheell
    [ "$status" -eq 1 ]
    assert_output_contains "unknown command or option 'sheell'"
    assert_output_contains "arguments for the agent go after '--', e.g.: ocd run -- --continue"
    assert_output_contains "'ocd help' lists all commands"
    refute_output_contains "ocd — run a coding agent"
}

@test "an unknown command prints nothing on stdout" {
    # shellcheck disable=SC2016 # $0 is expanded by the inner bash
    run /usr/bin/env PATH="$SANDBOX_BIN" /bin/bash -c '"$0" sheell 2>/dev/null' "$OCD_SCRIPT" </dev/null
    [ "$status" -eq 1 ]
    [ -z "$output" ] || fail "stdout: $output"
}

@test "opencode options before -- are rejected" {
    run_ocd -p hi
    [ "$status" -eq 1 ]
    assert_output_contains "unknown command or option '-p'"
}

@test "docker missing from PATH is an error" {
    without_tool docker
    ready_project
    run_ocd run
    [ "$status" -eq 1 ]
    assert_output_contains "docker is not available"
}

@test "a docker daemon that is not running is an error with docker's reason, before anything else" {
    ready_project
    touch "$MOCK_DIR/daemon_down"
    for cmd in run shell stop setup "image list" "image build" "image rebuild"; do
        # shellcheck disable=SC2086 # "image list" is two words
        run_ocd $cmd
        [ "$status" -eq 1 ]
        assert_output_contains "docker failed (exit status 1):"
        assert_output_contains "ocd:   Cannot connect to the Docker daemon"
        assert_output_contains "the docker daemon is not available; start (or unpause) Docker Desktop or your docker engine"
        refute_output_contains "not found"
    done
}

@test "-v before the command shows the failures ocd handles; after it, it is rejected" {
    write_settings
    make_project_data
    run_ocd -v status
    assert_success
    assert_output_contains "docker failed (exit status 1) (handled by ocd):"
    run_ocd status
    refute_output_contains "handled by ocd"
    run_ocd --verbose
    assert_output_contains "handled by ocd"
    run_ocd status -v
    assert_failure
}

@test "-v shows where an error came from: the functions that were running, innermost first" {
    run_ocd -v image rebuild nope
    assert_failure
    assert_output_contains "image 'nope' not found"
    # The function that died, then its callers, up to main.
    [[ $output == *"  at require_ocd_image (lib/image.bash:"*"  at cmd_image_rebuild (lib/cmd_image.bash:"*"  at main (lib/cli.bash:"* ]] \
        || fail "$output"
    run_ocd image rebuild nope
    assert_failure
    refute_output_contains "  at "
}

@test "setup, stop and status take only a project directory" {
    local cmd
    for cmd in setup stop status; do
        run_ocd $cmd a b
        [ "$status" -eq 1 ] || fail "accepted: ocd $cmd a b"
        assert_output_contains "'ocd $cmd' takes at most one argument: the project directory"
        run_ocd $cmd -- extra
        [ "$status" -eq 1 ] || fail "accepted: ocd $cmd -- extra"
        assert_output_contains "'ocd $cmd' takes no arguments after '--'"
        run_ocd $cmd -x
        [ "$status" -eq 1 ] || fail "accepted: ocd $cmd -x"
        assert_output_contains "'ocd $cmd' takes no option '-x'"
    done
}

@test "a project directory that does not exist is rejected" {
    local cmd
    for cmd in run shell stop setup status; do
        run_ocd $cmd nope
        [ "$status" -eq 1 ] || fail "accepted: ocd $cmd nope"
        assert_output_contains "nope is not a directory"
    done
    refute_called docker run
    refute_called docker build
}

@test "bare ocd with arguments after -- points to ocd run" {
    ready_project
    run_ocd -- -p hi
    [ "$status" -eq 1 ]
    assert_output_contains "to pass arguments to the agent use: ocd run -- -p hi"
    refute_called docker run
}

@test "setup needs a terminal" {
    run_ocd setup < /dev/null
    [ "$status" -eq 1 ]
    assert_output_contains "'ocd setup' needs an interactive terminal"
}

@test "everything after -- is passed to opencode untouched" {
    ready_project
    run_ocd run -- -p "fix the test" -- --literal
    assert_success
    last_call docker run
    n=${#CALL[@]}
    [ "${CALL[n-5]}" = ocd-img ]
    [ "${CALL[n-4]}" = -p ]
    [ "${CALL[n-3]}" = "fix the test" ]
    [ "${CALL[n-2]}" = -- ]
    [ "${CALL[n-1]}" = --literal ]
}

@test "shell passes the args after -- to bash" {
    ready_project
    run_ocd shell -- -c "echo hi"
    assert_success
    last_call docker run
    n=${#CALL[@]}
    [ "${CALL[n-3]}" = ocd-img ]
    [ "${CALL[n-2]}" = -c ]
    [ "${CALL[n-1]}" = "echo hi" ]
}

@test "args for the underlying tool before -- are rejected with a hint" {
    ready_project
    local cmd
    for cmd in run shell; do
        run_ocd $cmd --no-cache
        [ "$status" -eq 1 ] || fail "accepted: ocd $cmd --no-cache"
        assert_output_contains "'ocd $cmd' takes no options before '--'"
        assert_output_contains "e.g.: ocd $cmd -- --no-cache"
    done
    run_ocd shell -c -- "echo hi"
    [ "$status" -eq 1 ]
    refute_called docker run
    refute_called docker build
    refute_called docker pull
}

@test "secret takes no args after --" {
    run_ocd secret list -- extra
    [ "$status" -eq 1 ]
    assert_output_contains "'ocd secret list' takes no arguments after '--'"
    run_ocd secret -- list
    [ "$status" -eq 1 ]
}

@test "help works without docker" {
    without_tool docker
    run_ocd help
    assert_success
}

# ---- the command table (CLI_COMMANDS) ------------------------------------------

@test "every command in CLI_COMMANDS has its function, and every kind of argument is defined" {
    load_libs
    local row words spec desc kind
    for row in "${CLI_COMMANDS[@]}"; do
        IFS='|' read -r words spec desc <<< "$row"
        [ -n "$desc" ] || fail "no description for '$words'"
        declare -F "cmd_${words// /_}" >/dev/null || fail "no cmd_${words// /_} for '$words'"
        cli_spec "$spec"
        for kind in ${SPEC_KINDS[@]+"${SPEC_KINDS[@]}"}; do
            ( cli_kind "$kind" ) >/dev/null 2>&1 || fail "'$words': unknown kind '$kind'"
            declare -F "cli_check_$kind" >/dev/null || fail "no cli_check_$kind"
        done
    done
}

@test "help lists every command with its arguments" {
    run_ocd help
    assert_success
    assert_output_contains "ocd image rebuild [<image>] [--packages <list>] [-- args for docker build]"
    assert_output_contains "ocd secret enable [--agent <agent>] <ENV_VAR>"
    assert_output_contains "ocd run [<dir>] [-- args for the agent]"
    refute_output_contains "<commands:"
}

@test "ls is list, for every list command" {
    run_ocd image ls
    assert_success
    run_ocd project ls
    assert_success
    run_ocd secret ls
    assert_success
    assert_output_contains "ENV VAR"
}

@test "an option is given once, with its value as the next argument or after =" {
    mock_ocd_image ocd-x
    run_ocd image rebuild ocd-x --packages jq --packages=curl
    assert_failure
    assert_output_contains "--packages is given more than once"
    run_ocd image rebuild --packages=jq ocd-x
    assert_success
    last_call docker build
    assert_args --label ocd.packages=jq
}

@test "a flag is given once, without a value, in any order with the other arguments" {
    run_ocd help
    assert_output_contains "ocd shell [<dir>] [--root] [--privileged] [-- args for bash]"
    run_ocd shell --root=yes
    assert_failure
    assert_output_contains "--root takes no value; usage: ocd shell [<dir>] [--root]"
    run_ocd shell --root --root
    assert_failure
    assert_output_contains "--root is given more than once"
}

@test "a flag reaches the command as one word, y or n" {
    load_libs
    cmd_shell() { printf '<%s>' "$@"; }
    # shellcheck disable=SC2034 # read by cli_call
    OCD_PASSTHROUGH=()
    run cli_call shell "[dir] --root --privileged -- bash" --root
    [ "$output" = "<y><n>" ] || fail "$output"
    run cli_call shell "[dir] --root --privileged -- bash" --privileged somedir --root
    [ "$output" = "<y><y>" ] || fail "$output"
    run cli_call shell "[dir] --root --privileged -- bash"
    [ "$output" = "<n><n>" ] || fail "$output"
}

@test "a command group without a subcommand lists its commands" {
    run_ocd image
    assert_failure
    assert_output_contains "usage:"
    assert_output_contains "ocd image list"
    refute_output_contains "ocd secret"
}
