# "ocd setup": the wizard that creates a project's settings (in its project data) and its .ocd
# with the id.
# Sourced by bin/ocd; bash 3.2 compatible.

# current_settings <file>: the id in the existing .ocd <file>, and the image and container in
# the settings of that id, so that re-running setup keeps the id and proposes what the project has
# now, and the agent of that image (empty when it is not an ocd image anymore). Without a
# (readable) .ocd all are empty; without (readable) settings for the id only CUR_ID is set.
# Sets: CUR_ID CUR_IMAGE CUR_CONTAINER CUR_AGENT
current_settings() {
    local settings
    CUR_ID='' CUR_AGENT='' CUR_IMAGE='' CUR_CONTAINER=''
    settings_present "$1" || return 0
    if ! read_settings "$1" id; then
        log "$SETTINGS_ERROR; proposing the default settings"
        return 0
    fi
    CUR_ID=$SETTINGS_ID
    # Without data for the id there is nothing to read; setup_claim_id then gives it a new id.
    [ -d "$(project_data_dir "$CUR_ID")" ] || return 0
    settings=$(project_settings_file "$CUR_ID")
    if ! read_settings "$settings" image container; then
        log "$SETTINGS_ERROR; proposing the default settings"
        return 0
    fi
    CUR_IMAGE=$SETTINGS_IMAGE CUR_CONTAINER=$SETTINGS_CONTAINER
    if is_ocd_image "$CUR_IMAGE"; then
        CUR_AGENT=$IMG_AGENT
    fi
}

# setup_claim_id <settings file> <project dir>: before anything else, settle whose the id in the
# existing .ocd is, so that setup goes on with a project in a normal state, as "ocd run" does
# (claim_project). The id is kept when its data exists, so re-running setup keeps the history;
# it goes through claim_project_data, because the .ocd may have been copied from another
# project. A copy gets its new id in .ocd right away (its data has a copy of the settings): when
# setup is stopped later, the project keeps its own id and the question is not asked again.
# SETUP_ID is empty when the project gets a new id at the end of setup (setup_project_data): no
# .ocd, or an id without data, which may have been written by the agent and is not trusted.
# Sets: SETUP_ID
setup_claim_id() {
    requires_globals CUR_ID
    local file=$1 project=$2
    SETUP_ID=''
    if [ -z "$CUR_ID" ] || [ ! -d "$(project_data_dir "$CUR_ID")" ]; then return 0; fi
    log "keeping the project id from $file"
    claim_project_data "$CUR_ID" "$project"
    SETUP_ID=$DATA_ID
    if [ "$SETUP_ID" != "$CUR_ID" ]; then
        write_project_id "$file" "$project" "$SETUP_ID"
        log "wrote the new id to $file"
    fi
}

# setup_project_data <project dir> <agent>: after setup_claim_id, the project's data for <agent>:
# a new id with its data when SETUP_ID is empty, otherwise the data dirs <agent> is missing (an
# image with another agent: the other agent's data stays).
# Sets: SETUP_ID
setup_project_data() {
    requires_globals SETUP_ID
    local project=$1 agent=$2
    if [ -n "$SETUP_ID" ]; then
        ensure_agent_data "$SETUP_ID" "$agent"
        return 0
    fi
    SETUP_ID=$(new_project_id)
    create_project_data "$SETUP_ID" "$project" "$agent"
}

# proposed_name <current> <its default> <new default>: the container name setup proposes. A
# name the user chose is kept. A name that is the default for the current answers follows the
# new answers, so e.g. switching to an image with another agent proposes that agent's name
# (ocd-claude-...) instead of keeping the old one.
proposed_name() {
    if [ -n "$1" ] && [ "$1" != "$2" ]; then printf '%s' "$1"; else printf '%s' "$3"; fi
}

# choose_image <current image>: let the user choose one of the ocd images, or build a new one.
# SETUP_NEW is y when the image is still to be built; NEW_* then has what to build.
# Sets: SETUP_IMAGE SETUP_BASE SETUP_PACKAGES SETUP_NEW SETUP_AGENT
choose_image() {
    requires_globals CUR_AGENT
    local current=$1 i default='' choices users line
    SETUP_IMAGE='' SETUP_BASE='' SETUP_PACKAGES='' SETUP_NEW='' SETUP_AGENT=''
    collect_ocd_images
    if [ "${#IMAGES_REFS[@]}" -eq 0 ]; then
        log "There are no ocd images yet: let's build one."
        ask_new_image "$DEFAULT_AGENT"
        SETUP_IMAGE=$NEW_IMAGE SETUP_BASE=$NEW_BASE SETUP_PACKAGES=$NEW_PACKAGES SETUP_NEW=y
        SETUP_AGENT=$NEW_AGENT
        return 0
    fi
    collect_projects
    choices=()
    for i in "${!IMAGES_REFS[@]}"; do
        users=$(count_users "${IMAGES_REFS[i]}")
        line=$(printf '%-28s  %-8s  %-28s  built %s, %s' "${IMAGES_REFS[i]}" "${IMAGES_AGENTS[i]}" \
            "${IMAGES_BASES[i]}" "$(short_date "${IMAGES_CREATED[i]}")" "$(plural "$users" project)")
        if [ -n "${IMAGES_PACKAGES[i]}" ]; then line="$line, with ${IMAGES_PACKAGES[i]}"; fi
        choices+=("$line")
        if [ -n "$current" ] && same_image "$current" "${IMAGES_REFS[i]}"; then
            default=$((i + 1))
        fi
    done
    choices+=("build a new image")
    log "The image has the coding agent and the development tools of its base image. Projects can"
    log "share an image. Choose one, or build a new one:"
    if [ -n "$current" ] && [ -z "$default" ]; then
        log "(the current image '$current' is not an ocd image anymore)"
    fi
    choose_from "Image to run" "${default:-1}" "${choices[@]}"
    i=$((REPLY - 1))
    if [ "$REPLY" -eq "${#choices[@]}" ]; then
        echo >&2
        ask_new_image "${CUR_AGENT:-$DEFAULT_AGENT}"
        SETUP_IMAGE=$NEW_IMAGE SETUP_BASE=$NEW_BASE SETUP_PACKAGES=$NEW_PACKAGES SETUP_NEW=y
        SETUP_AGENT=$NEW_AGENT
    else
        SETUP_IMAGE=${IMAGES_REFS[i]} SETUP_BASE=${IMAGES_BASES[i]} SETUP_NEW=n
        SETUP_PACKAGES=${IMAGES_PACKAGES[i]}
        SETUP_AGENT=${IMAGES_AGENTS[i]}
    fi
}

# ocd setup: interactively create (or change) the project's settings, and its .ocd.
cmd_setup() {
    require_docker
    locate_project
    require_tty
    local project=$PROJECT_DIR file=$PROJECT_FILE image container owner old_default new_default proposed
    local unchanged settings

    log "setting up project $project"
    if [ -L "$file" ]; then
        log "$file is a symlink; it will be replaced by a regular file (what it points to is left alone)"
    elif [ -d "$file" ]; then
        die "$file is a directory; remove it and try again"
    elif [ -e "$file" ]; then
        log "$file already exists and will be overwritten"
    fi
    echo >&2

    # The defaults are what an existing .ocd has. Its id is settled first: it may be a copy.
    current_settings "$file"
    setup_claim_id "$file" "$project"
    # What setup leaves behind when it stops: a copy got its new id in .ocd already.
    unchanged="the settings were not changed"
    if [ -n "$SETUP_ID" ] && [ "$SETUP_ID" != "$CUR_ID" ]; then
        unchanged="only the new id of this copy was written to $file"
    fi
    choose_image "$CUR_IMAGE"
    image=$SETUP_IMAGE

    # Container name: the current one, or one derived from the project dir and the agent; must
    # differ from the image.
    old_default=$(container_name_for_project "$project" "${CUR_AGENT:-$DEFAULT_AGENT}")
    new_default=$(container_name_for_project "$project" "$SETUP_AGENT")
    proposed=$(proposed_name "$CUR_CONTAINER" "$old_default" "$new_default")
    echo >&2
    while true; do
        ask "Container name to start" "$proposed"
        container=$REPLY
        if ! valid_container_name "$container"; then
            log "'$container' is not a valid container name (at least 3 characters: letters, digits, '_', '.' or '-', not starting with '_', '.' or '-')"
            continue
        fi
        if [ "$container" = "$image" ]; then
            log "the container name must differ from the image name '$image'"
            continue
        fi
        if owner=$(container_name_owner "$container" "$project"); then
            log "container name '$container' is already used by the project in $owner; choose another name"
            continue
        fi
        break
    done

    echo >&2
    log "  project:   $project"
    if [ "$SETUP_NEW" = y ]; then
        log "  image:     $image (new, built now)"
    else
        log "  image:     $image"
    fi
    log "  agent:     $SETUP_AGENT"
    log "  base:      $SETUP_BASE"
    [ -z "$SETUP_PACKAGES" ] || log "  packages:  $SETUP_PACKAGES"
    log "  container: $container"
    echo >&2
    ask_yes_no "Use these settings?" y || die "aborted; no image was built and $unchanged"
    # Build first: settings naming an image that does not exist have nothing to rebuild it from.
    if [ "$SETUP_NEW" = y ]; then
        build_image "$image" "$SETUP_AGENT" "$SETUP_BASE" "$SETUP_PACKAGES" || die "building '$image' failed; $unchanged"
    fi
    setup_project_data "$project" "$SETUP_AGENT"
    # The settings first: a .ocd with an id that has no settings is a project that needs setup.
    settings=$(project_settings_file "$SETUP_ID")
    write_data_settings "$settings" "$image" "$container"
    log "wrote $settings"
    write_project_id "$file" "$project" "$SETUP_ID"
    log "wrote $file"
    setup_notes
}

# doc_path <file>: where the documentation <file> (e.g. MANUAL.md) is. install.sh copies
# it to OCD_ROOT/docs; in a development setup (OCD_ROOT is the checkout) it is in OCD_ROOT itself.
doc_path() {
    if [ -f "$OCD_ROOT/docs/$1" ]; then
        printf '%s' "$OCD_ROOT/docs/$1"
    else
        printf '%s' "$OCD_ROOT/$1"
    fi
}

# setup_notes: the notes at the end of setup. Printed before the agent's TUI first starts (and
# clears the screen), which is why setup does not start the agent: "ocd run" does.
setup_notes() {
    requires_globals SETUP_ID SETUP_AGENT
    local data
    data=$(project_data_dir "$SETUP_ID")
    echo >&2
    log "-------------------------------------------------------------------------------------------------"
    log "IMPORTANT:"
    echo >&2
    agent_call setup_notes "$SETUP_AGENT" "$data"
    echo >&2
    log "What the agent can and can't reach: $(doc_path SECURITY.md)"
    log "Getting started: $(doc_path GETTING_STARTED.md)"
    log "All commands and options: $(doc_path MANUAL.md)"
    log "-------------------------------------------------------------------------------------------------"
    echo >&2
    log "You can now start using $SETUP_AGENT by typing '$(project_cmd run)'"
    echo >&2
}
