#!/usr/bin/env bats
# Tests the per-project data in $OCD_HOME/projects (lib/registry.bash): the id check before
# a run, moved/copied projects, ocd setup's id, ocd project list and ocd prune.
# The interactive parts are called as functions with is_tty replaced, like in unit.bats.

# shellcheck disable=SC2030,SC2031,SC2329 # bats runs each test on its own, after setup (see "Lint" in DEVELOPMENT.md)
load test_helper

setup() {
    setup_sandbox
    load_libs
}

# What cmd_run does before docker run, for the project in the cwd.
check_here() {
    locate_project
    load_project
    # shellcheck disable=SC2034 # read by claim_project
    PROJECT_AGENT=opencode    # use_project_image takes it from the image
    claim_project
}

data_dir() { printf '%s' "$OCD_HOME/projects/$1"; }
recorded() { cat "$(data_dir "$1")/path"; }
settings_id() { sed -n 's/^id=//p' "$PROJECT/.ocd"; }

# ---- before a run --------------------------------------------------------------

@test "a project without data for its id is an error, and nothing is created" {
    write_settings
    mock_ocd_image ocd-img
    run_ocd run
    [ "$status" -eq 1 ]
    assert_output_contains "no settings file in $(data_dir "$TEST_ID"); run: ocd setup"
    [ ! -e "$(data_dir "$TEST_ID")" ]
    refute_called docker run
}

@test "data recorded for another path without a terminal is an error" {
    write_settings
    mock_ocd_image ocd-img
    make_project_data "$TEST_ID" /somewhere/else
    run_ocd run < /dev/null
    [ "$status" -eq 1 ]
    assert_output_contains "belongs to /somewhere/else"
    refute_called docker run
    [ "$(recorded "$TEST_ID")" = /somewhere/else ]
}

@test "moved: the recorded path is updated, the id is kept" {
    write_settings
    make_project_data "$TEST_ID" /old/place
    is_tty() { true; }
    run check_here <<< "moved"
    [ "$status" -eq 0 ] || fail "$output"
    [[ $output == *"that directory does not exist anymore"* ]] || fail "$output"
    [ "$(recorded "$TEST_ID")" = "$PROJECT" ]
    [ "$(settings_id)" = "$TEST_ID" ]
}

@test "copied: a new id without the history" {
    local orig=$HOME/projects/orig new
    mkdir -p "$orig"
    write_settings "" "$orig"
    write_settings
    make_project_data "$TEST_ID" "$orig"
    touch "$(data_dir "$TEST_ID")/data/opencode.db"
    is_tty() { true; }
    run check_here <<< $'copied\nn'
    [ "$status" -eq 0 ] || fail "$output"
    [[ $output == *"that directory exists and its .ocd has the same id"* ]] || fail "$output"
    new=$(settings_id)
    valid_project_id "$new"
    [ "$new" != "$TEST_ID" ]
    [ "$(recorded "$new")" = "$PROJECT" ]
    [ -d "$(data_dir "$new")/cache" ]
    [ ! -e "$(data_dir "$new")/data/opencode.db" ]
    # the original is untouched, the copy's .ocd has only the id, and the copy has the settings
    [ "$(recorded "$TEST_ID")" = "$orig" ]
    [ "$(grep -v '^#' "$PROJECT/.ocd")" = "id=$new" ]
    cmp "$(data_dir "$TEST_ID")/settings" "$(data_dir "$new")/settings"
}

@test "copied: a new id with a copy of the history" {
    local new
    write_settings
    make_project_data "$TEST_ID" /old/place
    echo history > "$(data_dir "$TEST_ID")/data/opencode.db"
    is_tty() { true; }
    run check_here <<< $'copied\ny'
    [ "$status" -eq 0 ] || fail "$output"
    new=$(settings_id)
    [ "$(cat "$(data_dir "$new")/data/opencode.db")" = history ]
    [ -d "$(data_dir "$new")/state" ]
    [ "$(recorded "$new")" = "$PROJECT" ]
}

@test "abort is the default and changes nothing" {
    write_settings
    make_project_data "$TEST_ID" /old/place
    is_tty() { true; }
    run check_here <<< ""
    [ "$status" -eq 1 ]
    [[ $output == *"aborted; nothing was changed"* ]] || fail "$output"
    [ "$(recorded "$TEST_ID")" = /old/place ]
    [ "$(settings_id)" = "$TEST_ID" ]
    [ "$(ls "$OCD_HOME/projects")" = "$TEST_ID" ]
}

@test "other answers are asked again" {
    write_settings
    make_project_data "$TEST_ID" /old/place
    is_tty() { true; }
    run check_here <<< $'maybe\nmoved'
    [ "$status" -eq 0 ] || fail "$output"
    [[ $output == *"please answer 'moved', 'copied' or 'abort'"* ]] || fail "$output"
    [ "$(recorded "$TEST_ID")" = "$PROJECT" ]
}

@test "a .ocd symlinked to the recorded project's .ocd is refused before the moved/copied question" {
    # Without the check, "copied" would write the new id through the symlink into orig/.ocd.
    local orig=$HOME/projects/orig before
    mkdir -p "$orig"
    write_settings "" "$orig"
    make_project_data "$TEST_ID" "$orig"
    before=$(cat "$orig/.ocd")
    ln -s "$orig/.ocd" "$PROJECT/.ocd"
    is_tty() { true; }
    run check_here <<< $'copied\ny'
    [ "$status" -eq 1 ]
    [[ $output == *"$PROJECT/.ocd is a symlink; refusing to read it"* ]] || fail "$output"
    [[ $output != *"moved or copied"* ]] || fail "$output"
    [ -L "$PROJECT/.ocd" ]
    [ "$(cat "$orig/.ocd")" = "$before" ]
    [ "$(recorded "$TEST_ID")" = "$orig" ]
    [ "$(ls "$OCD_HOME/projects")" = "$TEST_ID" ]
}

@test "setup gives a new id when .ocd is a symlink, even to a .ocd with data" {
    local orig=$HOME/projects/orig
    mkdir -p "$orig"
    write_settings "" "$orig"
    make_project_data "$TEST_ID" "$orig"
    ln -s "$orig/.ocd" "$PROJECT/.ocd"
    locate_project
    setup_id opencode 2>/dev/null
    valid_project_id "$SETUP_ID"
    [ "$SETUP_ID" != "$TEST_ID" ]
    [ "$(recorded "$TEST_ID")" = "$orig" ]
}

# ---- ocd setup -----------------------------------------------------------------

@test "setup keeps the id of an existing .ocd that has data" {
    write_settings
    make_project_data
    locate_project
    setup_id opencode 2>/dev/null
    [ "$SETUP_ID" = "$TEST_ID" ]
}

@test "setup gives a new id when the id in .ocd has no data" {
    write_settings
    locate_project
    setup_id opencode 2>/dev/null
    valid_project_id "$SETUP_ID"
    [ "$SETUP_ID" != "$TEST_ID" ]
    [ ! -e "$(data_dir "$TEST_ID")" ]
    [ "$(recorded "$SETUP_ID")" = "$PROJECT" ]
}

@test "setup gives a new id when there is no .ocd" {
    locate_project
    setup_id opencode 2>/dev/null
    valid_project_id "$SETUP_ID"
    [ -d "$(data_dir "$SETUP_ID")/data" ]
    [ "$(recorded "$SETUP_ID")" = "$PROJECT" ]
}

# ---- ocd project list ------------------------------------------------------------------

@test "list shows each project's status" {
    local gone=$HOME/projects/gone bare=$HOME/projects/bare other=$HOME/projects/other bad=$HOME/projects/bad
    ready_project
    make_project_data 11111111111111111111111111111111 "$gone"
    mkdir -p "$bare" "$other" "$bad"
    make_project_data 22222222222222222222222222222222 "$bare"
    make_project_data 33333333333333333333333333333333 "$other"
    write_settings "" "$other"
    make_project_data 44444444444444444444444444444444 "$bad"
    # an old .ocd, with the settings that are now in the project data
    printf 'id=44444444444444444444444444444444\nimage=ocd-img\ncontainer=ocd-bad\n' > "$bad/.ocd"
    # a .ocd symlinked to another project's: not "other-id" (prune would offer that project's data)
    local linked=$HOME/projects/linked
    mkdir -p "$linked"
    make_project_data 66666666666666666666666666666666 "$linked"
    ln -s "$PROJECT/.ocd" "$linked/.ocd"
    # a dangling symlink is not "no-settings" either
    local dangling=$HOME/projects/dangling
    mkdir -p "$dangling"
    make_project_data 77777777777777777777777777777777 "$dangling"
    ln -s "$HOME/nowhere" "$dangling/.ocd"
    mkdir -p "$(data_dir 55555555555555555555555555555555)" "$OCD_HOME/projects/not-an-id"
    # an orphan shows the image it used; one without settings shows "-"
    set_project_settings $'image=ocd-gone-img\ncontainer=ocd-gone' 11111111111111111111111111111111
    run_ocd project list
    assert_success
    [[ $output =~ ID\ +STATUS\ +IMAGE\ +PROJECT ]] || fail "$output"
    [[ $output =~ $TEST_ID\ +ok\ +ocd-img\ +$PROJECT ]] || fail "$output"
    [[ $output =~ 11111111111111111111111111111111\ +missing\ +ocd-gone-img\ +$gone ]] || fail "$output"
    [[ $output =~ 22222222222222222222222222222222\ +no-settings ]] || fail "$output"
    [[ $output =~ 33333333333333333333333333333333\ +other-id ]] || fail "$output"
    [[ $output =~ 44444444444444444444444444444444\ +invalid-settings ]] || fail "$output"
    [[ $output =~ 55555555555555555555555555555555\ +no-path\ +-\ +- ]] || fail "$output"
    [[ $output =~ 66666666666666666666666666666666\ +invalid-settings ]] || fail "$output"
    [[ $output =~ 77777777777777777777777777777777\ +invalid-settings ]] || fail "$output"
    refute_output_contains not-an-id
    refute_called docker
}

@test "project list (or ls) without projects says so" {
    run_ocd project ls
    assert_success
    assert_output_contains "no projects in $OCD_HOME/projects"
}

@test "project list and prune take no arguments" {
    run_ocd project list x
    [ "$status" -eq 1 ]
    assert_output_contains "'ocd project list' takes no arguments"
    run_ocd project
    [ "$status" -eq 1 ]
    assert_output_contains "usage:"
    assert_output_contains "ocd project list"
    run_ocd list
    [ "$status" -eq 1 ]
    assert_output_contains "unknown command or option 'list'"
    run_ocd prune -- x
    [ "$status" -eq 1 ]
    assert_output_contains "'ocd prune' takes no arguments after '--'"
}

# ---- ocd prune -----------------------------------------------------------------

# An ok project using ocd-img, an orphan whose path is gone, a stopped container,
# and images: the used one, an unused one and an untagged one.
prune_fixture() {
    ready_project
    make_project_data 11111111111111111111111111111111 "$HOME/projects/gone"
    printf 'c1\tocd-gone\tExited (137) 2 days ago\n' > "$MOCK_DIR/stopped"
    printf 'i1\tocd-img:latest\ni2\tocd-old:latest\ni3\t<none>:<none>\n' > "$MOCK_DIR/ocd_images"
}

@test "prune removes stray containers, orphaned data and unused images" {
    prune_fixture
    is_tty() { true; }
    run cmd_prune <<< $'y\ny\ny'
    [ "$status" -eq 0 ] || fail "$output"
    assert_called docker ps -a --filter label=ocd.managed=true
    assert_called docker rm c1
    [ ! -e "$(data_dir 11111111111111111111111111111111)" ]
    [ -d "$(data_dir "$TEST_ID")" ]
    assert_called docker image ls --filter label=ocd.managed=true
    assert_called docker rmi ocd-old:latest
    assert_called docker rmi i3
    refute_called docker rmi ocd-img:latest
}

@test "prune keeps an image a project names in full (docker.io/library/...)" {
    prune_fixture
    set_project_settings "image=docker.io/library/ocd-img
container=ocd-proj"
    is_tty() { true; }
    run cmd_prune <<< $'y\ny\ny'
    [ "$status" -eq 0 ] || fail "$output"
    refute_called docker rmi ocd-img:latest
    assert_called docker rmi ocd-old:latest
}

@test "prune leaves images built FROM an ocd image alone" {
    prune_fixture
    # Built by the user FROM ocd-img: it inherits the labels, including ocd.image=ocd-img:latest.
    mock_ocd_image my-derived opencode debian:stable "" ocd-img:latest
    is_tty() { true; }
    run cmd_prune <<< $'y\ny\ny'
    [ "$status" -eq 0 ] || fail "$output"
    assert_output_contains "my-derived:latest (built FROM ocd-img)"
    refute_called docker rmi my-derived:latest
    assert_called docker rmi ocd-old:latest
}

@test "prune asks before each step and removes nothing when declined" {
    prune_fixture
    is_tty() { true; }
    run cmd_prune <<< $'n\nn\nn'
    [ "$status" -eq 0 ] || fail "$output"
    refute_called docker rm
    refute_called docker rmi
    [ -d "$(data_dir 11111111111111111111111111111111)" ]
}

@test "prune shows docker's error when listing the containers or images fails" {
    prune_fixture
    is_tty() { true; }
    echo ps > "$MOCK_DIR/fail"
    run cmd_prune <<< $'y\ny\ny'
    [ "$status" -eq 1 ]
    assert_output_contains "ocd:   Error response from daemon: mock failure of 'ps'"
    assert_output_contains "ocd: could not list containers"
    echo "image ls" > "$MOCK_DIR/fail"
    run cmd_prune <<< $'n\nn\nn'
    [ "$status" -eq 1 ]
    assert_output_contains "ocd:   Error response from daemon: mock failure of 'image ls'"
    assert_output_contains "ocd: could not list images"
}

@test "prune confirms orphaned project data one by one" {
    ready_project
    make_project_data 11111111111111111111111111111111 /gone/one
    make_project_data 22222222222222222222222222222222 /gone/two
    is_tty() { true; }
    run cmd_prune <<< $'y\nn'
    [ "$status" -eq 0 ] || fail "$output"
    [[ $output == *"looks orphaned: missing (/gone/one)"* ]] || fail "$output"
    [ ! -e "$(data_dir 11111111111111111111111111111111)" ]
    [ -d "$(data_dir 22222222222222222222222222222222)" ]
}

@test "prune warns when an image can't be removed and goes on" {
    prune_fixture
    echo ocd-old:latest > "$MOCK_DIR/rmi_fail"
    is_tty() { true; }
    run cmd_prune <<< $'n\nn\ny'
    [ "$status" -eq 0 ] || fail "$output"
    [[ $output == *"warning: could not remove image ocd-old:latest"* ]] || fail "$output"
    assert_called docker rmi i3
}

@test "an image named without a tag counts as used" {
    ready_project
    printf 'i1\tocd-img:latest\n' > "$MOCK_DIR/ocd_images"
    is_tty() { true; }
    run cmd_prune <<< ""
    [ "$status" -eq 0 ] || fail "$output"
    [[ $output == *"no unused ocd images"* ]] || fail "$output"
    refute_called docker rmi
}

@test "prune needs a terminal" {
    prune_fixture
    run_ocd prune < /dev/null
    [ "$status" -eq 1 ]
    assert_output_contains "'ocd prune' needs an interactive terminal"
    refute_called docker
    [ -d "$(data_dir 11111111111111111111111111111111)" ]
}
