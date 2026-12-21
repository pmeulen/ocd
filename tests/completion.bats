#!/usr/bin/env bats
# Tests shell completion: "ocd __complete" (cli_complete in lib/cli.bash) and the bash wrapper
# completion/ocd.bash. The zsh wrapper (completion/ocd.zsh) needs zsh, which the test image
# doesn't have.

load test_helper

# complete <word>...: run "ocd __complete" for the command line "ocd <word>...", completing the
# last <word> (give '' to complete a new word). $output is the reply, $lines its lines.
complete() {
    run_ocd __complete "$#" ocd "$@"
    assert_success
}

# assert_reply <line>...: the reply is exactly <line>... (the type first).
assert_reply() {
    local want got
    want=$(printf '%s\n' "$@")
    got=$(printf '%s\n' "${lines[@]}")
    [ "$got" = "$want" ] || fail "reply: $(printf '%s ' "${lines[@]}"), want: $*"
}

@test "complete the commands, from CLI_COMMANDS, without the ls alias" {
    complete ''
    assert_reply words status run shell stop setup image project prune secret help
    complete s
    assert_reply words status shell stop setup secret
    complete -v se
    assert_reply words setup secret
    complete -
    assert_reply words -v --verbose -h --help
}

@test "complete the commands of a group, also after its ls alias" {
    complete image ''
    assert_reply words list build rebuild
    complete secret e
    assert_reply words enable
    complete image ls ''
    assert_reply none
}

@test "complete a project directory" {
    complete run ''
    assert_reply dirs
    complete stop pro
    assert_reply dirs
    complete run . ''
    assert_reply words --
}

@test "complete the ocd images, as .ocd names them" {
    mock_ocd_image ocd-debian
    mock_ocd_image ocd-alpine:dev
    complete image rebuild ''
    assert_reply words ocd-alpine:dev ocd-debian
    complete image rebuild ocd-d
    assert_reply words ocd-debian
}

@test "complete no images without docker, quietly" {
    touch "$MOCK_DIR/daemon_down"
    complete image rebuild ''
    assert_reply none
}

@test "complete the secrets" {
    complete secret add ANTH
    assert_reply words ANTHROPIC_API_KEY
    complete secret enable --agent claude CLAUDE
    assert_reply words CLAUDE_CODE_OAUTH_TOKEN
}

@test "complete an option and its value, in all forms" {
    complete secret enable -
    assert_reply words --agent
    complete secret enable --agent ''
    assert_reply words opencode claude codex
    # bash splits "--agent=c" at the "="; zsh doesn't.
    complete secret enable --agent = c
    assert_reply words claude codex
    complete secret enable --agent =
    assert_reply words opencode claude codex
    complete secret enable --agent=cl
    assert_reply words claude
    complete secret enable --agent claude -
    assert_reply none
    complete image rebuild ocd-x ''
    assert_reply words --packages --
    complete image rebuild --packages ''
    assert_reply none
    # After the option and its value, in each form: the positional argument is still open.
    complete secret enable --agent=claude CLAUDE
    assert_reply words CLAUDE_CODE_OAUTH_TOKEN
    complete secret enable --agent = claude CLAUDE
    assert_reply words CLAUDE_CODE_OAUTH_TOKEN
    # A flag takes no value: what follows it is completed as without it.
    complete shell -
    assert_reply words --root --privileged --
    complete shell --root ''
    assert_reply dirs
    complete shell --root -
    assert_reply words --privileged --
    # An option that is given is not offered again.
    complete image rebuild --packages jq -
    assert_reply words --
    complete image rebuild --packages=jq -
    assert_reply words --
    complete secret enable --agent claude ANTHROPIC_API_KEY ''
    assert_reply none
}

@test "complete nothing after --, for an unknown command, or with a bad index" {
    complete run -- ''
    assert_reply none
    complete sheell ''
    assert_reply none
    run_ocd __complete x ocd
    assert_success
    assert_reply none
    run_ocd __complete 7 ocd
    assert_success
    assert_reply none
}

@test "every kind of argument can be completed" {
    load_libs
    local row spec kind
    for row in "${CLI_COMMANDS[@]}"; do
        IFS='|' read -r _ spec _ <<< "$row"
        cli_spec "$spec"
        for kind in ${SPEC_KINDS[@]+"${SPEC_KINDS[@]}"}; do
            declare -F "cli_complete_$kind" >/dev/null || fail "no cli_complete_$kind"
        done
    done
}

# bash_complete <bash> <word>...: complete the last <word> with completion/ocd.bash in <bash>.
# $output is COMPREPLY, one per line. compopt only works while bash completes for real, so a
# stub records its calls in $MOCK_DIR/compopt.
bash_complete() {
    local sh=$1 bin
    shift
    bin=$(dirname "$OCD_SCRIPT")
    # shellcheck disable=SC2016 # the script is expanded by the inner shell
    run /usr/bin/env PATH="$bin:$SANDBOX_BIN" MOCK_DIR="$MOCK_DIR" "$sh" -c '
        . "$0"
        ! type compopt >/dev/null 2>&1 || compopt() { echo "$*" >> "$MOCK_DIR/compopt"; }
        COMP_WORDS=(ocd "$@") COMP_CWORD=$#
        _ocd
        [ "${#COMPREPLY[@]}" -eq 0 ] || printf "%s\n" "${COMPREPLY[@]}"' \
        "$OCD_ROOT/completion/ocd.bash" "$@" </dev/null
    assert_success
}

# complete_spec <bash>: the "complete" line completion/ocd.bash registers in <bash>.
complete_spec() {
    # shellcheck disable=SC2016 # $0 is expanded by the inner shell
    run "$1" -c '. "$0"; complete -p ocd' "$OCD_ROOT/completion/ocd.bash"
    assert_success
}

@test "the bash completion completes words and directories, in bash 3.2 and 5" {
    local sh
    mkdir "$PROJECT/sub dir" "$PROJECT/other"
    touch "$PROJECT/file"
    for sh in /usr/local/bin/bash /bin/bash; do
        [ -x "$sh" ] || continue
        bash_complete "$sh" secret ''
        assert_reply list add rm enable disable
        bash_complete "$sh" run s
        assert_reply "sub dir"
        bash_complete "$sh" run -- ''
        [ -z "$output" ] || fail "$sh: COMPREPLY: $output"
    done
}

@test "bash 4+ escapes only the directories (compopt), bash 3.2 every reply" {
    [ -x /usr/local/bin/bash ] || skip "no bash 3.2"
    [ -x /bin/bash ] || skip "no bash 5"
    complete_spec /usr/local/bin/bash
    assert_output_contains "-o filenames"
    complete_spec /bin/bash
    refute_output_contains "filenames"
    bash_complete /bin/bash secret ''
    [ ! -e "$MOCK_DIR/compopt" ] || fail "compopt for words: $(cat "$MOCK_DIR/compopt")"
    bash_complete /bin/bash run ''
    [ "$(cat "$MOCK_DIR/compopt")" = "-o filenames" ] || fail "compopt: $(cat "$MOCK_DIR/compopt" 2>/dev/null)"
}
