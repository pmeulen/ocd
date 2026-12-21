#!/usr/bin/env bats
# Tests the codex agent: its image, running a codex project, its data dir, per-agent secrets
# and setup. Opencode and claude projects are covered by the other files; here they only show
# up to check the agents stay apart.

load test_helper

# The settings in the project data of a codex project.
CODEX_SETTINGS="image=ocd-codex-img
container=ocd-codex-proj"

data_dir() { printf '%s' "$OCD_HOME/projects/$TEST_ID"; }

# A codex project with settings, a data dir (without codex/) and an image.
codex_project() {
    write_settings
    mkdir -p "$(data_dir)"
    printf '%s\n' "$PROJECT" > "$(data_dir)/path"
    set_project_settings "$CODEX_SETTINGS"
    mock_ocd_image ocd-codex-img codex
}

# ---- the image -----------------------------------------------------------------

@test "the codex build context has a Dockerfile that installs codex's system config" {
    [ -f "$OCD_ROOT/codex/Dockerfile" ]
    grep -qx 'COPY config.toml /etc/codex/config.toml' "$OCD_ROOT/codex/Dockerfile"
    grep -qx 'ENTRYPOINT \["codex"\]' "$OCD_ROOT/codex/Dockerfile"
}

# Each setting is checked together with the TOML table it is in: in_table prints "in:<table>"
# for every line that is exactly <setting> ("in:" at the top level), and nothing when it is missing.
@test "the image's codex config turns off what can't work in an ocd container" {
    local config=$OCD_ROOT/codex/config.toml
    in_table() { awk -v want="$1" '/^\[/ { table = $0 } $0 == want { print "in:" table }' "$config"; }
    [ "$(in_table 'sandbox_mode = "danger-full-access"')" = "in:" ]
    [ "$(in_table 'check_for_update_on_startup = false')" = "in:" ]
    [ "$(in_table 'daemon_auto_start = false')" = "in:[features]" ]
    # Approvals stay at Codex's default.
    ! grep -q '^approval_policy' "$config" || fail "approval_policy is set"
}

@test "images and containers are named ocd-codex-*" {
    load_libs
    [ "$(image_name_for_base debian:stable codex)" = ocd-codex-debian-stable ]
    [ "$(container_name_for_project /x/Some_Project codex)" = ocd-codex-some-project ]
}

# ---- run -----------------------------------------------------------------------

@test "a codex project mounts its codex data dir as ~/.codex" {
    codex_project
    run_ocd run
    assert_success
    last_call docker run
    assert_args -v "$(data_dir)/codex:/home/ocd/.codex"
    assert_args --label ocd.agent=codex
    assert_args --name ocd-codex-proj
    [ "${CALL[${#CALL[@]}-1]}" = ocd-codex-img ]
    [[ "${CALL[*]}" != *"opencode"* ]] || fail "opencode mount: ${CALL[*]}"
    [[ "${CALL[*]}" != *"claude"* ]] || fail "claude mount or variable: ${CALL[*]}"
}

@test "a codex project needs no agent configuration in OCD_HOME" {
    codex_project
    rm -r "$OCD_HOME/config"
    run_ocd run
    assert_success
    assert_called docker run
}

@test "the codex data dir is created empty on the first run, and only that one" {
    codex_project
    run_ocd run
    assert_success
    [ -d "$(data_dir)/codex" ]
    [ -z "$(ls -A "$(data_dir)/codex")" ] || fail "not empty: $(ls -A "$(data_dir)/codex")"
    [ ! -e "$(data_dir)/data" ]
    [ ! -e "$(data_dir)/claude" ]
}

@test "an existing codex data dir is left alone" {
    codex_project
    mkdir -p "$(data_dir)/codex"
    echo 'model = "mine"' > "$(data_dir)/codex/config.toml"
    run_ocd run
    assert_success
    [ "$(cat "$(data_dir)/codex/config.toml")" = 'model = "mine"' ]
}

@test "ocd shell in a codex project runs bash in the codex image" {
    codex_project
    run_ocd shell
    assert_success
    last_call docker run
    assert_args --entrypoint bash ocd-codex-img
    assert_args -v "$(data_dir)/codex:/home/ocd/.codex"
}

@test "Apple Terminal workarounds are not for codex" {
    codex_project
    export TERM_PROGRAM=Apple_Terminal
    run_ocd run
    assert_success
    last_call docker run
    refute_arg OPENTUI_GRAPHICS=0
    assert_args -e TERM_PROGRAM=Apple_Terminal
}

@test "a project that switches to codex keeps its opencode data" {
    ready_project
    codex_project
    run_ocd run
    assert_success
    [ -d "$(data_dir)/data" ]
    [ -d "$(data_dir)/codex" ]
}

# ---- secrets -------------------------------------------------------------------

@test "a codex project gets only the secrets enabled for codex" {
    codex_project
    mock_keychain openai-api-key openai-value
    mock_keychain opencode-api-key opencode-value
    enable_codex_secrets OPENAI_API_KEY
    enable_secrets OPENCODE_API_KEY
    run_ocd run
    assert_success
    grep -qx "OPENAI_API_KEY=openai-value" "$MOCK_DIR/run_env"
    ! grep -q OPENCODE_API_KEY "$MOCK_DIR/run_env" || fail "OPENCODE_API_KEY passed: $(cat "$MOCK_DIR/run_env")"
}

@test "a secret enabled for codex that codex doesn't support is ignored" {
    codex_project
    mock_keychain anthropic-api-key v
    enable_codex_secrets ANTHROPIC_API_KEY
    run_ocd run
    assert_success
    assert_output_contains "ignoring unknown codex secret 'ANTHROPIC_API_KEY'"
}

@test "secret enable without --agent uses the agent of a codex project" {
    codex_project
    run_ocd secret enable OPENAI_API_KEY
    assert_success
    assert_output_contains "enable OPENAI_API_KEY for codex (the agent of this project)"
    [ "$(cat "$OCD_HOME/secrets.codex")" = OPENAI_API_KEY ]
    [ ! -e "$OCD_HOME/secrets.opencode" ]
}

@test "secret add enables OPENAI_API_KEY for opencode and codex, not for claude" {
    load_libs
    cd "$HOME"
    is_tty() { true; }
    run cmd_secret_add OPENAI_API_KEY <<< $'k3y\nk3y'
    [ "$status" -eq 0 ] || fail "$output"
    [[ $output == *"enabled OPENAI_API_KEY for opencode"* ]] || fail "$output"
    [[ $output == *"enabled OPENAI_API_KEY for codex"* ]] || fail "$output"
    [ "$(cat "$OCD_HOME/secrets.opencode")" = OPENAI_API_KEY ]
    [ "$(cat "$OCD_HOME/secrets.codex")" = OPENAI_API_KEY ]
    [ ! -e "$OCD_HOME/secrets.claude" ]
}

# ---- setup ---------------------------------------------------------------------

@test "setup of a new codex project creates its codex data and nothing else" {
    load_libs
    locate_project 2>/dev/null
    setup_id codex 2>/dev/null
    [ -d "$OCD_HOME/projects/$SETUP_ID/codex" ]
    [ ! -e "$OCD_HOME/projects/$SETUP_ID/data" ]
    [ ! -e "$OCD_HOME/projects/$SETUP_ID/claude" ]
}

@test "the codex setup notes tell where its data is and how to log in" {
    load_libs
    run codex_setup_notes /x/data
    assert_success
    assert_output_contains "/x/data/codex, outside the project"
    assert_output_contains "Sign in with Device Code"
    assert_output_contains "ocd secret add OPENAI_API_KEY"
}
