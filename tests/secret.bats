#!/usr/bin/env bats
# Tests ocd secret add | rm | list | enable | disable

# shellcheck disable=SC2030,SC2031,SC2329 # bats runs each test on its own, after setup (see "Lint" in DEVELOPMENT.md)
load test_helper

# The cwd is an opencode project, so "ocd secret enable|disable" work on the opencode enable-list.
# tests/claude.bats covers claude, --agent, both agents and running outside a project.
setup() {
    setup_sandbox
    ready_project
}

@test "secret without a subcommand prints its usage" {
    run_ocd secret
    [ "$status" -eq 1 ]
    assert_output_contains "usage:"
    assert_output_contains "ocd secret add <ENV_VAR>"
    assert_output_contains "ocd secret enable [--agent <agent>] <ENV_VAR>"
    run_ocd secret bogus
    [ "$status" -eq 1 ]
    assert_output_contains "unknown secret command 'bogus'"
    assert_output_contains "ocd secret add <ENV_VAR>"
}

@test "secret needs OCD_HOME" {
    export OCD_HOME=$BATS_TEST_TMPDIR/nope
    run_ocd secret list
    [ "$status" -eq 1 ]
    assert_output_contains "OCD_HOME=$OCD_HOME does not exist"
}

@test "secret add, rm, enable and disable need a variable name" {
    local sub
    for sub in add rm; do
        run_ocd secret $sub
        [ "$status" -eq 1 ]
        assert_output_contains "'ocd secret $sub' needs the env var of the secret; usage: ocd secret $sub <ENV_VAR>"
    done
    for sub in enable disable; do
        run_ocd secret $sub
        [ "$status" -eq 1 ]
        assert_output_contains "usage: ocd secret $sub [--agent <agent>] <ENV_VAR>"
    done
}

@test "secret add, rm, enable and disable reject unknown variables" {
    local sub
    for sub in add rm; do
        run_ocd secret $sub PATH
        [ "$status" -eq 1 ]
        assert_output_contains "unknown secret 'PATH'"
    done
    for sub in enable disable; do
        run_ocd secret $sub PATH
        [ "$status" -eq 1 ]
        assert_output_contains "unknown secret 'PATH'"
    done
}

@test "secret add and rm need the security tool" {
    without_tool security
    run_ocd secret rm OPENAI_API_KEY
    [ "$status" -eq 1 ]
    assert_output_contains "'security' keychain tool is not available"
}

@test "secret add needs a terminal" {
    run_ocd secret add OPENAI_API_KEY < /dev/null
    [ "$status" -eq 1 ]
    assert_output_contains "'ocd secret add' needs an interactive terminal"
    [ ! -f "$OCD_HOME/secrets.opencode" ]
}

@test "secret list shows every supported variable with its status" {
    mock_keychain openai-api-key v
    mock_keychain github-token v
    enable_secrets GITHUB_TOKEN XAI_API_KEY
    run_ocd secret list
    assert_success
    drop_shown_cmds
    [ "${lines[0]}" = "Secrets in the keychain, and the agents they are enabled for ($OCD_HOME/secrets.<agent>):" ]
    [[ ${lines[1]} == "ENV VAR"*"KEYCHAIN ITEM"*"STORED"*"OPENCODE"*"CLAUDE"*"DESCRIPTION" ]] || fail "${lines[1]}"
    [ "${#lines[@]}" -eq 21 ]   # title + header + 18 variables + hint
    [[ $output =~ OPENAI_API_KEY\ +ocd/openai-api-key\ +yes\ +no\ +- ]] || fail "$output"
    [[ $output =~ GITHUB_TOKEN\ +ocd/github-token\ +yes\ +yes\ +- ]] || fail "$output"
    [[ $output =~ XAI_API_KEY\ +ocd/xai-api-key\ +no\ +yes\ +- ]] || fail "$output"
    [[ $output =~ ANTHROPIC_API_KEY\ +ocd/anthropic-api-key\ +no\ +no\ +no ]] || fail "$output"
    [[ $output =~ CLAUDE_CODE_OAUTH_TOKEN\ +ocd/claude-code-oauth-token\ +no\ +-\ +no ]] || fail "$output"
    assert_output_contains "run 'ocd secret add <ENV_VAR>' to store a value in the keychain"
}

@test "secret list shows ? and the error when the keychain can't be read" {
    echo 36 > "$MOCK_DIR/keychain_error"
    run_ocd secret list
    assert_success
    assert_output_contains "ocd: security failed (exit status 36):"
    [[ $output =~ OPENAI_API_KEY\ +ocd/openai-api-key\ +\?\ +no ]] || fail "$output"
}

@test "secret list is sorted by variable name" {
    run_ocd secret list
    drop_shown_cmds
    local names=() i
    for ((i = 2; i < ${#lines[@]} - 1; i++)); do names+=("${lines[i]%% *}"); done
    [ "$(printf '%s\n' "${names[@]}")" = "$(printf '%s\n' "${names[@]}" | LC_ALL=C sort)" ]
}

@test "secret list works without the security tool" {
    without_tool security
    enable_secrets OPENAI_API_KEY
    run_ocd secret list
    assert_success
    [[ $output =~ OPENAI_API_KEY\ +ocd/openai-api-key\ +no\ +yes ]] || fail "$output"
}

@test "secret rm deletes the keychain item and disables the variable" {
    mock_keychain openai-api-key v
    mock_keychain github-token v
    enable_secrets GITHUB_TOKEN OPENAI_API_KEY XAI_API_KEY
    run_ocd_tty 'y\n' secret rm OPENAI_API_KEY
    assert_success
    assert_output_contains "deleted keychain item ocd/openai-api-key"
    assert_output_contains "disabled OPENAI_API_KEY for: opencode"
    ! grep -q openai-api-key "$MOCK_DIR/keychain" || fail "not deleted: $(cat "$MOCK_DIR/keychain")"
    grep -q github-token "$MOCK_DIR/keychain"
    [ "$(cat "$OCD_HOME/secrets.opencode")" = "$(printf 'GITHUB_TOKEN\nXAI_API_KEY')" ]
}

@test "secret rm fails, and changes nothing, when the keychain can't be read" {
    mock_keychain openai-api-key v
    enable_secrets OPENAI_API_KEY
    echo 36 > "$MOCK_DIR/keychain_error"
    run_ocd secret rm OPENAI_API_KEY
    [ "$status" -eq 1 ]
    assert_output_contains "ocd: security failed (exit status 36):"
    assert_output_contains "could not look up keychain item ocd/openai-api-key; nothing was changed"
    refute_output_contains "no keychain item"
    refute_called security delete-generic-password
    [ "$(cat "$OCD_HOME/secrets.opencode")" = OPENAI_API_KEY ]
}

@test "secret rm shows security's error when deleting fails" {
    mock_keychain openai-api-key v
    # Fail only the delete: the lookup before it runs first.
    security_bin=$SANDBOX_BIN/security
    rm "$security_bin"
    # shellcheck disable=SC2016 # $1 and $@ are the wrapper script's own arguments
    printf '#!/bin/bash\nif [ "$1" = delete-generic-password ]; then echo "security: denied" >&2; exit 51; fi\nexec %q "$@"\n' \
        "$TESTS_DIR/mocks/security" > "$security_bin"
    chmod +x "$security_bin"
    export NO_COLOR=1   # on a terminal ocd colors its messages
    run_ocd_tty 'y\n' secret rm OPENAI_API_KEY
    [ "$status" -eq 1 ]
    assert_output_contains "ocd: security failed (exit status 51):"
    assert_output_contains "ocd:   security: denied"
    assert_output_contains "deleting keychain item ocd/openai-api-key failed"
}

@test "secret rm of the only enabled variable leaves an empty list" {
    enable_secrets OPENAI_API_KEY
    run_ocd secret rm OPENAI_API_KEY
    assert_success
    assert_output_contains "no keychain item ocd/openai-api-key"
    [ -f "$OCD_HOME/secrets.opencode" ]
    [ ! -s "$OCD_HOME/secrets.opencode" ]
}

@test "secret rm without an enable-list does not create one" {
    mock_keychain openai-api-key v
    run_ocd_tty 'y\n' secret rm OPENAI_API_KEY
    assert_success
    [ ! -f "$OCD_HOME/secrets.opencode" ]
}

@test "list and rm read the enable-list the same way as run" {
    printf '# my keys\n  OPENAI_API_KEY  # mine\nGITHUB_TOKEN # gh\n\n' > "$OCD_HOME/secrets.opencode"
    run_ocd secret list
    [[ $output =~ OPENAI_API_KEY\ +ocd/openai-api-key\ +no\ +yes ]] || fail "$output"
    [[ $output =~ GITHUB_TOKEN\ +ocd/github-token\ +no\ +yes ]] || fail "$output"
    run_ocd secret rm OPENAI_API_KEY
    assert_success
    # only the line for OPENAI_API_KEY is gone; other lines and comments stay
    [ "$(cat "$OCD_HOME/secrets.opencode")" = "$(printf '# my keys\nGITHUB_TOKEN # gh\n')" ]
}

@test "secret commands work without docker" {
    without_tool docker
    run_ocd secret list
    assert_success
}

@test "secret subcommands reject extra arguments" {
    run_ocd secret list extra
    [ "$status" -eq 1 ]
    assert_output_contains "'ocd secret list' takes no arguments; usage: ocd secret list"
    run_ocd secret rm OPENAI_API_KEY GITHUB_TOKEN
    [ "$status" -eq 1 ]
    assert_output_contains "'ocd secret rm' takes at most one argument: the env var of the secret"
    run_ocd secret enable OPENAI_API_KEY GITHUB_TOKEN
    [ "$status" -eq 1 ]
    assert_output_contains "usage: ocd secret enable [--agent <agent>] <ENV_VAR>"
}

@test "secret rm does not show the output of the security tool" {
    mock_keychain openai-api-key v
    run_ocd_tty 'y\n' secret rm OPENAI_API_KEY
    assert_success
    refute_output_contains "attributes:"
    refute_output_contains "password has been deleted"
    assert_output_contains "deleted keychain item ocd/openai-api-key"
}

@test "secret list shows the keychain lookups before the table" {
    run_ocd secret list
    assert_success
    assert_output_contains 'ocd: $ security find-generic-password -s ocd -a openai-api-key'
    # 18 lookups, the title, then the header
    [[ ${lines[0]} == 'ocd: $ security find-generic-password'* ]] || fail "${lines[0]}"
    [[ ${lines[19]} == "ENV VAR"* ]] || fail "${lines[19]}"
}

@test "secret rm shows the security commands it runs" {
    mock_keychain openai-api-key v
    run_ocd_tty 'y\n' secret rm OPENAI_API_KEY
    assert_success
    assert_output_contains '$ security delete-generic-password -s ocd -a openai-api-key' # colored: no plain "ocd: " before it
}

@test "secret enable adds the variable to the project's agent, once" {
    mock_keychain openai-api-key v
    run_ocd secret enable OPENAI_API_KEY
    assert_success
    assert_output_contains "enabled OPENAI_API_KEY for opencode ($OCD_HOME/secrets.opencode)"
    refute_output_contains "does not exist yet"
    run_ocd secret enable OPENAI_API_KEY
    assert_success
    assert_output_contains "OPENAI_API_KEY is already enabled for opencode"
    [ "$(cat "$OCD_HOME/secrets.opencode")" = OPENAI_API_KEY ]
    refute_called security add-generic-password
}

@test "secret enable adds a line to a hand-edited enable-list without a newline at its end" {
    printf 'GITHUB_TOKEN # gh' > "$OCD_HOME/secrets.opencode"
    run_ocd secret enable OPENAI_API_KEY
    assert_success
    [ "$(cat "$OCD_HOME/secrets.opencode")" = "$(printf 'GITHUB_TOKEN # gh\nOPENAI_API_KEY')" ]
}

@test "secret enable of a variable that isn't stored warns, and enables it" {
    run_ocd secret enable OPENAI_API_KEY
    assert_success
    assert_output_contains "keychain item ocd/openai-api-key does not exist yet; store a value with: ocd secret add OPENAI_API_KEY"
    [ "$(cat "$OCD_HOME/secrets.opencode")" = OPENAI_API_KEY ]
}

@test "secret disable removes the variable from the enable-list and keeps the keychain item" {
    mock_keychain openai-api-key v
    enable_secrets GITHUB_TOKEN OPENAI_API_KEY
    run_ocd secret disable OPENAI_API_KEY
    assert_success
    assert_output_contains "disabled OPENAI_API_KEY for opencode ($OCD_HOME/secrets.opencode)"
    [ "$(cat "$OCD_HOME/secrets.opencode")" = GITHUB_TOKEN ]
    grep -q openai-api-key "$MOCK_DIR/keychain"
    run_ocd secret disable OPENAI_API_KEY
    assert_success
    assert_output_contains "OPENAI_API_KEY is not enabled for opencode"
}

@test "secret disable without an enable-list does not create one" {
    run_ocd secret disable OPENAI_API_KEY
    assert_success
    [ ! -f "$OCD_HOME/secrets.opencode" ]
}

@test "secret rm asks before deleting, and changes nothing when the answer is no" {
    mock_keychain openai-api-key v
    enable_secrets OPENAI_API_KEY
    run_ocd_tty '\n' secret rm OPENAI_API_KEY
    [ "$status" -eq 1 ]
    assert_output_contains "this deletes keychain item ocd/openai-api-key; its value can't be recovered"
    assert_output_contains "OPENAI_API_KEY is enabled for: opencode"
    assert_output_contains "Delete OPENAI_API_KEY? [y/N]"
    assert_output_contains "aborted; nothing was changed"
    grep -q openai-api-key "$MOCK_DIR/keychain"
    [ "$(cat "$OCD_HOME/secrets.opencode")" = OPENAI_API_KEY ]
    refute_called security delete-generic-password
}

@test "secret rm of a stored key needs a terminal" {
    mock_keychain openai-api-key v
    enable_secrets OPENAI_API_KEY
    run_ocd secret rm OPENAI_API_KEY
    [ "$status" -eq 1 ]
    assert_output_contains "'ocd secret rm' asks before deleting keychain item ocd/openai-api-key; run it in your terminal"
    grep -q openai-api-key "$MOCK_DIR/keychain"
    [ "$(cat "$OCD_HOME/secrets.opencode")" = OPENAI_API_KEY ]
}

@test "secret rm without a keychain item doesn't ask" {
    enable_secrets OPENAI_API_KEY
    run_ocd secret rm OPENAI_API_KEY
    assert_success
    refute_output_contains "Delete OPENAI_API_KEY?"
    assert_output_contains "no keychain item ocd/openai-api-key"
    [ ! -s "$OCD_HOME/secrets.opencode" ]
}
