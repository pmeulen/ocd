#!/usr/bin/env bats
# Tests the "ocd setup" wizard end to end, on a pseudo terminal: the questions, their
# defaults, and the .ocd and settings it writes. The id handling is in registry.bats, building images
# in image.bats.

load test_helper

# The typed answers for a setup run, e.g. image choice, container, "Use these settings?".
# Empty means Enter (the default).
answers() {
    local a out=
    for a in "$@"; do out="$out$a\\n"; done
    printf '%s' "$out"
}

# The value of <key> for the project in <dir> (default: $PROJECT): the id from its .ocd, the
# others from the settings in the project data of that id.
setting() {
    local dir=${2:-$PROJECT} id
    id=$(sed -n 's/^id=//p' "$dir/.ocd")
    if [ "$1" = id ]; then
        printf '%s\n' "$id"
    else
        sed -n "s/^$1=//p" "$OCD_HOME/projects/$id/settings"
    fi
}

setup() {
    setup_sandbox
    mock_image debian:stable
    mock_image alpine:3
}

# ---- choosing or building the image --------------------------------------------

@test "setup without ocd images builds one first: agent, base, name, then container" {
    run_ocd_tty "$(answers '' '' '' '' '' y)" setup
    assert_success
    assert_output_contains "There are no ocd images yet: let's build one."
    assert_output_contains "Base image to build on [debian:stable]"
    assert_output_contains "Name of the new image [ocd-opencode-debian-stable]"
    assert_output_contains "Container name to start [ocd-opencode-proj]"
    assert_output_contains "image:     ocd-opencode-debian-stable (new, built now)"
    last_call docker build
    assert_args -t ocd-opencode-debian-stable
    [ "$(setting image)" = ocd-opencode-debian-stable ]
    [ "$(setting container)" = ocd-opencode-proj ]
    # .ocd has only the id, the settings only the image and container
    [ "$(grep -v '^#' "$PROJECT/.ocd")" = "id=$(setting id)" ] || fail "$(cat "$PROJECT/.ocd")"
    [ "$(grep -v '^#' "$OCD_HOME/projects/$(setting id)/settings")" = "image=ocd-opencode-debian-stable
container=ocd-opencode-proj" ] || fail "$(cat "$OCD_HOME/projects/$(setting id)/settings")"
}

@test "setup lists the ocd images and uses the chosen one without building" {
    mock_ocd_image ocd-opencode-debian-stable
    mock_ocd_image ocd-claude-alpine claude alpine:3
    run_ocd_tty "$(answers 2 '' y)" setup
    assert_success
    assert_output_contains "1) ocd-claude-alpine"
    assert_output_contains "2) ocd-opencode-debian-stable"
    assert_output_contains "3) build a new image"
    assert_output_contains "Container name to start [ocd-opencode-proj]"
    refute_called docker build
    [ "$(setting image)" = ocd-opencode-debian-stable ]
}

@test "setup proposes the container name of the chosen image's agent" {
    mock_ocd_image ocd-claude-alpine claude alpine:3
    run_ocd_tty "$(answers '' '' y)" setup
    assert_success
    assert_output_contains "Container name to start [ocd-claude-proj]"
    assert_output_contains "agent:     claude"
    assert_output_contains "base:      alpine:3"
}

@test "setup lists how many projects use each image" {
    ready_project
    run_ocd_tty "$(answers '' '' y)" setup
    assert_success
    [[ $output =~ 1\)\ ocd-img\ +opencode\ +debian:stable\ +built\ 2026-11-20,\ 1\ project ]] || fail "$output"
}

@test "setup can build a new image when there are images" {
    mock_ocd_image ocd-opencode-debian-stable
    run_ocd_tty "$(answers 2 '' '' '' '' '' y)" setup
    assert_success
    assert_output_contains "note: there already is a opencode image built from debian:stable: ocd-opencode-debian-stable"
    assert_output_contains "Name of the new image [ocd-opencode-debian-stable-2]"
    last_call docker build
    assert_args -t ocd-opencode-debian-stable-2
    [ "$(setting image)" = ocd-opencode-debian-stable-2 ]
}

@test "setup builds the new image with the extra packages and shows them" {
    run_ocd_tty "$(answers '' '' shellcheck '' '' y)" setup
    assert_success
    assert_output_contains "packages:  shellcheck"
    last_call docker build
    assert_args --label ocd.packages=shellcheck --build-arg OCD_PACKAGES=shellcheck
}

@test "setup shows the packages of a chosen image" {
    mock_ocd_image ocd-x opencode debian:stable "shellcheck jq"
    run_ocd_tty "$(answers '' '' y)" setup
    assert_success
    assert_output_contains "0 projects, with shellcheck jq"
    assert_output_contains "packages:  shellcheck jq"
    refute_called docker build
}

@test "setup asks again for a choice that is not on the list" {
    mock_ocd_image ocd-img
    run_ocd_tty "$(answers 3 x 1 '' y)" setup
    assert_success
    assert_output_contains "'3' is not one of the choices"
    assert_output_contains "'x' is not one of the choices"
    [ "$(setting image)" = ocd-img ]
}

@test "setup again proposes the current image and container" {
    mock_ocd_image aaa
    mock_ocd_image my-image opencode alpine:3
    write_settings
    make_project_data
    set_project_settings $'image=my-image\ncontainer=my-container'
    run_ocd_tty "$(answers '' '' y)" setup
    assert_success
    assert_output_contains "Image to run [2]"
    assert_output_contains "Container name to start [my-container]"
    [ "$(setting id)" = "$TEST_ID" ]
    [ "$(setting image)" = my-image ]
    [ "$(setting container)" = my-container ]
}

@test "setup again says when the current image is gone" {
    mock_ocd_image ocd-img
    write_settings
    make_project_data
    set_project_settings $'image=gone\ncontainer=ocd-proj'
    run_ocd_tty "$(answers '' '' y)" setup
    assert_success
    assert_output_contains "(the current image 'gone' is not an ocd image anymore)"
    assert_output_contains "Image to run [1]"
}

@test "setup switching to an image with another agent proposes that agent's container name" {
    mock_ocd_image ocd-img
    mock_ocd_image ocd-claude-img claude
    ready_project
    set_project_settings $'image=ocd-img\ncontainer=ocd-opencode-proj'
    run_ocd_tty "$(answers 1 '' y)" setup
    assert_success
    assert_output_contains "Container name to start [ocd-claude-proj]"
    [ "$(setting image)" = ocd-claude-img ]
}

@test "setup switching agent keeps a container name the user chose" {
    mock_ocd_image ocd-img
    mock_ocd_image ocd-claude-img claude
    write_settings
    make_project_data
    set_project_settings $'image=ocd-img\ncontainer=my-container'
    run_ocd_tty "$(answers 1 '' y)" setup
    assert_success
    assert_output_contains "Container name to start [my-container]"
}

@test "setup with an invalid .ocd says so, proposes the defaults and gives a new id" {
    # .ocd of an earlier ocd version, with the settings that are now in the project data
    write_settings "id=$TEST_ID
image=ocd-img
container=ocd-proj"
    make_project_data
    run_ocd_tty "$(answers '' '' '' '' '' y)" setup
    assert_success
    assert_output_contains "$PROJECT/.ocd: unknown setting 'image' (allowed: id); proposing the default settings"
    [ "$(setting image)" = ocd-opencode-debian-stable ]
    [ "$(setting id)" != "$TEST_ID" ]
}

@test "setup of a .ocd whose id has data without settings keeps the id and proposes the defaults" {
    # e.g. an earlier ocd version's .ocd with the image and container lines removed by hand
    mock_ocd_image ocd-img
    write_settings
    make_project_data
    rm "$OCD_HOME/projects/$TEST_ID/settings"
    touch "$OCD_HOME/projects/$TEST_ID/data/opencode.db"
    run_ocd_tty "$(answers '' '' y)" setup
    assert_success
    assert_output_contains "no settings file in $OCD_HOME/projects/$TEST_ID; proposing the default settings"
    assert_output_contains "keeping the project id from $PROJECT/.ocd"
    assert_output_contains "Container name to start [ocd-opencode-proj]"
    [ "$(setting id)" = "$TEST_ID" ]
    [ "$(setting image)" = ocd-img ]
    [ -e "$OCD_HOME/projects/$TEST_ID/data/opencode.db" ]
}

@test "setup writes nothing when the build fails" {
    touch "$MOCK_DIR/build_fail"
    run_ocd_tty "$(answers '' '' '' '' '' y)" setup
    assert_failure
    assert_output_contains "building 'ocd-opencode-debian-stable' failed; the settings were not changed"
    [ ! -e "$PROJECT/.ocd" ]
    [ ! -d "$OCD_HOME/projects" ] || [ -z "$(ls "$OCD_HOME/projects")" ]
}

@test "setup writes nothing and builds nothing when the settings are declined" {
    run_ocd_tty "$(answers '' '' '' '' '' n)" setup
    assert_failure
    assert_output_contains "aborted; no image was built and the settings were not changed"
    refute_called docker build
    [ ! -e "$PROJECT/.ocd" ]
}

@test "setup replaces a symlinked .ocd by a regular file, and leaves what it points to alone" {
    mock_ocd_image ocd-img
    echo "my shell settings" > "$HOME/victim"
    ln -s "$HOME/victim" "$PROJECT/.ocd"
    run_ocd_tty "$(answers '' '' y)" setup
    assert_success
    assert_output_contains "$PROJECT/.ocd is a symlink; it will be replaced by a regular file"
    [ "$(cat "$HOME/victim")" = "my shell settings" ]
    [ ! -L "$PROJECT/.ocd" ]
    [ -f "$PROJECT/.ocd" ]
    [ "$(setting image)" = ocd-img ]
}

@test "setup with a dangling symlink .ocd does not create what it points to" {
    mock_ocd_image ocd-img
    ln -s "$HOME/created" "$PROJECT/.ocd"
    run_ocd_tty "$(answers '' '' y)" setup
    assert_success
    [ ! -e "$HOME/created" ]
    [ ! -L "$PROJECT/.ocd" ]
    [ -f "$PROJECT/.ocd" ]
}

# ---- container name collisions -------------------------------------------------

# Another project, set up and with data, in <dir> using container name <name>.
other_project() {
    local dir=$1 name=$2 id=fedcba9876543210fedcba9876543210
    mkdir -p "$dir"
    write_settings "id=$id" "$dir"
    make_project_data "$id" "$dir"
    set_project_settings "image=ocd-img
container=$name" "$id"
}

# copy_of_project: $PROJECT is a copy of $HOME/other/proj: the same .ocd, and the id's data is
# recorded for the original.
copy_of_project() {
    mkdir -p "$HOME/other/proj"
    write_settings "" "$HOME/other/proj"
    write_settings
    make_project_data "$TEST_ID" "$HOME/other/proj"
    mock_ocd_image ocd-img
}

@test "setup of a copy asks moved or copied first; abort changes nothing and builds nothing" {
    copy_of_project
    run_ocd_tty "$(answers '')" setup
    assert_failure
    assert_output_contains "aborted; nothing was changed"
    refute_output_contains "Image to run"
    refute_called docker build
    [ "$(setting id)" = "$TEST_ID" ]
    [ "$(ls "$OCD_HOME/projects")" = "$TEST_ID" ]
}

@test "setup of a copy gives it a new id before the other questions, and refuses the original's container name" {
    local id
    copy_of_project
    run_ocd_tty "$(answers copied n '' '' ocd-copy y)" setup
    assert_success
    [[ $output == *"Was the project moved or copied"*"Image to run"* ]] || fail "$output"
    assert_output_contains "container name 'ocd-proj' is already used by the project in $HOME/other/proj"
    id=$(setting id)
    [[ $id =~ ^[0-9a-f]{32}$ ]] || fail "id: $id"
    [ "$id" != "$TEST_ID" ]
    [ "$(cat "$OCD_HOME/projects/$id/path")" = "$PROJECT" ]
    [ -d "$OCD_HOME/projects/$id/data" ]
    [ "$(setting container)" = ocd-copy ]
    [ "$(cat "$OCD_HOME/projects/$TEST_ID/path")" = "$HOME/other/proj" ]
}

@test "setup of a copy that is declined later keeps the new id, with the settings it had" {
    local id
    copy_of_project
    run_ocd_tty "$(answers copied n '' ocd-copy n)" setup
    assert_failure
    assert_output_contains "aborted; no image was built and only the new id of this copy was written to $PROJECT/.ocd"
    refute_called docker build
    id=$(setting id)
    [ "$id" != "$TEST_ID" ]
    [ "$(cat "$OCD_HOME/projects/$id/path")" = "$PROJECT" ]
    [ "$(setting image)" = ocd-img ]
    [ "$(setting container)" = ocd-proj ]
}

@test "setup refuses a container name another project uses, and asks again" {
    mock_ocd_image ocd-img
    other_project "$HOME/other/proj" ocd-opencode-proj
    run_ocd_tty "$(answers '' '' ocd-proj-2 y)" setup
    assert_success
    assert_output_contains "container name 'ocd-opencode-proj' is already used by the project in $HOME/other/proj; choose another name"
    [ "$(setting container)" = ocd-proj-2 ]
}

@test "setup refuses a container name equal to the image name" {
    mock_ocd_image ocd-img
    run_ocd_tty "$(answers '' ocd-img ocd-proj y)" setup
    assert_success
    assert_output_contains "the container name must differ from the image name 'ocd-img'"
}

@test "setup ignores the container name of a project whose data is orphaned" {
    mock_ocd_image ocd-img
    other_project "$HOME/other/proj" ocd-opencode-proj
    rm "$HOME/other/proj/.ocd"
    run_ocd_tty "$(answers '' '' y)" setup
    assert_success
    refute_output_contains "already used"
    [ "$(setting container)" = ocd-opencode-proj ]
}

@test "setup again keeps the project's own container name" {
    ready_project
    run_ocd_tty "$(answers '' '' y)" setup
    assert_success
    refute_output_contains "already used"
    [ "$(setting container)" = ocd-proj ]
}

# ---- questions and notes -------------------------------------------------------

@test "setup explains the agent and base image questions" {
    run_ocd_tty "$(answers '' '' '' '' '' y)" setup
    assert_success
    assert_output_contains "Which coding agent should the new image have?"
    assert_output_contains "It must have apt, apk or dnf"
}

@test "setup notes for opencode tell how to add the OpenCode API key" {
    mock_ocd_image ocd-img
    run_ocd_tty "$(answers '' '' y)" setup
    assert_success
    assert_output_contains "https://opencode.ai/console, then: ocd secret add OPENCODE_API_KEY"
    assert_output_contains "'ocd secret list' shows the API keys ocd can pass to opencode"
}

@test "setup notes point to the security, getting started and manual docs, and to ocd run" {
    mock_ocd_image ocd-img
    run_ocd_tty "$(answers '' '' y)" setup
    assert_success
    assert_output_contains "SECURITY.md"
    assert_output_contains "GETTING_STARTED.md"
    assert_output_contains "MANUAL.md"
    assert_output_contains "You can now start using opencode by typing 'ocd run'"
}

@test "setup of another directory gives secret commands without --agent" {
    mock_ocd_image ocd-claude-img claude
    mkdir -p "$HOME/projects/other"
    run_ocd_tty "$(answers '' '' y)" setup "$HOME/projects/other"
    assert_success
    assert_output_contains "then: ocd secret add CLAUDE_CODE_OAUTH_TOKEN"
    assert_output_contains "You can now start using claude by typing 'ocd run $HOME/projects/other'"
}
