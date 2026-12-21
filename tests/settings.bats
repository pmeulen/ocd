#!/usr/bin/env bats
# Tests parsing and validation of a project's two settings files: .ocd in the project, with only
# the id, and the settings (image, container) in its project data, where the agent can't reach.
# "ocd run" is used as the probe: it reads the settings and passes them to docker run.

load test_helper

setup() {
    setup_sandbox
    make_project_data
    mock_ocd_image ocd-img
}

run_should_use() {   # <image>
    last_call docker run
    [ "${CALL[${#CALL[@]}-1]}" = "$1" ] || fail "expected image $1, got: ${CALL[*]}"
    assert_args --name ocd-proj
}

# ---- what the agent can write: .ocd ----------------------------------------------

@test "the image and container come from the project data, not from .ocd" {
    write_settings
    set_project_settings $'image=ocd-img\ncontainer=ocd-proj'
    run_ocd run
    assert_success
    run_should_use ocd-img
}

@test "an image or container in .ocd stops the run: the agent can't choose them" {
    # e.g. the agent switching the project to the other agent's image, which gets that agent's keys
    local key
    mock_ocd_image ocd-claude-img claude
    for key in image=ocd-claude-img container=ocd-other; do
        write_settings "id=$TEST_ID
$key"
        run_ocd run
        [ "$status" -eq 1 ]
        assert_output_contains "$PROJECT/.ocd: unknown setting '${key%%=*}' (allowed: id); run: ocd setup"
    done
    refute_called docker run
}

@test "comments, blank lines and surrounding whitespace are ignored" {
    write_settings "# a comment

  id = $TEST_ID   # trailing comment
"
    set_project_settings "# a comment
  image = ocd-img   # trailing comment

container=ocd-proj"
    run_ocd run
    assert_success
    run_should_use ocd-img
}

@test "a last line without newline is still read" {
    printf 'id=%s' "$TEST_ID" > .ocd
    printf 'image=ocd-img\ncontainer=ocd-proj' > "$OCD_HOME/projects/$TEST_ID/settings"
    run_ocd run
    assert_success
}

@test "a missing .ocd file is reported" {
    run_ocd run
    [ "$status" -eq 1 ]
    assert_output_contains "no .ocd file in $PROJECT; run: ocd setup"
}

@test "a symlinked .ocd is refused, and what it points to is unchanged" {
    # e.g. another project's .ocd: its id would give the agent that project's history
    local other=$HOME/projects/other before
    mkdir -p "$other"
    write_settings "" "$other"
    make_project_data "$TEST_ID" "$other"
    before=$(cat "$other/.ocd")
    ln -s "$other/.ocd" "$PROJECT/.ocd"
    run_ocd run
    [ "$status" -eq 1 ]
    assert_output_contains "$PROJECT/.ocd is a symlink; refusing to read it; run: ocd setup"
    refute_called docker run
    [ "$(cat "$other/.ocd")" = "$before" ]
    [ "$(cat "$OCD_HOME/projects/$TEST_ID/path")" = "$other" ]
}

@test "a dangling symlink .ocd is refused, not reported as missing" {
    ln -s "$HOME/nowhere" "$PROJECT/.ocd"
    run_ocd run
    [ "$status" -eq 1 ]
    assert_output_contains "$PROJECT/.ocd is a symlink; refusing to read it"
    [ ! -e "$HOME/nowhere" ]
}

@test "a .ocd that is not a regular file is refused" {
    mkdir "$PROJECT/.ocd"
    run_ocd run
    [ "$status" -eq 1 ]
    assert_output_contains "$PROJECT/.ocd is not a regular file; refusing to read it"
}

@test "an unknown setting is rejected" {
    write_settings "id=$TEST_ID
volume=/:/host"
    run_ocd run
    [ "$status" -eq 1 ]
    assert_output_contains "unknown setting 'volume'"
    refute_called docker run
}

@test "a line without = is a syntax error with its line number" {
    write_settings "# comment
id=$TEST_ID
garbage"
    run_ocd run
    [ "$status" -eq 1 ]
    assert_output_contains ".ocd:3: syntax error: expected key=value"
}

@test "the id is required" {
    write_settings "# nothing"
    run_ocd run
    [ "$status" -eq 1 ]
    assert_output_contains "$PROJECT/.ocd: missing 'id'"
}

@test "the .ocd file is parsed, never sourced" {
    local bad
    for bad in "touch $SANDBOX_ROOT/pwned" "id=\$(touch $SANDBOX_ROOT/pwned)" "x=1 touch $SANDBOX_ROOT/pwned"; do
        write_settings "$bad
id=$TEST_ID"
        run_ocd run
        [ "$status" -eq 1 ] || fail "accepted: $bad"
    done
    [ ! -e "$SANDBOX_ROOT/pwned" ]
}

@test "whitespace inside a value is a syntax error" {
    write_settings "id=$TEST_ID x"
    run_ocd run
    [ "$status" -eq 1 ]
    assert_output_contains ".ocd:1: syntax error: whitespace inside key or value"
}

@test "whitespace inside a key is a syntax error" {
    write_settings "i d=$TEST_ID
id=$TEST_ID"
    run_ocd run
    [ "$status" -eq 1 ]
    assert_output_contains ".ocd:1: syntax error: whitespace inside key or value"
}

@test "a setting given twice is an error" {
    write_settings "id=$TEST_ID
id=fedcba9876543210fedcba9876543210"
    run_ocd run
    [ "$status" -eq 1 ]
    assert_output_contains ".ocd:2: 'id' is set more than once"
    refute_called docker run
}

@test "ids that are not 32 lowercase hex characters are rejected" {
    local bad
    for bad in "../../etc" "0123456789ABCDEF0123456789ABCDEF" "0123456789abcdef" \
               "${TEST_ID}0" "0123456789abcdef0123456789abcdeg" "-$TEST_ID"; do
        write_settings "id=$bad"
        run_ocd run
        [ "$status" -eq 1 ] || fail "accepted id '$bad'"
        assert_output_contains "invalid id"
    done
    refute_called docker run
}

@test "an id without settings in its project data hints setup" {
    write_settings
    rm "$OCD_HOME/projects/$TEST_ID/settings"
    run_ocd run
    [ "$status" -eq 1 ]
    assert_output_contains "no settings file in $OCD_HOME/projects/$TEST_ID; run: ocd setup"
    refute_called docker run
}

# ---- what ocd writes: the settings in the project data ---------------------------
# Only ocd writes them, but you may edit them by hand, and the image name ends up in docker's
# argv: they are checked like .ocd.

@test "registry paths, tags and digests are allowed in image names" {
    mock_ocd_image ghcr.io/me/ocd-img:1.0
    write_settings
    set_project_settings "image=ghcr.io/me/ocd-img:1.0
container=ocd-proj"
    run_ocd run
    assert_success
    run_should_use ghcr.io/me/ocd-img:1.0
}

@test "image values that could be docker options or shell code are rejected" {
    local bad
    write_settings
    # shellcheck disable=SC2016 # 'x$(id)' is literal shell code that must be rejected
    for bad in "--privileged" "-v/:/host" 'x;rm' 'x$(id)' "" '.hidden'; do
        set_project_settings "image=$bad
container=ocd-proj"
        run_ocd run
        [ "$status" -eq 1 ] || fail "accepted image '$bad'"
        assert_output_contains "invalid image"
    done
    refute_called docker run
}

@test "the agent and base are rejected: they are what the image is" {
    local key
    write_settings
    for key in agent=opencode base=debian:stable; do
        set_project_settings "image=ocd-img
$key
container=ocd-proj"
        run_ocd run
        [ "$status" -eq 1 ]
        assert_output_contains "unknown setting '${key%%=*}' (allowed: image, container); run: ocd setup"
    done
    refute_called docker run
}

@test "the id is not a setting in the project data" {
    write_settings
    set_project_settings "id=$TEST_ID
image=ocd-img
container=ocd-proj"
    run_ocd run
    [ "$status" -eq 1 ]
    assert_output_contains "unknown setting 'id' (allowed: image, container)"
}

@test "invalid container names are rejected" {
    local bad
    write_settings
    for bad in "--rm" "a" "a/b" "a:b" "-x"; do
        set_project_settings "image=ocd-img
container=$bad"
        run_ocd run
        [ "$status" -eq 1 ] || fail "accepted container '$bad'"
        assert_output_contains "invalid container name"
    done
}

@test "the image and the container are required" {
    local missing
    write_settings
    for missing in image container; do
        set_project_settings "$(printf 'image=ocd-img\ncontainer=ocd-proj\n' | grep -v "^$missing=")"
        run_ocd run
        [ "$status" -eq 1 ]
        assert_output_contains "settings: missing '$missing'"
    done
}

@test "container and image must differ" {
    write_settings
    set_project_settings "image=same
container=same"
    run_ocd run
    [ "$status" -eq 1 ]
    assert_output_contains "'container' and 'image' must not be the same name"
}

@test "a setting given twice in the project data is an error" {
    write_settings
    set_project_settings "image=ocd-img
container=ocd-proj
image=other"
    run_ocd run
    [ "$status" -eq 1 ]
    assert_output_contains "settings:3: 'image' is set more than once"
    refute_called docker run
}
