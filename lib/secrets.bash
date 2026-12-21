# Secrets: API keys kept in the macOS login keychain and passed to the container as
# environment variables. The "ocd secret" command is lib/cmd_secret.bash.
# Sourced by bin/ocd; bash 3.2 compatible.
#
# Every agent has its own enable-list ($OCD_HOME/secrets.<agent>), so a key enabled for
# one agent never reaches the other. That matters for claude: with both ANTHROPIC_API_KEY
# and CLAUDE_CODE_OAUTH_TOKEN set it uses the API key (pay per use), not the subscription.
# The keychain items themselves are shared: ANTHROPIC_API_KEY is one item for every agent.

# The secrets ocd can pass to the containers, as "<ENV_VAR>:<keychain key>:<agents>:<description>".
# <agents> is a comma separated list of the agents the variable is offered to. The description
# is shown by "ocd secret list" and may contain ':'. A plain list, to keep it bash 3.2 compatible.
OCD_SECRET_DEFS=(
    "OPENCODE_API_KEY:opencode-api-key:opencode:OpenCode console service-account key (oc_sk_...) for opencode/* and opencode-go/* models"
    "OPENROUTER_API_KEY:openrouter-api-key:opencode:"
    "ANTHROPIC_API_KEY:anthropic-api-key:opencode,claude:Anthropic API key (sk-ant-api...); claude: pay-per-use API billing, wins over CLAUDE_CODE_OAUTH_TOKEN"
    "CLAUDE_CODE_OAUTH_TOKEN:claude-code-oauth-token:claude:Claude Pro/Max subscription token (sk-ant-oat...); create it with 'claude setup-token'"
    "AWS_ACCESS_KEY_ID:aws-access-key-id:opencode:"
    "AWS_BEARER_TOKEN_BEDROCK:aws-bearer-token-bedrock:opencode:"
    "AWS_SECRET_ACCESS_KEY:aws-secret-access-key:opencode:"
    "AWS_SESSION_TOKEN:aws-session-token:opencode:"
    "AZURE_OPENAI_API_KEY:azure-openai-api-key:opencode:"
    "DEEPSEEK_API_KEY:deepseek-api-key:opencode:"
    "GEMINI_API_KEY:gemini-api-key:opencode:"
    "GITHUB_TOKEN:github-token:opencode:"
    "GOOGLE_GENERATIVE_AI_API_KEY:google-generative-ai-api-key:opencode:"
    "GROQ_API_KEY:groq-api-key:opencode:"
    "MISTRAL_API_KEY:mistral-api-key:opencode:"
    "OPENAI_API_KEY:openai-api-key:opencode,codex:OpenAI API key (sk-...); codex: offered on its sign-in screen, then kept in the project's data"
    "PERPLEXITY_API_KEY:perplexity-api-key:opencode:"
    "XAI_API_KEY:xai-api-key:opencode:"
)
OCD_KEYCHAIN_SERVICE=ocd

# secret_file <agent>: print the enable-list of <agent>: one env var name per line.
secret_file() { printf '%s' "$OCD_HOME/secrets.$1"; }

# secret_known <name>: the definition of env var <name>: DEF_KEY (keychain key), DEF_AGENTS
# (the agents it is offered to, space separated) and DEF_DESC (description). Returns 1, with
# all three empty, for an unknown name.
# Sets: DEF_KEY DEF_AGENTS DEF_DESC
secret_known() {
    local def rest
    DEF_KEY='' DEF_AGENTS='' DEF_DESC=''
    for def in "${OCD_SECRET_DEFS[@]}"; do
        [ "${def%%:*}" = "$1" ] || continue
        rest=${def#*:}
        DEF_KEY=${rest%%:*}
        rest=${rest#*:}
        DEF_AGENTS=${rest%%:*}
        DEF_AGENTS=${DEF_AGENTS//,/ }
        # shellcheck disable=SC2034 # read by secret_list (lib/cmd_secret.bash)
        DEF_DESC=${rest#*:}
        return 0
    done
    return 1
}

# secret_def <agent> <name>: secret_known, but also returns 1 when <agent> doesn't support <name>.
# Sets: DEF_KEY DEF_AGENTS DEF_DESC
secret_def() {
    secret_known "$2" || return 1
    case " $DEF_AGENTS " in
        *" $1 "*) return 0 ;;
    esac
    return 1
}

# Print every env var name ocd knows, one per line.
all_secret_names() {
    local def
    for def in "${OCD_SECRET_DEFS[@]}"; do printf '%s\n' "${def%%:*}"; done
}

# True when the macOS keychain tool is available.
have_security() { command -v security >/dev/null 2>&1; }

# "security find-generic-password" exits with this status (errSecItemNotFound) when there is
# no such item. Any other failure (a locked keychain, a denied access prompt) is an error,
# reported rather than taken as "not stored".
SECURITY_NOT_FOUND=44
# Its status when the user cancels the keychain's password prompt; it prints nothing then.
SECURITY_CANCELED=128

# keychain_item <key>: print the name of keychain item <key>, as ocd shows it: service/key.
keychain_item() { printf '%s' "$OCD_KEYCHAIN_SERVICE/$1"; }

# keychain_has <key>: 0 when keychain item <key> exists under the ocd service, 1 when it
# doesn't (or there is no keychain tool), 2 when the lookup failed (already reported).
keychain_has() {
    local status=0
    have_security || return 1
    run_expect "$SECURITY_NOT_FOUND" security find-generic-password -s "$OCD_KEYCHAIN_SERVICE" -a "$1" \
        >/dev/null || status=$?
    case "$status" in
        0) return 0 ;;
        "$SECURITY_NOT_FOUND") return 1 ;;
        *) return 2 ;;
    esac
}

# Print the value of keychain item <key>. Fails with SECURITY_NOT_FOUND when it doesn't exist;
# another failure is reported.
keychain_get() {
    run_expect "$SECURITY_NOT_FOUND" security find-generic-password -s "$OCD_KEYCHAIN_SERVICE" -a "$1" -w
}

# keychain_delete <key>: delete keychain item <key>. security prints the deleted item's
# attributes on stdout: not worth showing.
keychain_delete() {
    run_checked security delete-generic-password -s "$OCD_KEYCHAIN_SERVICE" -a "$1" >/dev/null
}

# The name on one line of the enable-list: without '#' comment and surrounding whitespace.
secret_line_name() { trim "${1%%#*}"; }

# enabled_secrets <agent>: print the names in the enable-list of <agent>, one per line
# (unvalidated; may be unknown names).
enabled_secrets() {
    local file line name
    file=$(secret_file "$1")
    [ -f "$file" ] || return 0
    while IFS= read -r line || [ -n "$line" ]; do
        name=$(secret_line_name "$line")
        [ -z "$name" ] || printf '%s\n' "$name"
    done < "$file"
}

# secret_enabled <agent> <name>: true when <name> is listed in the enable-list of <agent>.
# Not grep -q: it exits at the first match, and if enabled_secrets is still printing, the
# closed pipe fails the writer, so with pipefail the pipeline fails though the name is listed
# (seen when the machine is busy).
secret_enabled() {
    enabled_secrets "$1" | grep -xF -- "$2" >/dev/null
}

# enable_secret <agent> <name>: add <name> to the enable-list of <agent>. The list may have been
# edited by hand: when its last line has no newline, one is added first, or <name> would be
# appended to that line. ($(...) drops a trailing newline, so it is empty when there is one.)
enable_secret() {
    local file
    file=$(secret_file "$1")
    if [ -s "$file" ] && [ -n "$(tail -c 1 "$file")" ]; then
        echo >> "$file" || die "could not write $file"
    fi
    printf '%s\n' "$2" >> "$file" || die "could not write $file"
}

# disable_secret <agent> <name>: remove every line naming <name> from the enable-list of
# <agent>; other lines (and comments) stay.
disable_secret() {
    local file line
    file=$(secret_file "$1")
    while IFS= read -r line || [ -n "$line" ]; do
        [ "$(secret_line_name "$line")" = "$2" ] || printf '%s\n' "$line"
    done < "$file" > "$file.tmp" || die "could not write $file.tmp"
    mv "$file.tmp" "$file" || die "could not rename $file.tmp to $file"
}

# warn_claude_auth_conflict <agent>: claude prefers ANTHROPIC_API_KEY over
# CLAUDE_CODE_OAUTH_TOKEN. Someone who enabled both most likely expects the subscription to be
# used, and would be billed for API use instead.
warn_claude_auth_conflict() {
    [ "$1" = claude ] || return 0
    if ! { secret_enabled claude ANTHROPIC_API_KEY && secret_enabled claude CLAUDE_CODE_OAUTH_TOKEN; }; then
        return 0
    fi
    warn "both ANTHROPIC_API_KEY and CLAUDE_CODE_OAUTH_TOKEN are enabled for claude; claude uses" \
         "ANTHROPIC_API_KEY (API billing), not your subscription. Disable one with: ocd secret disable --agent claude <VAR>"
}

# The claude secret that conflicts with <name> as warn_claude_auth_conflict describes; empty when none.
claude_auth_rival() {
    case "$1" in
        ANTHROPIC_API_KEY)       printf CLAUDE_CODE_OAUTH_TOKEN ;;
        CLAUDE_CODE_OAUTH_TOKEN) printf ANTHROPIC_API_KEY ;;
    esac
}

# load_secrets <agent>: export every enabled secret of <agent> from the keychain and append a
# bare "-e NAME" per secret to the SECRET_ARGS array. Every name in the enable-list is validated
# against the hardcoded OCD_SECRET_DEFS map, so only known variables can be selected. Docker gets
# only the name, so the value never appears in docker's arguments (ps).
# Sets: SECRET_ARGS
load_secrets() {
    local agent=$1 file name item value status
    file=$(secret_file "$agent")
    SECRET_ARGS=()
    [ -f "$file" ] || return 0
    if ! have_security; then
        warn "'security' (macOS keychain) not available; skipping $file"
        return 0
    fi
    warn_claude_auth_conflict "$agent"
    while IFS= read -r name; do
        if ! secret_def "$agent" "$name"; then
            warn "ignoring unknown $agent secret '$name' in $file"
            continue
        fi
        item=$(keychain_item "$DEF_KEY")
        status=0
        value=$(keychain_get "$DEF_KEY") || status=$?
        if [ "$status" -eq 0 ] && [ -n "$value" ]; then
            export "$name=$value"
            SECRET_ARGS+=(-e "$name")
        elif [ "$status" -eq 0 ] || [ "$status" -eq "$SECURITY_NOT_FOUND" ]; then
            warn "'$name' is enabled in $file but keychain item $item was not found; skipping"
        else
            # Not skipped like a missing item: that one is a choice the user made (and is told
            # about), this is probably a locked keychain or a denied prompt, and the agent's
            # full-screen UI would wipe a warning before it is read.
            if [ "$status" -eq "$SECURITY_CANCELED" ]; then
                die "access to keychain item $item for '$name' was refused (the keychain prompt was cancelled); run again and allow it, or remove '$name' from $file"
            else
                die "could not read keychain item $item for '$name'; unlock the keychain (and allow access), or remove '$name' from $file"
            fi
        fi
    done < <(enabled_secrets "$agent")
}
