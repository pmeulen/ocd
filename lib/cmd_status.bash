# "ocd status" and bare "ocd": is the project set up, is its image built, is its container
# running. Sourced by bin/ocd; bash 3.2 compatible.

# project_state: find the state of the project (OCD_PROJECT_ARG or the current directory).
# Sets: STATE_SETTINGS STATE_ERROR STATE_DOCKER STATE_IMAGE STATE_CONTAINER STATE_IMAGE_NAME
#       STATE_GIT STATE_GIT_ERROR (and PROJECT_*, IMG_*, GITDIRS_*, see below):
#   STATE_SETTINGS   none | invalid | ok (and then the PROJECT_* settings)
#   STATE_ERROR      why the settings are invalid
#   STATE_DOCKER     ok | missing (not on PATH) | down (daemon not reachable); only for ok settings
#   STATE_IMAGE      built | missing | not-ocd | unknown (docker not usable); only for ok settings
#   STATE_CONTAINER  running | stopped | foreign (the name is another container's, see
#                    container_owner) | unknown;                      only for ok settings
#   STATE_IMAGE_NAME the image "ocd run" would run (OCD_IMAGE overrides it, as for run)
#   STATE_GIT        ok (and then GITDIRS_NEW and GITDIRS_OLD, see new_git_dirs) | refused
#                    (a .git "ocd run" refuses to start with, STATE_GIT_ERROR says which and
#                    why);                                            only for ok settings
# and, for a built image, the IMG_* labels (see image_info).
# Unlike the other commands this does not fail on a missing .ocd or missing docker: those
# are exactly what it reports.
project_state() {
    local list=''
    STATE_SETTINGS='' STATE_ERROR='' STATE_DOCKER='' STATE_IMAGE='' STATE_CONTAINER='' STATE_IMAGE_NAME=''
    STATE_GIT='' STATE_GIT_ERROR=''
    locate_project
    if ! settings_present "$PROJECT_FILE"; then
        STATE_SETTINGS=none
        return 0
    fi
    if ! try_load_project; then
        STATE_SETTINGS=invalid STATE_ERROR=$SETTINGS_ERROR
        return 0
    fi
    STATE_SETTINGS=ok
    # The repositories that are new since the last start, so they can be seen without starting
    # the agent. Compared with the list only when it is this project's: after a move or copy the
    # data belongs to another directory ("ocd run" asks which), and without a list nothing is
    # new. Never written here: the list is what the last container started with.
    if find_git_dirs "$PROJECT_DIR"; then
        STATE_GIT=ok
        if [ "$(recorded_project_path "$PROJECT_ID")" = "$PROJECT_DIR" ]; then
            list=$(project_data_dir "$PROJECT_ID")/git-repos
        fi
        new_git_dirs "$list" ${GITDIRS_PATHS[@]+"${GITDIRS_PATHS[@]}"}
    else
        STATE_GIT=refused STATE_GIT_ERROR=$GITDIRS_ERROR
    fi
    project_run_image
    STATE_IMAGE_NAME=$PROJECT_RUN_IMAGE
    # Without a daemon every docker probe fails, which would read as a missing image.
    STATE_DOCKER=$(docker_state)
    if [ "$STATE_DOCKER" != ok ]; then
        STATE_IMAGE=unknown STATE_CONTAINER=unknown
        return 0
    fi
    # A missing image is an answer, not an error: image_info then sets IMG_STATE=missing.
    image_info "$STATE_IMAGE_NAME" || true
    case "$IMG_STATE" in
        missing) STATE_IMAGE=missing ;;
        ok)      STATE_IMAGE=built ;;
        *)       STATE_IMAGE=not-ocd ;;
    esac
    container_owner "$PROJECT_CONTAINER" "$PROJECT_ID"
    if [ "$CONTAINER_OWNER" = foreign ]; then STATE_CONTAINER=foreign
    elif [ -n "$CONTAINER_RUNNING" ]; then STATE_CONTAINER=running
    else STATE_CONTAINER=stopped
    fi
}

# ocd status [<dir>]: print the project's state to stdout (data, like "ocd project list"; the
# docker probes are shown on stderr as always). Exits 0 whatever the state: it is a report.
cmd_status() {
    local nodocker ngit p
    project_state
    if [ "$STATE_DOCKER" = down ]; then
        nodocker="unknown (docker not running)"
    else
        nodocker="unknown (docker not available)"
    fi
    printf 'project:   %s\n' "$PROJECT_DIR"
    case "$STATE_SETTINGS" in
        none)    printf 'settings:  none (no .ocd)\n'; return 0 ;;
        invalid) printf 'settings:  invalid: %s\n' "$STATE_ERROR"; return 0 ;;
    esac
    printf 'settings:  %s\n' "$(project_settings_file "$PROJECT_ID")"
    case "$STATE_IMAGE" in
        built)
            printf 'image:     %s, built %s\n' "$STATE_IMAGE_NAME" "$(short_time "$IMG_CREATED")"
            printf 'agent:     %s\n' "$IMG_AGENT"
            if [ -n "$IMG_BASE_DIGEST" ]; then
                printf 'base:      %s, %s\n' "${IMG_BASE:--}" "$(short_digest "$IMG_BASE_DIGEST")"
            else
                printf 'base:      %s\n' "${IMG_BASE:--}"
            fi
            [ -z "$IMG_PACKAGES" ] || printf 'packages:  %s\n' "$IMG_PACKAGES" ;;
        missing) printf 'image:     %s, not found\n' "$STATE_IMAGE_NAME" ;;
        not-ocd) printf 'image:     %s, not an ocd image\n' "$STATE_IMAGE_NAME" ;;
        *)       printf 'image:     %s, %s\n' "$STATE_IMAGE_NAME" "$nodocker" ;;
    esac
    case "$STATE_CONTAINER" in
        running) printf 'container: %s, running\n' "$PROJECT_CONTAINER" ;;
        stopped) printf 'container: %s, not running\n' "$PROJECT_CONTAINER" ;;
        foreign) printf "container: %s, used by a container that is not this project's\n" "$PROJECT_CONTAINER" ;;
        *)       printf 'container: %s, %s\n' "$PROJECT_CONTAINER" "$nodocker" ;;
    esac
    # Only when there is something to say: a project without git gets no line.
    if [ "$STATE_GIT" = refused ]; then
        printf "git:       refused: %s\n" "$STATE_GIT_ERROR"
    else
        ngit=$(( ${#GITDIRS_NEW[@]} + ${#GITDIRS_OLD[@]} ))
        if [ "$ngit" -gt 0 ]; then
            if [ "$ngit" -eq 1 ]; then printf 'git:       1 repository'; else printf 'git:       %s repositories' "$ngit"; fi
            if [ "${#GITDIRS_NEW[@]}" -gt 0 ]; then printf ', %s new since the last session' "${#GITDIRS_NEW[@]}"; fi
            printf '\n'
            for p in ${GITDIRS_NEW[@]+"${GITDIRS_NEW[@]}"}; do
                printf '           new: %s\n' "$p"
            done
        fi
    fi
    # On stderr, after the report: the same reminder as "ocd run" gives.
    if [ "$STATE_IMAGE" = built ]; then
        image_age_notice "$STATE_IMAGE_NAME"
    fi
    if [ "$STATE_GIT" = ok ]; then
        new_git_dirs_notice
    fi
}

# After cmd_status (bare "ocd"): the command to run next. A running container gets shell/stop
# rather than run: "ocd run" would only ask whether to stop it.
status_hint() {
    requires_globals STATE_SETTINGS STATE_DOCKER STATE_IMAGE STATE_IMAGE_NAME STATE_CONTAINER
    local next
    if [ "$STATE_SETTINGS" != ok ]; then
        next=$(project_cmd setup)
    elif [ "$STATE_DOCKER" = missing ]; then
        next="install Docker Desktop ('docker' is not on your PATH), then run 'ocd' again"
    elif [ "$STATE_DOCKER" = down ]; then
        next="start (or unpause) Docker Desktop or your docker engine, then run 'ocd' again"
    elif [ "$STATE_IMAGE" = missing ] || [ "$STATE_IMAGE" = not-ocd ]; then
        # There is nothing to build it from: the recipe of an image is in its labels.
        next="$(project_cmd setup) (to choose or build an image)"
    elif [ "$STATE_CONTAINER" = foreign ]; then
        # run, shell and stop refuse that container; setup lets the user choose another name.
        next="$(project_cmd setup) (to choose another container name)"
    elif [ "$STATE_CONTAINER" = running ]; then
        next="$(project_cmd shell) (or $(project_cmd stop))"
    else
        next=$(project_cmd run)
    fi
    log "next: $next"
    log "'ocd help' lists all commands"
}
