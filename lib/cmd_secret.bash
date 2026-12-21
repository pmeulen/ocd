# "ocd secret": the API keys in the keychain and the per-agent enable-lists. The keychain
# access and passing the secrets to a container are lib/secrets.bash.
# Sourced by bin/ocd; bash 3.2 compatible.

# ocd secret add <VAR>: let security prompt for a value, store it in the keychain, and enable it
# for every agent that supports it. The trailing -w without a value makes security prompt for it
# (twice, and it checks that they match), so the value is never in an argument list (ps).
# run_cmd, not run_checked: that one holds back stderr until the command exits, which would hide
# a prompt written there. The label is the name Keychain Access shows.
secret_add() {
    local name=$1 key=$2 item value agent rival enabled=''
    item=$(keychain_item "$key")
    require_tty
    log "security asks twice for the value of $name (keychain item $item)"
    run_cmd security add-generic-password -s "$OCD_KEYCHAIN_SERVICE" -a "$key" -l "$OCD_KEYCHAIN_SERVICE $name" -U -w \
        || die "storing keychain item $item failed"
    # security stores an empty value too; it is useless, so don't keep or enable it.
    value=$(keychain_get "$key") || die "could not read back keychain item $item"
    if [ -z "$value" ]; then
        keychain_delete "$key" || die "empty value, and deleting keychain item $item failed"
        die "empty value; keychain item $item removed"
    fi
    log "stored keychain item $item"
    secret_known "$name"
    for agent in $DEF_AGENTS; do
        rival=''
        if [ "$agent" = claude ]; then rival=$(claude_auth_rival "$name"); fi
        if secret_enabled "$agent" "$name"; then
            log "$name was already enabled for $agent"
        elif [ -n "$rival" ] && secret_enabled "$agent" "$rival"; then
            # Not enabled on its own: that would silently switch claude between subscription
            # and API billing.
            warn "$name is not enabled for claude: $rival is, and with both claude uses" \
                 "ANTHROPIC_API_KEY (API billing), not your subscription. To use $name instead:" \
                 "ocd secret disable --agent claude $rival; ocd secret enable --agent claude $name"
        else
            enable_secret "$agent" "$name"
            log "enabled $name for $agent"
            enabled="$enabled $agent"
        fi
    done
    [ -z "$enabled" ] || log "to keep it from an agent: ocd secret disable --agent <agent> $name"
}

# ocd secret rm <VAR>: disable it for every agent and delete its keychain item, after asking: the
# value can't be recovered. Without an item there is nothing to lose, so no question. Nothing
# changes when the item can't be looked up or the answer is no.
secret_rm() {
    local name=$1 key=$2 item agent users='' status=0
    item=$(keychain_item "$key")
    keychain_has "$key" || status=$?
    [ "$status" -le 1 ] || die "could not look up keychain item $item; nothing was changed"
    secret_known "$name"
    for agent in $DEF_AGENTS; do
        if secret_enabled "$agent" "$name"; then users="$users $agent"; fi
    done
    if [ "$status" -eq 0 ]; then
        require_tty "asks before deleting keychain item $item"
        log "this deletes keychain item $item; its value can't be recovered"
        [ -z "$users" ] || log "$name is enabled for:$users"
        ask_yes_no "Delete $name?" n || die "aborted; nothing was changed"
    fi
    for agent in $users; do
        disable_secret "$agent" "$name"
    done
    if [ -n "$users" ]; then log "disabled $name for:$users"; fi
    if [ "$status" -eq 0 ]; then
        keychain_delete "$key" || die "deleting keychain item $item failed"
        log "deleted keychain item $item"
    else
        log "no keychain item $item"
    fi
}

# ocd secret enable <VAR>: add it to the enable-list of <agent>.
secret_enable() {
    local agent=$1 name=$2 key=$3 status=0
    if secret_enabled "$agent" "$name"; then
        log "$name is already enabled for $agent"
        return 0
    fi
    enable_secret "$agent" "$name"
    log "enabled $name for $agent ($(secret_file "$agent"))"
    if have_security; then keychain_has "$key" || status=$?; fi
    if [ "$status" -eq 1 ]; then
        warn "keychain item $(keychain_item "$key") does not exist yet; store a value with: ocd secret add $name"
    fi
    warn_claude_auth_conflict "$agent"
}

# ocd secret disable <VAR>: remove it from the enable-list of <agent>; the keychain item stays.
secret_disable() {
    local agent=$1 name=$2
    if ! secret_enabled "$agent" "$name"; then
        log "$name is not enabled for $agent"
        return 0
    fi
    disable_secret "$agent" "$name"
    log "disabled $name for $agent ($(secret_file "$agent"))"
}

# secret_list: show every variable ocd knows, its keychain item, whether it is stored, whether
# each agent has it enabled ('-': the agent doesn't support it) and its description.
secret_list() {
    # Look everything up first, so the keychain commands are shown before the
    # table instead of between its rows.
    local n agent stored enabled header rows=() row status
    header=$(printf '%-30s %-34s %-7s' "ENV VAR" "KEYCHAIN ITEM" "STORED")
    for agent in $OCD_AGENTS; do
        header="$header $(printf '%-8s' "$(printf '%s' "$agent" | tr '[:lower:]' '[:upper:]')")"
    done
    for n in $(all_secret_names | LC_ALL=C sort); do
        secret_known "$n"
        status=0
        keychain_has "$DEF_KEY" || status=$?
        case "$status" in
            0) stored=yes ;;
            1) stored=no ;;
            *) stored='?' ;;  # the lookup failed; its error is shown above the table
        esac
        row=$(printf '%-30s %-34s %-7s' "$n" "$(keychain_item "$DEF_KEY")" "$stored")
        for agent in $OCD_AGENTS; do
            case " $DEF_AGENTS " in
                *" $agent "*) if secret_enabled "$agent" "$n"; then enabled=yes; else enabled=no; fi ;;
                *) enabled=- ;;
            esac
            row="$row $(printf '%-8s' "$enabled")"
        done
        rows+=("$row $DEF_DESC")
    done
    echo "Secrets in the keychain, and the agents they are enabled for ($OCD_HOME/secrets.<agent>):"
    printf '%s %s\n' "$header" "DESCRIPTION"
    for row in "${rows[@]}"; do
        printf '%s\n' "$row"
    done
    warn_claude_auth_conflict claude
}

# Print the agent of the ocd project in the current directory: the agent of its image. Prints
# nothing when there is no (readable) .ocd or settings, or its image's agent can't be found out
# (no docker, no image). For "ocd secret" without --agent. No check_project: secret commands
# don't mount anything, and they should work from any directory.
# The image comes from the project data, not from .ocd: the agent can't choose which agent's
# secrets are changed. It can only put another id in .ocd, which it can't guess.
secret_project_agent() {
    local dir image
    dir=$(physical_dir .) || die "cannot access the current directory"
    settings_present "$dir/.ocd" || return 0
    if ! read_settings "$dir/.ocd" id; then
        warn "$SETTINGS_ERROR; not using it to choose the agent"
        return 0
    fi
    if ! read_settings "$(project_settings_file "$SETTINGS_ID")" image container; then
        warn "$SETTINGS_ERROR; not using it to choose the agent"
        return 0
    fi
    image=$SETTINGS_IMAGE
    if [ "$(docker_state)" != ok ]; then
        warn "can't tell the agent of this project: docker is not available or not running"
    elif is_ocd_image "$image"; then
        printf '%s' "$IMG_AGENT"
    else
        warn "can't tell the agent of this project: '$image' is not an ocd image that exists here"
    fi
}

# The secret commands keep their state in OCD_HOME.
require_ocd_home() {
    [ -d "$OCD_HOME" ] || die "OCD_HOME=$OCD_HOME does not exist; set OCD_HOME to the folder where ocd keeps its settings"
}

# ocd secret list
cmd_secret_list() {
    require_ocd_home
    secret_list
    echo >&2
    log "run 'ocd secret add <ENV_VAR>' to store a value in the keychain, and" \
        "'ocd secret enable|disable [--agent ${OCD_AGENTS// /|}] <ENV_VAR>' to choose the agents that get it"
}

# ocd secret add|rm <VAR>
cmd_secret_add() { secret_store add "$1"; }
cmd_secret_rm() { secret_store rm "$1"; }
secret_store() {
    require_ocd_home
    have_security || die "the macOS 'security' keychain tool is not available on this system"
    secret_known "$2"
    "secret_$1" "$2" "$DEF_KEY"
}

# ocd secret enable|disable [--agent <agent>] <VAR>: <agent given> <agent> <VAR>
cmd_secret_enable() { secret_toggle enable "$@"; }
cmd_secret_disable() { secret_toggle disable "$@"; }
secret_toggle() {
    local sub=$1 agent=$3 name=$4 from=''
    require_ocd_home
    if [ "$2" = n ]; then
        # "|| exit 1": a die in the subshell has said what went wrong.
        agent=$(secret_project_agent) || exit 1
        [ -n "$agent" ] \
            || die "not in an ocd project; tell which agent: ocd secret $sub --agent ${OCD_AGENTS// /|} $name"
        from=" (the agent of this project)"
    fi
    secret_def "$agent" "$name" \
        || die "unknown $agent secret '$name'; run 'ocd secret list' for the variables ocd supports"
    log "$sub $name for $agent$from"
    "secret_$sub" "$agent" "$name" "$DEF_KEY"
}
