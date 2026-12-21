#!/usr/bin/env bats
# Tests ocd run and ocd shell: the docker run / exec command lines.

# shellcheck disable=SC2030,SC2031,SC2329 # bats runs each test on its own, after setup (see "Lint" in DEVELOPMENT.md)
load test_helper

@test "without .ocd, ocd run fails with a hint to run setup" {
    run_ocd run
    [ "$status" -eq 1 ]
    assert_output_contains "no .ocd file in $PROJECT; run: ocd setup"
    refute_called docker run
}

@test "ocd run <dir> runs the project in <dir>, also from elsewhere and relative" {
    ready_project
    cd "$HOME"
    run_ocd run projects/proj
    assert_success
    last_call docker run
    assert_args -v "$PROJECT:$PROJECT" -w "$PROJECT"
}

@test "hints name the project directory when one was given" {
    write_settings
    make_project_data
    cd "$HOME"
    run_ocd run projects/proj
    [ "$status" -eq 1 ]
    assert_output_contains "run 'ocd setup projects/proj' to choose or build an image"
}

@test "a missing image is reported with a hint to run setup" {
    write_settings
    make_project_data
    run_ocd run
    [ "$status" -eq 1 ]
    assert_output_contains "image 'ocd-img' not found; run 'ocd setup' to choose or build an image"
    refute_called docker run
}

@test "an image ocd did not build is refused: its agent is unknown" {
    write_settings
    make_project_data
    mock_image ocd-img
    run_ocd run
    [ "$status" -eq 1 ]
    assert_output_contains "'ocd-img' is not an ocd image (it doesn't have ocd's labels)"
    refute_called docker run
}

@test "the full docker run command line for opencode" {
    ready_project
    run_ocd run
    assert_success
    last_call docker run
    local h=/home/ocd p=$PROJECT d=$OCD_HOME/projects/$TEST_ID
    local expected=(
        --rm -it --init --name ocd-proj --hostname ocd-sandbox --user ocd
        --security-opt no-new-privileges --cap-drop ALL --pids-limit 4096
        --label ocd.managed=true --label "ocd.project=$TEST_ID" --label ocd.agent=opencode
        -e "HOME=$h" -e TERM=xterm-test -e COLORTERM= -e TERM_PROGRAM= -e TZ=UTC
        -v "$p:$p" -w "$p" -v "$OCD_HOME/config/opencode:$h/.config/opencode:ro"
        -v "$d/data:$h/.local/share/opencode" -v "$d/state:$h/.local/state/opencode" -v "$d/cache:$h/.cache/opencode"
        ocd-img
    )
    # empty values (COLORTERM=) survive: compare the joined strings
    [ "${CALL[*]}" = "${expected[*]}" ] || fail "got:      ${CALL[*]}" "expected: ${expected[*]}"
}

@test "no session storage is created in the project" {
    ready_project
    run_ocd run
    assert_success
    [ ! -e "$PROJECT/.opencode" ]
}

@test "a missing data subdirectory is recreated before docker run" {
    ready_project
    rm -r "$OCD_HOME/projects/$TEST_ID/cache"
    run_ocd run
    assert_success
    [ -d "$OCD_HOME/projects/$TEST_ID/cache" ]
    assert_called docker run
}

@test "the opencode config is mounted read-only" {
    ready_project
    run_ocd run
    last_call docker run
    assert_args -v "$OCD_HOME/config/opencode:/home/ocd/.config/opencode:ro"
}

@test "TERM defaults to xterm-256color" {
    # shellcheck disable=SC2016 # expanded by the inner bash
    /usr/bin/env -u TERM /bin/bash -c '[ -z "${TERM+x}" ]' \
        || skip "this /bin/bash sets TERM=dumb itself when TERM is unset"
    ready_project
    run /usr/bin/env -u TERM PATH="$SANDBOX_BIN" "$OCD_SCRIPT" run
    assert_success
    last_call docker run
    assert_args -e TERM=xterm-256color
}

@test "the timezone in TZ is passed to the container" {
    ready_project
    TZ=Asia/Tokyo run_ocd run
    assert_success
    last_call docker run
    assert_args -e TZ=Asia/Tokyo
}

@test "Terminal.app gets graphics and hyperlinks disabled" {
    ready_project
    TERM_PROGRAM=Apple_Terminal COLORTERM=truecolor run_ocd run
    last_call docker run
    assert_args -e TERM_PROGRAM=Apple_Terminal
    assert_args -e COLORTERM=truecolor
    assert_args -e OPENTUI_GRAPHICS=0 -e FORCE_HYPERLINK=0 -e OPENTUI_FORCE_EXPLICIT_WIDTH=0
}

@test "other terminals do not get graphics and hyperlinks disabled" {
    ready_project
    TERM_PROGRAM=iTerm.app run_ocd run
    last_call docker run
    refute_arg OPENTUI_GRAPHICS=0
    refute_arg OPENTUI_FORCE_EXPLICIT_WIDTH=0
}

@test "OCD_IMAGE overrides the image for one run" {
    ready_project
    mock_ocd_image other-img
    OCD_IMAGE=other-img run_ocd run
    assert_success
    last_call docker run
    [ "${CALL[${#CALL[@]}-1]}" = other-img ]
}

@test "OCD_IMAGE must be an ocd image" {
    ready_project
    mock_image node:20
    OCD_IMAGE=node:20 run_ocd run
    [ "$status" -eq 1 ]
    assert_output_contains "'node:20' is not an ocd image (it doesn't have ocd's labels); OCD_IMAGE must name an ocd image"
    OCD_IMAGE=nope run_ocd run
    [ "$status" -eq 1 ]
    assert_output_contains "image 'nope' not found; OCD_IMAGE must name an ocd image"
    refute_called docker run
}

@test "OCD_IMAGE must not equal the container name" {
    ready_project
    OCD_IMAGE=ocd-proj run_ocd run
    [ "$status" -eq 1 ]
    assert_output_contains "must not be the same name ('ocd-proj')"
}

@test "shell runs bash as entrypoint" {
    ready_project
    run_ocd shell
    assert_success
    last_call docker run
    assert_args --entrypoint bash ocd-img
    [ "${CALL[${#CALL[@]}-1]}" = ocd-img ]
}

@test "run and shell refuse the project's own stopped container, and point to prune" {
    ready_project
    mock_exited ocd-proj
    for cmd in run shell stop; do
        run_ocd "$cmd"
        [ "$status" -eq 1 ]
        assert_output_contains "container 'ocd-proj' exists but is stopped"
        assert_output_contains "remove it with: ocd prune"
        refute_called docker rm
        refute_called docker run
    done
}

@test "shell execs into the container when it is already running" {
    ready_project
    mock_running ocd-proj
    run_ocd shell -- -c "ls"
    assert_success
    last_call docker exec
    [ "${CALL[*]}" = "-it -w $PROJECT ocd-proj bash -c ls" ]
    refute_called docker run
    refute_called docker rm
}

@test "shell --root execs into the running container as root, with root's own HOME" {
    ready_project
    mock_running ocd-proj
    run_ocd shell --root
    assert_success
    last_call docker exec
    [ "${CALL[*]}" = "-it -w $PROJECT -u 0 -e HOME=/root ocd-proj bash" ] || fail "${CALL[*]}"
    refute_called docker run
}

@test "shell --root --privileged adds --privileged, and passes the args after -- to bash" {
    ready_project
    mock_running ocd-proj
    run_ocd shell --privileged --root -- -c ls
    assert_success
    last_call docker exec
    [ "${CALL[*]}" = "-it -w $PROJECT -u 0 -e HOME=/root --privileged ocd-proj bash -c ls" ] || fail "${CALL[*]}"
}

@test "shell --root needs the running container" {
    ready_project
    run_ocd shell --root
    [ "$status" -eq 1 ]
    assert_output_contains "container 'ocd-proj' is not running; --root opens a shell in the running container"
    assert_output_contains "start it first with 'ocd run' or 'ocd shell'"
    refute_called docker run
    refute_called docker exec
}

@test "shell --privileged only goes with --root" {
    ready_project
    mock_running ocd-proj
    run_ocd shell --privileged
    [ "$status" -eq 1 ]
    assert_output_contains "--privileged only goes with --root"
    refute_called docker exec
}

@test "shell without an existing container removes nothing" {
    ready_project
    run_ocd shell
    assert_success
    refute_called docker rm
    assert_called docker run
}

@test "plain ocd does not remove an existing container" {
    ready_project
    run_ocd run
    refute_called docker rm
}

# ---- secrets ------------------------------------------------------------------

@test "enabled secrets are passed by name only, with the value in the environment" {
    ready_project
    mock_keychain opencode-api-key "oc_sk_s3cret"
    mock_keychain github-token "ghp_token"
    enable_secrets OPENCODE_API_KEY GITHUB_TOKEN
    run_ocd run
    assert_success
    last_call docker run
    assert_args -e OPENCODE_API_KEY
    assert_args -e GITHUB_TOKEN
    ! grep -q s3cret "$MOCK_DIR/calls" || fail "value in argv: $(cat "$MOCK_DIR/calls")"
    grep -qx "OPENCODE_API_KEY=oc_sk_s3cret" "$MOCK_DIR/run_env"
    grep -qx "GITHUB_TOKEN=ghp_token" "$MOCK_DIR/run_env"
}

@test "stored but not enabled secrets are not passed" {
    ready_project
    mock_keychain opencode-api-key "oc_sk_s3cret"
    run_ocd run
    last_call docker run
    refute_arg OPENCODE_API_KEY
}

@test "comments and blank lines in the enable-list are ignored" {
    ready_project
    mock_keychain opencode-api-key v
    printf '# my keys\n\n  OPENCODE_API_KEY  # opencode\n' > "$OCD_HOME/secrets.opencode"
    run_ocd run
    assert_success
    refute_output_contains warning
    last_call docker run
    assert_args -e OPENCODE_API_KEY
}

@test "unknown names in the enable-list are ignored with a warning" {
    ready_project
    enable_secrets PATH LD_PRELOAD
    run_ocd run
    assert_success
    assert_output_contains "ignoring unknown opencode secret 'PATH'"
    assert_output_contains "ignoring unknown opencode secret 'LD_PRELOAD'"
    last_call docker run
    refute_arg PATH
    refute_arg LD_PRELOAD
}

@test "an enabled secret missing from the keychain is skipped with a warning" {
    ready_project
    enable_secrets OPENAI_API_KEY
    run_ocd run
    assert_success
    assert_output_contains "'OPENAI_API_KEY' is enabled"
    assert_output_contains "keychain item ocd/openai-api-key was not found"
    last_call docker run
    refute_arg OPENAI_API_KEY
}

@test "a keychain that can't be read stops run, with security's error, instead of skipping the secret" {
    ready_project
    mock_keychain openai-api-key sk-test
    enable_secrets OPENAI_API_KEY
    echo 36 > "$MOCK_DIR/keychain_error"
    run_ocd run
    [ "$status" -eq 1 ]
    assert_output_contains "ocd: security failed (exit status 36):"
    assert_output_contains "ocd:   security: SecKeychainSearchCopyNext: User interaction is not allowed."
    assert_output_contains "could not read keychain item ocd/openai-api-key for 'OPENAI_API_KEY'; unlock the keychain"
    refute_output_contains "was not found"
    refute_called docker run
}

@test "a cancelled keychain prompt stops run, and says so" {
    ready_project
    mock_keychain openai-api-key sk-test
    enable_secrets OPENAI_API_KEY
    echo 128 > "$MOCK_DIR/keychain_error"
    run_ocd run
    [ "$status" -eq 1 ]
    assert_output_contains "access to keychain item ocd/openai-api-key for 'OPENAI_API_KEY' was refused (the keychain prompt was cancelled)"
    refute_called docker run
}

@test "an empty keychain value is skipped" {
    ready_project
    mock_keychain openai-api-key ""
    enable_secrets OPENAI_API_KEY
    run_ocd run
    assert_success
    last_call docker run
    refute_arg OPENAI_API_KEY
}

@test "without the security tool, secrets are skipped with a warning" {
    ready_project
    without_tool security
    enable_secrets OPENCODE_API_KEY
    run_ocd run
    assert_success
    assert_output_contains "'security' (macOS keychain) not available"
    last_call docker run
    refute_arg OPENCODE_API_KEY
}

@test "secrets are also passed to ocd shell" {
    ready_project
    mock_keychain opencode-api-key v
    enable_secrets OPENCODE_API_KEY
    run_ocd shell
    last_call docker run
    assert_args -e OPENCODE_API_KEY
}

@test "an OCD_IMAGE that looks like a docker option never reaches docker" {
    ready_project
    local cmd
    for cmd in run shell status; do
        OCD_IMAGE=--privileged run_ocd $cmd
        [ "$status" -eq 1 ] || fail "$cmd: $output"
        assert_output_contains "OCD_IMAGE: '--privileged' is not a valid image name"
    done
    refute_called docker image inspect
    refute_called docker run
}

@test "a missing opencode config dir is an error" {
    ready_project
    rm -r "$OCD_HOME/config/opencode"
    local cmd
    for cmd in run shell; do
        run_ocd $cmd
        [ "$status" -eq 1 ]
        assert_output_contains "$OCD_HOME/config/opencode not found"
        assert_output_contains "It is created by install.sh"
    done
    refute_called docker run
    [ ! -e "$OCD_HOME/config/opencode" ]
}

@test "the user's own ~/.config/opencode is not used" {
    ready_project
    rm -r "$HOME/.config/opencode"
    run_ocd run
    assert_success
    last_call docker run
    refute_arg "$HOME/.config/opencode:/home/ocd/.config/opencode:ro"
}

@test "plain ocd with the container already running is a clear error" {
    ready_project
    mock_running ocd-proj
    run_ocd run
    [ "$status" -eq 1 ]
    assert_output_contains "container 'ocd-proj' is already running"
    assert_output_contains "use 'ocd shell'"
    assert_output_contains "'ocd stop'"
    refute_called docker run
    refute_called docker exec
}

@test "plain ocd in a terminal with the container running asks, and by default leaves it" {
    ready_project
    mock_running ocd-proj
    run_ocd_tty '\n' run
    [ "$status" -eq 1 ]
    assert_output_contains "container 'ocd-proj' is already running"
    assert_output_contains "use 'ocd shell' to open a shell in it instead"
    assert_output_contains "Stop it (ending that session) and start a new one? [y/N]"
    assert_output_contains "left running"
    refute_called docker stop -t 3 ocd-proj
    refute_called docker run
}

@test "plain ocd in a terminal stops the running container when answered yes, then starts" {
    ready_project
    mock_running ocd-proj
    run_ocd_tty 'y\n' run
    assert_success
    assert_called docker stop -t 3 ocd-proj
    assert_called docker run
}

@test "plain ocd in a terminal waits for the stopped container to be removed before starting" {
    # "docker run --rm" removes a stopped container asynchronously; until it is gone its name is
    # taken, and "docker run --name" would fail with a name conflict.
    ready_project
    mock_running ocd-proj
    mock_remove_delay 3
    run_ocd_tty 'y\n' run
    assert_success
    assert_called docker stop -t 3 ocd-proj
    assert_called sleep 0.25
    assert_called docker run
    refute_output_contains "already in use"
}

@test "the docker commands are shown before they run" {
    ready_project
    run_ocd run
    assert_success
    assert_output_contains "ocd: \$ docker image inspect --format"
    assert_output_contains "ocd: \$ docker run --rm -it --init --name ocd-proj"
    assert_output_contains "-e COLORTERM= -e TERM_PROGRAM= "
    assert_output_contains " ocd-img"
}

@test "shown commands include secret names but never their values" {
    ready_project
    mock_keychain opencode-api-key "oc_sk_s3cret"
    enable_secrets OPENCODE_API_KEY
    run_ocd run
    assert_success
    assert_output_contains "ocd: \$ security find-generic-password -s ocd -a opencode-api-key -w"
    assert_output_contains " -e OPENCODE_API_KEY "
    refute_output_contains s3cret
}

@test "shell shows the docker exec command when the container is running" {
    ready_project
    mock_running ocd-proj
    run_ocd shell -- -c ls
    assert_success
    assert_output_contains "ocd: \$ docker exec -it -w $PROJECT ocd-proj bash -c ls"
}

@test "stop stops the running container" {
    ready_project
    mock_running ocd-proj
    run_ocd stop
    assert_success
    assert_called docker stop -t 3 ocd-proj
    assert_output_contains "stopped container 'ocd-proj'"
}

@test "stop waits for the stopped container to be removed" {
    ready_project
    mock_running ocd-proj
    mock_remove_delay 3
    run_ocd stop
    assert_success
    assert_called sleep 0.25
    [ ! -s "$MOCK_DIR/removing" ] || fail "container not removed yet: $(cat "$MOCK_DIR/removing")"
    assert_output_contains "stopped container 'ocd-proj'"
    # The commands as the user would type them, and the poll shown once, not on every try.
    assert_output_contains "ocd: \$ docker stop -t 3 ocd-proj"
    refute_output_contains "run_cmd"
    [ "$(grep -c "^ocd: \$ docker inspect --type container ocd-proj\$" <<< "$output")" -eq 1 ] || fail "$output"
}

@test "stop fails when the stopped container is not removed in time" {
    ready_project
    mock_running ocd-proj
    mock_remove_delay 100
    run_ocd stop
    [ "$status" -eq 1 ]
    assert_output_contains "container 'ocd-proj' was stopped but not removed"
    assert_output_contains "docker rm -f ocd-proj"
    refute_output_contains "stopped container 'ocd-proj';"
}

@test "stop with no running container does nothing" {
    ready_project
    run_ocd stop
    assert_success
    refute_called docker stop -t 3 ocd-proj
    assert_output_contains "not running"
}

@test "stop <dir> stops the container of the project in <dir>" {
    ready_project
    mock_running ocd-proj
    cd "$HOME"
    run_ocd stop "$PROJECT"
    assert_success
    assert_called docker stop -t 3 ocd-proj
    assert_output_contains "run 'ocd run $PROJECT' to start it again"
}

@test "stop takes no arguments after --" {
    ready_project
    run_ocd stop -- x
    [ "$status" -eq 1 ]
    refute_called docker stop -t 3 ocd-proj
}

# ---- only the project's own container (container_owner) -------------------------

OTHER_ID=fedcba9876543210fedcba9876543210

# Assert ocd refused to touch container <name>: status 1, the message, and no docker call
# that stops, removes, execs into or starts a container.
assert_refused_container() {
    [ "$status" -eq 1 ] || fail "expected status 1, got $status" "$output"
    assert_output_contains "container '$1' exists but is not this project's ocd container"
    assert_output_contains "check 'container' in $PROJECT/.ocd"
    refute_called docker stop
    refute_called docker rm
    refute_called docker exec
    refute_called docker run
}

@test "a running container of another project is never stopped, removed or exec'd into" {
    ready_project
    mock_running ocd-proj "$OTHER_ID"
    run_ocd stop
    assert_refused_container ocd-proj
    run_ocd shell
    assert_refused_container ocd-proj
    run_ocd run
    assert_refused_container ocd-proj
    run_ocd_tty 'y\n' run
    assert_refused_container ocd-proj
    refute_output_contains "Stop it"
}

@test "a running container that ocd did not start is never touched" {
    # e.g. postgres chosen as the container name in setup
    ready_project
    set_project_settings "image=ocd-img
container=postgres"
    mock_running postgres "" ""
    for cmd in stop shell run "shell --root"; do
        # shellcheck disable=SC2086 # split "shell --root" into its words
        run_ocd $cmd
        assert_refused_container postgres
    done
}

@test "an ocd container without ocd.project is not ours" {
    ready_project
    mock_running ocd-proj ""
    run_ocd stop
    assert_refused_container ocd-proj
}

@test "a stopped container of another project is not removed" {
    ready_project
    mock_exited ocd-proj "$OTHER_ID"
    run_ocd stop
    assert_refused_container ocd-proj
    run_ocd shell
    assert_refused_container ocd-proj
    grep -q '^ocd-proj' "$MOCK_DIR/exited"
}

@test "stop without any container removes nothing" {
    ready_project
    run_ocd stop
    assert_success
    refute_called docker rm
}

@test "the container is inspected as a container, not as an image or volume of that name" {
    ready_project
    run_ocd stop
    assert_called docker inspect --type container
}

@test "stop in a copy whose id belongs to another directory stops nothing" {
    # A cp -r copy has the original's id and container name until its first run.
    ready_project
    make_project_data "$TEST_ID" "$HOME/projects/orig"
    mock_running ocd-proj
    run_ocd stop
    [ "$status" -eq 1 ]
    assert_output_contains "belongs to $HOME/projects/orig; run 'ocd run' in a terminal"
    assert_output_contains "in a terminal to tell whether the project was moved or copied"
    refute_called docker stop
    refute_called docker inspect
}

@test "after 'copied', the original's running container is not this project's" {
    local orig=$HOME/projects/orig
    mkdir -p "$orig"
    ready_project
    write_settings "" "$orig"
    make_project_data "$TEST_ID" "$orig"
    mock_running ocd-proj   # the original's session, with the id both .ocd files have
    run_ocd_tty 'copied\nn\n' shell
    assert_refused_container ocd-proj
    [ "$(sed -n 's/^id=//p' .ocd)" != "$TEST_ID" ]
}

# ---- the rebuild notice for an old image -----------------------------------------
# The mock images are built 2026-11-20; mock_now sets the clock that many days later.

@test "no rebuild notice for an image of up to 14 days old" {
    ready_project
    run_ocd run
    assert_success
    refute_output_contains "was built"
    mock_now 14
    run_ocd run
    assert_success
    refute_output_contains "was built"
    assert_called docker run
}

@test "an image older than 14 days gets a notice to rebuild it, for run and shell" {
    ready_project
    mock_image debian:stable
    mock_now 15
    run_ocd run
    assert_success
    assert_output_contains "ocd: image 'ocd-img' was built 15 days ago; to update the agent and the other software in it:
ocd:   ocd image rebuild ocd-img"
    assert_called docker run
    run_ocd shell
    assert_success
    assert_output_contains "ocd image rebuild ocd-img"
}

@test "the rebuild notice names the image that runs: OCD_IMAGE" {
    ready_project
    mock_ocd_image other-img
    mock_now 30
    OCD_IMAGE=other-img run_ocd run
    assert_success
    assert_output_contains "image 'other-img' was built 30 days ago"
    assert_output_contains "ocd:   ocd image rebuild other-img"
}

@test "the rebuild notice of an image on a local base says to rebuild the base first" {
    write_settings
    make_project_data
    mock_image llm-control
    echo llm-control > "$MOCK_DIR/built_bases"
    mock_ocd_image ocd-img opencode llm-control
    mock_now 20
    run_ocd run
    assert_success
    assert_output_contains "ocd: image 'ocd-img' was built 20 days ago; to update the agent and the other software in it:
ocd:   1. rebuild its base image 'llm-control' yourself (it was built or tagged locally, so ocd can't pull it)
ocd:   2. then rebuild the image: ocd image rebuild ocd-img"
}

@test "the rebuild notice of a derived image says to rebuild its ocd image, then the image itself" {
    ready_project
    # Built FROM ocd-img with the user's own Dockerfile: it inherited ocd-img's labels.
    mock_ocd_image my-tools opencode debian:stable "" ocd-img:latest
    mock_now 20
    OCD_IMAGE=my-tools run_ocd run
    assert_success
    assert_output_contains "ocd: image 'my-tools' was built 20 days ago; to update the agent and the other software in it:
ocd:   1. rebuild the ocd image it is built FROM: ocd image rebuild ocd-img
ocd:   2. then rebuild or re-tag 'my-tools' from it (docker build --no-cache, as a cached build keeps the old image)"
}

@test "the rebuild notice falls back to ocd image rebuild when docker can't tell where the base came from" {
    ready_project
    mock_image debian:stable
    touch "$MOCK_DIR/no_identity"
    mock_now 20
    run_ocd run
    assert_success
    assert_output_contains "ocd:   ocd image rebuild ocd-img"
    refute_output_contains "can't evaluate field Identity"
    assert_called docker run
}

@test "no rebuild notice when the image's build date can't be read" {
    ready_project
    local f=$MOCK_DIR/labels/ocd-img_latest
    grep -v '^created=' "$f" > "$f.new" && mv "$f.new" "$f"
    mock_now 20
    run_ocd run
    assert_success
    refute_output_contains "was built"
    assert_called docker run
}
