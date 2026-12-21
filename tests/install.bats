#!/usr/bin/env bats
# Tests that bin/ocd finds its lib/ and opencode/ directories, however it is started.

load test_helper

setup() {
    setup_sandbox
    use_install_copy "$SANDBOX_ROOT/install"
    mock_ocd_image ocd-img
}

# "ocd image rebuild" builds from the agent's directory in the installation that runs.
build_context_should_be() {
    last_call docker build
    [ "${CALL[${#CALL[@]}-1]}" = "$1" ] || fail "context: ${CALL[${#CALL[@]}-1]}, expected: $1"
}

@test "started by its path in the installation" {
    run_ocd image rebuild ocd-img
    assert_success
    build_context_should_be "$SANDBOX_ROOT/install/opencode"
}

@test "started through an absolute symlink to bin/ocd" {
    mkdir -p "$SANDBOX_ROOT/usr/bin"
    ln -s "$SANDBOX_ROOT/install/bin/ocd" "$SANDBOX_ROOT/usr/bin/ocd"
    OCD_SCRIPT=$SANDBOX_ROOT/usr/bin/ocd
    run_ocd image rebuild ocd-img
    assert_success
    build_context_should_be "$SANDBOX_ROOT/install/opencode"
}

@test "started through a chain of relative symlinks" {
    mkdir -p "$SANDBOX_ROOT/a" "$SANDBOX_ROOT/b"
    ln -s ../install/bin/ocd "$SANDBOX_ROOT/a/ocd"
    ln -s ../a/ocd "$SANDBOX_ROOT/b/ocd"
    OCD_SCRIPT=$SANDBOX_ROOT/b/ocd
    run_ocd image rebuild ocd-img
    assert_success
    build_context_should_be "$SANDBOX_ROOT/install/opencode"
}

@test "started through a symlinked installation directory (like ~/.ocd -> repo)" {
    ln -s "$SANDBOX_ROOT/install" "$SANDBOX_ROOT/dot-ocd"
    OCD_SCRIPT=$SANDBOX_ROOT/dot-ocd/bin/ocd
    run_ocd image rebuild ocd-img
    assert_success
    build_context_should_be "$SANDBOX_ROOT/install/opencode"
}

@test "usage is read from bin/ocd when started through a symlink" {
    mkdir -p "$SANDBOX_ROOT/usr/bin"
    ln -s "$SANDBOX_ROOT/install/bin/ocd" "$SANDBOX_ROOT/usr/bin/ocd"
    # shellcheck disable=SC2034 # read by run_ocd (test_helper.bash)
    OCD_SCRIPT=$SANDBOX_ROOT/usr/bin/ocd
    run_ocd help
    assert_success
    assert_output_contains "ocd — run a coding agent (opencode, Claude Code or Codex) in a Docker container"
}

@test "a missing lib file is an error" {
    rm "$SANDBOX_ROOT/install/lib/secrets.bash"
    run_ocd image rebuild ocd-img
    assert_failure
    assert_output_contains "secrets.bash"
}
