#!/usr/bin/env bats
# Tests ocd status [<dir>] and bare ocd (status plus a hint for what to do next).

load test_helper

# Only the status lines ocd prints to stdout (the messages and shown commands go to stderr).
status_stdout() {
    run --separate-stderr /usr/bin/env PATH="$SANDBOX_BIN" "$OCD_SCRIPT" "$@" </dev/null
}

@test "status without .ocd" {
    status_stdout status
    assert_success
    [ "$output" = "project:   $PROJECT
settings:  none (no .ocd)" ] || fail "got: $output"
}

@test "status with an invalid .ocd gives the reason" {
    write_settings "id=nope"
    status_stdout status
    assert_success
    [ "${lines[1]}" = "settings:  invalid: $PROJECT/.ocd: invalid id 'nope' (expected 32 hex characters)" ] \
        || fail "got: ${lines[1]}"
    [ "${#lines[@]}" -eq 2 ]
}

@test "status with a symlinked .ocd says it is invalid" {
    write_settings "" "$HOME"
    ln -s "$HOME/.ocd" "$PROJECT/.ocd"
    status_stdout status
    assert_success
    [ "${lines[1]}" = "settings:  invalid: $PROJECT/.ocd is a symlink; refusing to read it" ] \
        || fail "got: ${lines[1]}"
}

@test "status of a project whose image does not exist" {
    write_settings
    make_project_data
    status_stdout status
    assert_success
    [ "$output" = "project:   $PROJECT
settings:  $OCD_HOME/projects/$TEST_ID/settings
image:     ocd-img, not found
container: ocd-proj, not running" ] || fail "got: $output"
}

@test "status of a built project with a running container shows the image's agent and base" {
    ready_project
    mock_running ocd-proj
    status_stdout status
    assert_success
    [ "$output" = "project:   $PROJECT
settings:  $OCD_HOME/projects/$TEST_ID/settings
image:     ocd-img, built 2026-11-20 10:11
agent:     opencode
base:      debian:stable, sha256:0123456789ab
container: ocd-proj, running" ] || fail "got: $output"
}

@test "status shows the extra packages of the image" {
    write_settings
    make_project_data
    mock_ocd_image ocd-img opencode debian:stable "shellcheck jq"
    run_ocd status
    assert_success
    assert_output_contains "packages:  shellcheck jq"
}

@test "status of an image that ocd did not build" {
    write_settings
    make_project_data
    mock_image ocd-img
    status_stdout status
    assert_success
    [ "${lines[2]}" = "image:     ocd-img, not an ocd image" ] || fail "${lines[2]}"
}

@test "status shows the image of OCD_IMAGE, as run would use it" {
    ready_project
    mock_ocd_image other claude
    OCD_IMAGE=other status_stdout status
    assert_success
    [ "${lines[2]}" = "image:     other, built 2026-11-20 10:11" ] || fail "${lines[2]}"
    [ "${lines[3]}" = "agent:     claude" ]
}

@test "status shows the docker probes on stderr" {
    ready_project
    run_ocd status
    assert_output_contains "ocd: \$ docker image inspect --format"
    assert_output_contains "ocd: \$ docker inspect"
}

@test "status without docker still reports the settings" {
    write_settings
    make_project_data
    without_tool docker
    status_stdout status
    assert_success
    [ "${lines[2]}" = "image:     ocd-img, unknown (docker not available)" ]
    [ "${lines[3]}" = "container: ocd-proj, unknown (docker not available)" ]
}

@test "status with the docker daemon down says so, rather than that the image is missing" {
    ready_project
    touch "$MOCK_DIR/daemon_down"
    status_stdout status
    assert_success
    [ "${lines[2]}" = "image:     ocd-img, unknown (docker not running)" ]
    [ "${lines[3]}" = "container: ocd-proj, unknown (docker not running)" ]
}

@test "bare ocd with the docker daemon down hints to start it" {
    ready_project
    touch "$MOCK_DIR/daemon_down"
    run_ocd
    assert_success
    assert_output_contains "next: start (or unpause) Docker Desktop or your docker engine, then run 'ocd' again"
}

@test "status <dir> works from another directory, also with a relative path" {
    ready_project
    cd "$HOME"
    status_stdout status projects/proj
    assert_success
    [ "${lines[0]}" = "project:   $PROJECT" ]
    [ "${lines[2]}" = "image:     ocd-img, built 2026-11-20 10:11" ]
}

@test "status refuses the home directory" {
    run_ocd status "$HOME"
    [ "$status" -eq 1 ]
    assert_output_contains "$HOME can't be a project directory"
}

@test "status does not run, build or create anything" {
    write_settings
    run_ocd status
    refute_called docker run
    refute_called docker build
    [ ! -e "$OCD_HOME/projects" ]
}

# ---- bare ocd ------------------------------------------------------------------

@test "bare ocd without .ocd: status, then hint setup" {
    run_ocd
    assert_success
    assert_output_contains "settings:  none (no .ocd)"
    assert_output_contains "next: ocd setup"
    assert_output_contains "'ocd help' lists all commands"
    refute_called docker run
}

@test "bare ocd with an invalid .ocd hints setup" {
    write_settings "garbage"
    run_ocd
    assert_success
    assert_output_contains "next: ocd setup"
}

@test "bare ocd without the image hints setup: there is nothing to build it from" {
    write_settings
    make_project_data
    run_ocd
    assert_success
    assert_output_contains "image:     ocd-img, not found"
    assert_output_contains "next: ocd setup (to choose or build an image)"
}

@test "bare ocd without docker hints to install it" {
    write_settings
    make_project_data
    without_tool docker
    run_ocd
    assert_success
    assert_output_contains "next: install Docker Desktop ('docker' is not on your PATH), then run 'ocd' again"
}

@test "bare ocd with a built image hints run, and does not run it" {
    ready_project
    run_ocd
    assert_success
    assert_output_contains "next: ocd run"
    refute_called docker run
}

@test "bare ocd with a running container hints shell or stop" {
    ready_project
    mock_running ocd-proj
    run_ocd
    assert_success
    assert_output_contains "next: ocd shell (or ocd stop)"
}

@test "status and bare ocd say when the container name is another container's" {
    ready_project
    mock_running ocd-proj fedcba9876543210fedcba9876543210
    status_stdout status
    assert_success
    [ "${lines[${#lines[@]}-1]}" = "container: ocd-proj, used by a container that is not this project's" ] \
        || fail "got: $output"
    run_ocd
    assert_success
    assert_output_contains "next: ocd setup (to choose another container name)"
}

@test "bare ocd hints go to stderr, status to stdout" {
    status_stdout
    assert_success
    [[ $stderr == *"next: ocd setup"* ]] || fail "stderr: $stderr"
    [[ $output != *"next:"* ]] || fail "stdout: $output"
}

@test "status reminds to rebuild an image older than 14 days, on stderr after the report" {
    ready_project
    mock_now 20
    status_stdout status
    assert_success
    [ "${lines[2]}" = "image:     ocd-img, built 2026-11-20 10:11" ] || fail "${lines[2]}"
    [[ $output != *"was built"* ]] || fail "the notice is on stdout: $output"
    [[ $stderr == *"ocd: image 'ocd-img' was built 20 days ago; to update the agent and the other software in it:
ocd:   ocd image rebuild ocd-img"* ]] || fail "$stderr"
}

@test "status has no rebuild reminder for a recent image, nor without docker or an image" {
    ready_project
    run_ocd status
    assert_success
    refute_output_contains "was built"
    mock_now 20
    touch "$MOCK_DIR/daemon_down"
    run_ocd status
    assert_success
    refute_output_contains "was built"
    rm "$MOCK_DIR/daemon_down"
    set_project_settings "image=nope
container=ocd-proj"
    run_ocd status
    assert_success
    refute_output_contains "was built"
}

@test "bare ocd shows the rebuild reminder too" {
    ready_project
    mock_now 20
    run_ocd
    assert_success
    assert_output_contains "ocd:   ocd image rebuild ocd-img"
    assert_output_contains "next: ocd run"
}
