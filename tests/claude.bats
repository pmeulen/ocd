#!/usr/bin/env bats
# Tests the claude agent: the agent of an image, names, running a claude project,
# seeding its data dir, per-agent secrets and the setup questions. Opencode projects are
# covered by the other files; here they only show up to check the agents stay apart.

# shellcheck disable=SC2030,SC2031,SC2329 # bats runs each test on its own, after setup (see "Lint" in DEVELOPMENT.md)
load test_helper

# The settings in the project data of a claude project.
CLAUDE_SETTINGS="image=ocd-claude-img
container=ocd-claude-proj"

data_dir() { printf '%s' "$OCD_HOME/projects/$TEST_ID"; }

# The templates install.sh puts in $OCD_HOME/config/claude.
claude_templates() {
    echo '{"hasCompletedOnboarding": true}' > "$OCD_HOME/config/claude/claude.json"
    echo '{"model": "template"}' > "$OCD_HOME/config/claude/settings.json"
}

# A claude project with settings, a data dir (without claude/) and an image.
claude_project() {
    write_settings
    mkdir -p "$(data_dir)"
    printf '%s\n' "$PROJECT" > "$(data_dir)/path"
    set_project_settings "$CLAUDE_SETTINGS"
    mock_ocd_image ocd-claude-img claude
    claude_templates
}

# ---- settings and names --------------------------------------------------------

@test "the agent of a project is the agent of its image" {
    claude_project
    run_ocd run
    assert_success
    last_call docker run
    assert_args --label ocd.agent=claude
    assert_args -e CLAUDE_CONFIG_DIR=/home/ocd/.claude
}

@test "OCD_IMAGE with another agent's image runs that agent, with its own data" {
    ready_project
    mock_ocd_image ocd-claude-img claude
    claude_templates
    OCD_IMAGE=ocd-claude-img run_ocd run
    assert_success
    last_call docker run
    assert_args --label ocd.agent=claude
    [ "${CALL[${#CALL[@]}-1]}" = ocd-claude-img ]
    [ -d "$(data_dir)/claude" ]
    [ -d "$(data_dir)/data" ]
}

@test "images and containers are named ocd-<agent>-*" {
    load_libs
    [ "$(image_name_for_base debian:stable claude)" = ocd-claude-debian-stable ]
    [ "$(image_name_for_base ghcr.io/x/php85 claude)" = ocd-claude-php85 ]
    [ "$(container_name_for_project /x/Some_Project claude)" = ocd-claude-some-project ]
    [ "$(image_name_for_base debian:stable opencode)" = ocd-opencode-debian-stable ]
    [ "$(container_name_for_project /x/p opencode)" = ocd-opencode-p ]
}

# ---- build ---------------------------------------------------------------------

@test "the claude build context has a Dockerfile and the templates" {
    [ -f "$OCD_ROOT/claude/Dockerfile" ]
    [ -f "$OCD_ROOT/claude/claude.json.dist" ]
    [ -f "$OCD_ROOT/claude/settings.json.dist" ]
    grep -q '"hasCompletedOnboarding": true' "$OCD_ROOT/claude/claude.json.dist"
    python3 -c 'import json, sys; json.load(open(sys.argv[1]))' "$OCD_ROOT/claude/settings.json.dist"
}

# ---- run -----------------------------------------------------------------------

@test "a claude project mounts its claude data dir as CLAUDE_CONFIG_DIR" {
    claude_project
    run_ocd run
    assert_success
    last_call docker run
    assert_args -e CLAUDE_CONFIG_DIR=/home/ocd/.claude
    assert_args -v "$(data_dir)/claude:/home/ocd/.claude"
    assert_args --label ocd.agent=claude
    assert_args --name ocd-claude-proj
    [ "${CALL[${#CALL[@]}-1]}" = ocd-claude-img ]
    [[ "${CALL[*]}" != *".config/opencode"* ]] || fail "opencode config mounted: ${CALL[*]}"
    [[ "${CALL[*]}" != *".local/share/opencode"* ]] || fail "opencode data mounted: ${CALL[*]}"
}

@test "a claude project does not need the opencode config" {
    claude_project
    rm -r "$OCD_HOME/config/opencode"
    run_ocd run
    assert_success
    assert_called docker run
}

@test "the claude data dir is created from the templates on the first run" {
    claude_project
    run_ocd run
    assert_success
    [ "$(cat "$(data_dir)/claude/.claude.json")" = '{"hasCompletedOnboarding": true}' ]
    [ "$(cat "$(data_dir)/claude/settings.json")" = '{"model": "template"}' ]
    # only claude's subdir: the opencode ones are not created for a claude project
    [ ! -e "$(data_dir)/data" ]
}

@test "an existing claude data dir is never seeded again" {
    claude_project
    mkdir -p "$(data_dir)/claude"
    echo '{"mine": 1}' > "$(data_dir)/claude/.claude.json"
    run_ocd run
    assert_success
    [ "$(cat "$(data_dir)/claude/.claude.json")" = '{"mine": 1}' ]
    [ ! -e "$(data_dir)/claude/settings.json" ]
}

@test "without templates the claude data dir is created empty, with a warning" {
    claude_project
    rm "$OCD_HOME/config/claude/claude.json" "$OCD_HOME/config/claude/settings.json"
    run_ocd run
    assert_success
    assert_output_contains "$OCD_HOME/config/claude/claude.json not found; not seeding .claude.json"
    [ -d "$(data_dir)/claude" ]
}

@test "Apple Terminal workarounds are for opencode only" {
    claude_project
    export TERM_PROGRAM=Apple_Terminal
    run_ocd run
    assert_success
    last_call docker run
    refute_arg OPENTUI_GRAPHICS=0
    refute_arg OPENTUI_FORCE_EXPLICIT_WIDTH=0
    assert_args -e TERM_PROGRAM=Apple_Terminal
}

@test "ocd shell in a claude project runs bash in the claude image" {
    claude_project
    run_ocd shell
    assert_success
    last_call docker run
    assert_args --entrypoint bash ocd-claude-img
    assert_args -e CLAUDE_CONFIG_DIR=/home/ocd/.claude
}

@test "a project that switches to claude keeps its opencode data" {
    ready_project
    claude_project
    run_ocd run
    assert_success
    [ -d "$(data_dir)/data" ]
    [ -d "$(data_dir)/claude" ]
}

# ---- secrets -------------------------------------------------------------------

@test "a claude project gets only the secrets enabled for claude" {
    claude_project
    mock_keychain claude-code-oauth-token oauth-value
    mock_keychain openai-api-key openai-value
    enable_claude_secrets CLAUDE_CODE_OAUTH_TOKEN
    enable_secrets OPENAI_API_KEY
    run_ocd run
    assert_success
    grep -qx "CLAUDE_CODE_OAUTH_TOKEN=oauth-value" "$MOCK_DIR/run_env"
    ! grep -q OPENAI_API_KEY "$MOCK_DIR/run_env" || fail "OPENAI_API_KEY passed: $(cat "$MOCK_DIR/run_env")"
}

@test "an opencode project does not get the secrets enabled for claude" {
    ready_project
    mock_keychain anthropic-api-key v
    enable_claude_secrets ANTHROPIC_API_KEY
    run_ocd run
    assert_success
    [ ! -f "$MOCK_DIR/run_env" ] || ! grep -q ANTHROPIC_API_KEY "$MOCK_DIR/run_env"
}

@test "a secret enabled for claude that claude doesn't support is ignored" {
    claude_project
    mock_keychain openai-api-key v
    enable_claude_secrets OPENAI_API_KEY
    run_ocd run
    assert_success
    assert_output_contains "ignoring unknown claude secret 'OPENAI_API_KEY'"
}

@test "claude with both the API key and the subscription token warns about billing" {
    claude_project
    mock_keychain anthropic-api-key k
    mock_keychain claude-code-oauth-token t
    enable_claude_secrets ANTHROPIC_API_KEY CLAUDE_CODE_OAUTH_TOKEN
    run_ocd run
    assert_success
    assert_output_contains "claude uses ANTHROPIC_API_KEY (API billing), not your subscription"
}

@test "secret list shows a column per agent, '-' where the agent doesn't support it" {
    claude_project
    enable_claude_secrets CLAUDE_CODE_OAUTH_TOKEN
    enable_secrets ANTHROPIC_API_KEY
    run_ocd secret list
    assert_success
    [[ $output =~ CLAUDE_CODE_OAUTH_TOKEN\ +ocd/claude-code-oauth-token\ +no\ +-\ +yes\ +-\ +Claude\ Pro/Max\ subscription ]] || fail "$output"
    [[ $output =~ ANTHROPIC_API_KEY\ +ocd/anthropic-api-key\ +no\ +yes\ +no\ +- ]] || fail "$output"
    [[ $output =~ OPENAI_API_KEY\ +ocd/openai-api-key\ +no\ +no\ +-\ +no ]] || fail "$output"
}

@test "secret list warns when claude has both the API key and the subscription token" {
    enable_claude_secrets CLAUDE_CODE_OAUTH_TOKEN ANTHROPIC_API_KEY
    run_ocd secret list
    assert_success
    assert_output_contains "claude uses ANTHROPIC_API_KEY (API billing), not your subscription"
}

@test "secret takes --agent only after enable and disable" {
    run_ocd secret --agent opencode enable OPENAI_API_KEY
    [ "$status" -eq 1 ]
    assert_output_contains "unknown secret command '--agent'"
    local sub
    for sub in list "add OPENAI_API_KEY" "rm OPENAI_API_KEY"; do
        # shellcheck disable=SC2086
        run_ocd secret $sub --agent opencode
        [ "$status" -eq 1 ]
        assert_output_contains "takes no option '--agent'"
    done
}

@test "secret enable uses --agent, which overrides the project's agent" {
    claude_project
    run_ocd secret enable --agent opencode ANTHROPIC_API_KEY
    assert_success
    assert_output_contains "enabled ANTHROPIC_API_KEY for opencode"
    [ "$(cat "$OCD_HOME/secrets.opencode")" = ANTHROPIC_API_KEY ]
    [ ! -e "$OCD_HOME/secrets.claude" ]
    run_ocd secret enable --agent=claude ANTHROPIC_API_KEY
    assert_success
    [ "$(cat "$OCD_HOME/secrets.claude")" = ANTHROPIC_API_KEY ]
}

@test "secret enable without --agent uses the project's agent" {
    claude_project
    run_ocd secret enable CLAUDE_CODE_OAUTH_TOKEN
    assert_success
    assert_output_contains "enable CLAUDE_CODE_OAUTH_TOKEN for claude (the agent of this project)"
    [ "$(cat "$OCD_HOME/secrets.claude")" = CLAUDE_CODE_OAUTH_TOKEN ]
}

@test "secret enable without --agent does not take the agent from an image in .ocd" {
    # The opencode agent writing the claude image into .ocd: the project's agent stays opencode.
    write_settings "id=$TEST_ID
image=ocd-claude-img"
    make_project_data
    mock_ocd_image ocd-img
    mock_ocd_image ocd-claude-img claude
    run_ocd secret enable ANTHROPIC_API_KEY
    [ "$status" -eq 1 ]
    assert_output_contains "unknown setting 'image' (allowed: id); not using it to choose the agent"
    assert_output_contains "not in an ocd project; tell which agent"
    [ ! -e "$OCD_HOME/secrets.claude" ]
}

@test "secret rejects an unknown agent" {
    run_ocd secret enable --agent nosuchagent OPENAI_API_KEY
    [ "$status" -eq 1 ]
    assert_output_contains "unknown agent 'nosuchagent'"
}

@test "secret enable and disable outside a project need --agent" {
    local sub
    cd "$HOME"
    for sub in enable disable; do
        run_ocd secret $sub ANTHROPIC_API_KEY
        [ "$status" -eq 1 ]
        assert_output_contains "not in an ocd project; tell which agent: ocd secret $sub --agent opencode|claude|codex ANTHROPIC_API_KEY"
    done
}

@test "secret enable rejects a variable the agent doesn't support" {
    claude_project
    run_ocd secret enable OPENAI_API_KEY
    [ "$status" -eq 1 ]
    assert_output_contains "unknown claude secret 'OPENAI_API_KEY'"
    [ ! -e "$OCD_HOME/secrets.claude" ]
}

@test "secret enable allows the billing conflict, with a warning" {
    mock_keychain anthropic-api-key k
    enable_claude_secrets CLAUDE_CODE_OAUTH_TOKEN
    run_ocd secret enable --agent claude ANTHROPIC_API_KEY
    assert_success
    assert_output_contains "claude uses ANTHROPIC_API_KEY (API billing), not your subscription"
    grep -qx ANTHROPIC_API_KEY "$OCD_HOME/secrets.claude"
}

@test "secret add enables the variable for every agent that supports it" {
    load_libs
    cd "$HOME"
    is_tty() { true; }
    run cmd_secret_add ANTHROPIC_API_KEY <<< $'k3y\nk3y'
    [ "$status" -eq 0 ] || fail "$output"
    [[ $output == *"enabled ANTHROPIC_API_KEY for opencode"* ]] || fail "$output"
    [[ $output == *"enabled ANTHROPIC_API_KEY for claude"* ]] || fail "$output"
    [[ $output == *"to keep it from an agent: ocd secret disable --agent <agent> ANTHROPIC_API_KEY"* ]] || fail "$output"
    [ "$(cat "$OCD_HOME/secrets.opencode")" = ANTHROPIC_API_KEY ]
    [ "$(cat "$OCD_HOME/secrets.claude")" = ANTHROPIC_API_KEY ]
    grep -q "anthropic-api-key" "$MOCK_DIR/keychain"
}

@test "secret add doesn't enable the API key for claude while the subscription token is enabled" {
    load_libs
    is_tty() { true; }
    enable_claude_secrets CLAUDE_CODE_OAUTH_TOKEN
    run cmd_secret_add ANTHROPIC_API_KEY <<< $'k3y\nk3y'
    [ "$status" -eq 0 ] || fail "$output"
    [[ $output == *"ANTHROPIC_API_KEY is not enabled for claude: CLAUDE_CODE_OAUTH_TOKEN is"* ]] || fail "$output"
    [[ $output == *"ocd secret disable --agent claude CLAUDE_CODE_OAUTH_TOKEN; ocd secret enable --agent claude ANTHROPIC_API_KEY"* ]] || fail "$output"
    [ "$(cat "$OCD_HOME/secrets.claude")" = CLAUDE_CODE_OAUTH_TOKEN ]
    [ "$(cat "$OCD_HOME/secrets.opencode")" = ANTHROPIC_API_KEY ]
}

@test "secret add doesn't enable the subscription token while claude has the API key enabled" {
    load_libs
    is_tty() { true; }
    enable_claude_secrets ANTHROPIC_API_KEY
    run cmd_secret_add CLAUDE_CODE_OAUTH_TOKEN <<< $'t0ken\nt0ken'
    [ "$status" -eq 0 ] || fail "$output"
    [[ $output == *"CLAUDE_CODE_OAUTH_TOKEN is not enabled for claude: ANTHROPIC_API_KEY is"* ]] || fail "$output"
    [[ $output != *"to keep it from an agent"* ]] || fail "$output"
    [ "$(cat "$OCD_HOME/secrets.claude")" = ANTHROPIC_API_KEY ]
    grep -q "claude-code-oauth-token" "$MOCK_DIR/keychain"
}

@test "secret rm disables the variable for every agent and deletes the keychain item" {
    mock_keychain anthropic-api-key v
    enable_secrets ANTHROPIC_API_KEY
    enable_claude_secrets ANTHROPIC_API_KEY
    run_ocd_tty 'y\n' secret rm ANTHROPIC_API_KEY
    assert_success
    assert_output_contains "disabled ANTHROPIC_API_KEY for: opencode claude"
    assert_output_contains "deleted keychain item ocd/anthropic-api-key"
    ! grep -q anthropic-api-key "$MOCK_DIR/keychain" || fail "not deleted"
    [ ! -s "$OCD_HOME/secrets.claude" ]
    [ ! -s "$OCD_HOME/secrets.opencode" ]
}

# ---- setup ---------------------------------------------------------------------

@test "ask_agent: Enter takes the default, numbers choose, names don't" {
    load_libs
    ask_agent opencode <<< ""
    [ "$NEW_AGENT" = opencode ]
    ask_agent opencode <<< "2" 2>/dev/null
    [ "$NEW_AGENT" = claude ]
    ask_agent claude <<< "" 2>/dev/null
    [ "$NEW_AGENT" = claude ]
    # It serves "ocd image build" too, which has no project.
    [ -z "${PROJECT_AGENT+x}" ] || fail "ask_agent set PROJECT_AGENT"
    run ask_agent opencode <<< $'claude\n2'
    [ "$status" -eq 0 ] || fail "$output"
    [[ $output == *"'claude' is not one of the choices"* ]] || fail "$output"
}

@test "ask_agent asks again after an invalid answer" {
    load_libs
    run ask_agent opencode <<< $'4\n1'
    [ "$status" -eq 0 ] || fail "$output"
    [[ $output == *"'4' is not one of the choices"* ]] || fail "$output"
    [[ $output == *"1) opencode"*"2) claude"*"3) codex"*"Coding agent to run [1]"* ]] || fail "$output"
}

@test "setup takes the current agent from the current image" {
    load_libs
    write_settings
    mkdir -p "$(data_dir)"
    set_project_settings "$CLAUDE_SETTINGS"
    current_settings "$PROJECT/.ocd" 2>/dev/null
    [ -z "$CUR_AGENT" ]
    [ "$CUR_IMAGE" = ocd-claude-img ]
    [ "$CUR_CONTAINER" = ocd-claude-proj ]
    mock_ocd_image ocd-claude-img claude
    current_settings "$PROJECT/.ocd" 2>/dev/null
    [ "$CUR_AGENT" = claude ]
}

@test "setup of a new claude project creates and seeds its claude data" {
    load_libs
    claude_templates
    locate_project 2>/dev/null
    setup_id claude 2>/dev/null
    [ -f "$OCD_HOME/projects/$SETUP_ID/claude/.claude.json" ]
    [ ! -e "$OCD_HOME/projects/$SETUP_ID/data" ]
}

@test "setup switching an opencode project to claude keeps the id and adds claude data" {
    load_libs
    ready_project
    claude_templates
    locate_project 2>/dev/null
    setup_id claude 2>/dev/null
    [ "$SETUP_ID" = "$TEST_ID" ]
    [ -d "$(data_dir)/data" ]
    [ -f "$(data_dir)/claude/.claude.json" ]
}
