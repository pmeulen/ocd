# "ocd run" and "ocd shell": run the agent, or bash, in the project's container. "ocd shell
# --root" opens bash as root in the running container.
# Sourced by bin/ocd; bash 3.2 compatible.

# The process limit of the container, see docker_run_args.
OCD_PIDS_LIMIT=4096

# docker_run_args <mode>: the "docker run" options for the project (everything before the
# image name). <mode> is "agent" (run PROJECT_AGENT) or "shell". Exports the enabled secrets
# of PROJECT_AGENT.
# Sets: RUN_ARGS (and SECRET_ARGS, see load_secrets)
docker_run_args() {
    requires_globals PROJECT_DIR PROJECT_CONTAINER PROJECT_ID PROJECT_AGENT GITDIRS_PATHS
    local mode=$1 home=$OCD_CONTAINER_HOME data p
    data=$(project_data_dir "$PROJECT_ID")

    # --init: a tiny init as PID 1 forwards SIGTERM and reaps zombies; without it the agent is
    # PID 1 and ignores signals it has no handler for, so "docker stop" waits for its timeout.
    # Run as the fixed non-root user baked into the image. Docker Desktop presents
    # the bind-mounted project as owned by this uid/gid, so the project stays
    # writable, while root-owned files (the image, the agent's binary) are not.
    #
    # No way to more privileges than that user has, whatever the base image allows:
    # - no-new-privileges: sudo, su and other setuid programs, and file capabilities, no
    #   longer raise the privileges of what they run. This is what keeps the agent from
    #   becoming root, e.g. on base images that give their own users passwordless sudo.
    # - --cap-drop ALL: also empties the set of capabilities anything in the container could
    #   ever get. A non-root process has none in effect anyway, so this takes nothing away;
    #   it is the second lock. Networking needs no capabilities, and neither does ping:
    #   docker sets net.ipv4.ping_group_range so that ping uses unprivileged ICMP sockets.
    # - --pids-limit: a runaway process tree (a fork bomb, leaked processes) can't take down
    #   the Docker VM. Far above what builds and test runs use.
    #
    # --user is given even though the image sets it, so an image built FROM an ocd image with
    # "USER root" still runs as the ocd user.
    RUN_ARGS=(
        --rm -it
        --init
        --name "$PROJECT_CONTAINER"
        --hostname ocd-sandbox
        --user "$OCD_USER"
        --security-opt no-new-privileges
        --cap-drop ALL
        --pids-limit "$OCD_PIDS_LIMIT"
        --label "$OCD_LABEL"
        --label ocd.project="$PROJECT_ID"
        --label ocd.agent="$PROJECT_AGENT"
        -e HOME="$home"
        -e TERM="${TERM:-xterm-256color}"
        -e COLORTERM="${COLORTERM:-}"
        -e TERM_PROGRAM="${TERM_PROGRAM:-}"
    )

    # Only when known: to libc an empty TZ means UTC, while an unset one leaves the base
    # image's own /etc/localtime in effect.
    host_timezone /etc/localtime
    if [ -n "$HOST_TZ" ]; then
        RUN_ARGS+=(-e TZ="$HOST_TZ")
    fi

    load_secrets "$PROJECT_AGENT"
    if [ "${#SECRET_ARGS[@]}" -gt 0 ]; then
        RUN_ARGS+=("${SECRET_ARGS[@]}")
    fi

    # The project and the agent's data are mounted read-write. The data (sessions,
    # history, cache) lives in $OCD_PROJECTS_DIR/<id> rather than in the project, so it
    # can't end up in git.
    RUN_ARGS+=(
        -v "$PROJECT_DIR:$PROJECT_DIR"
        -w "$PROJECT_DIR"
    )
    # Every .git in the project read-only, over the project mount (docker mounts a parent before
    # what is inside it, whatever the order here). .git becomes a mount point: the agent can't
    # write in it (EROFS), nor rename or remove it (EBUSY) to put its own in its place. See
    # lib/gitdirs.bash.
    for p in ${GITDIRS_PATHS[@]+"${GITDIRS_PATHS[@]}"}; do
        RUN_ARGS+=(-v "$PROJECT_DIR/$p:$PROJECT_DIR/$p:ro")
    done
    agent_run_args "$PROJECT_AGENT" "$home" "$data"
    RUN_ARGS+=(${AGENT_ARGS[@]+"${AGENT_ARGS[@]}"})

    if [ "$mode" = shell ]; then
        RUN_ARGS+=(--entrypoint bash)
    fi
}

# host_timezone <localtime>: the Mac's timezone name (e.g. Europe/Amsterdam), for TZ in the
# container, so the agent and its tools see local times. TZ when it is set; otherwise the name
# in the <localtime> symlink, as macOS keeps its system timezone there
# (/var/db/timezone/zoneinfo/Europe/Amsterdam) and normally has no TZ. Empty when neither
# gives a name: the container then stays on UTC.
#
# A name rather than an offset: an offset has no DST rules, so times from the other half of
# the year would be an hour off, and the agent's runtime (ICU in node/bun) only understands
# names. The images install tzdata for libc to resolve it.
# Sets: HOST_TZ
host_timezone() {
    local localtime=$1 link
    HOST_TZ=
    if [ -n "${TZ:-}" ]; then
        HOST_TZ=$TZ
        return 0
    fi
    # Not a symlink, or not there: no timezone to pass, which is handled (UTC).
    link=$(readlink "$localtime" 2>/dev/null) || return 0
    case "$link" in
        */zoneinfo/?*) HOST_TZ=${link#*/zoneinfo/} ;;
    esac
}

# shell_exec_args <mode>: the "docker exec" options (before the container name) for a shell in
# the running container: as the container's user (<mode> shell), or as root (root, privileged).
#
# The exec'd process gets the container's security options: no-new-privileges, and the
# capability set that --cap-drop ALL emptied. So root (-u 0) has no capabilities: it can write
# what root owns (/usr, /etc: installing packages), but not chown to other users, ptrace, or
# read the ocd user's private files. --privileged gives this one process every capability; the
# container and the agent keep none.
#
# HOME=/root: the container's HOME is the ocd user's home, which the agent can write, and bash
# would run the agent's ~/.bashrc as root.
# Sets: EXEC_ARGS
shell_exec_args() {
    requires_globals PROJECT_DIR
    EXEC_ARGS=(-it -w "$PROJECT_DIR")
    case "$1" in
        shell) ;;
        root) EXEC_ARGS+=(-u 0 -e HOME=/root) ;;
        privileged) EXEC_ARGS+=(-u 0 -e HOME=/root --privileged) ;;
        *) die "internal error: unknown shell mode '$1'" ;;
    esac
}

# ocd run [<dir>] [-- agent args...]
cmd_run() { run_container agent "$@"; }

# ocd shell [<dir>] [--root] [--privileged] [-- bash args...]
# cmd_shell <root y|n> <privileged y|n> [bash args...]
cmd_shell() {
    local root=$1 privileged=$2 mode=shell
    shift 2
    if [ "$privileged" = y ]; then
        [ "$root" = y ] || die "--privileged only goes with --root: ocd shell --root --privileged"
        mode=privileged
    elif [ "$root" = y ]; then
        mode=root
    fi
    run_container "$mode" "$@"
}

# run_container <mode> [args...]: run the agent (<mode> agent) or bash (shell) in the
# project's container, with <args>. <mode> root and privileged open bash as root in the
# running container (see shell_exec_args).
run_container() {
    local mode=$1 image list
    shift
    require_docker
    locate_project
    load_project
    project_run_image
    image=$PROJECT_RUN_IMAGE
    # Only OCD_IMAGE can make them equal: read_settings refuses that for the project's settings.
    [ "$PROJECT_CONTAINER" != "$image" ] || die "'container' and 'image' must not be the same name ('$image')"

    # The agent is the one installed in the image, so they can't disagree. OCD_IMAGE may
    # name any image, but only an ocd image tells which agent it has.
    if [ -n "${OCD_IMAGE:-}" ]; then
        use_project_image "$image" "OCD_IMAGE must name an ocd image ('ocd image list' shows them)"
    else
        use_project_image "$image" "run '$(project_cmd setup)' to choose or build an image"
    fi

    # May ask whether the project was moved or copied, and give it a new id.
    claim_project

    # When the project's container is already running (e.g. started by "ocd run"
    # in another terminal), "docker run --name" would fail. "ocd shell" execs into it
    # instead; a second opencode in the same container is not supported.
    # Only a container of this project, see container_owner.
    container_owner "$PROJECT_CONTAINER" "$PROJECT_ID"
    refuse_unusable_container "$PROJECT_CONTAINER" "$PROJECT_FILE"
    case "$mode" in
        root|privileged)
            # Root is only for the container the agent works in: a new container would be gone,
            # with what was installed in it, before the agent could use it.
            [ -n "$CONTAINER_RUNNING" ] \
                || die "container '$PROJECT_CONTAINER' is not running; --root opens a shell in the running container: start it first with '$(project_cmd run)' or '$(project_cmd shell)'"
            ;;
    esac
    # Here, after the checks that can stop the run, so the notice comes right before the agent or
    # the shell starts (or the question about a running container); only the git repositories of
    # a new container come after it.
    image_age_notice "$image"
    if [ -n "$CONTAINER_RUNNING" ] && [ "$mode" != agent ]; then
        shell_exec_args "$mode"
        exec_cmd docker exec "${EXEC_ARGS[@]}" "$PROJECT_CONTAINER" bash "$@"
    fi

    # From here on: a new container. Its .git mounts are checked before the question below, so a
    # repository ocd refuses to start with never ends a running session.
    find_git_dirs "$PROJECT_DIR" \
        || die "$GITDIRS_ERROR; ocd only starts a container when it can mount every .git in the project read-only"

    if [ -n "$CONTAINER_RUNNING" ]; then
        # Usually a container whose terminal hung and was closed, but it may be a live
        # session in another terminal: docker can't tell us whether a client is attached,
        # so ask, with "no" as the default.
        if is_tty; then
            log "container '$PROJECT_CONTAINER' is already running (ocd in another terminal, or one that hung?)"
            log "use '$(project_cmd shell)' to open a shell in it instead"
            ask_yes_no "Stop it (ending that session) and start a new one?" n \
                || die "container '$PROJECT_CONTAINER' left running"
            stop_container "$PROJECT_CONTAINER"
        else
            die "container '$PROJECT_CONTAINER' is already running (ocd in another terminal?); use '$(project_cmd shell)' to open a shell in it, or '$(project_cmd stop)' to stop it"
        fi
    fi

    # After claim_project, which may have given the project a new id (with no list yet).
    list=$(project_data_dir "$PROJECT_ID")/git-repos
    new_git_dirs "$list" ${GITDIRS_PATHS[@]+"${GITDIRS_PATHS[@]}"}
    log_git_dirs
    # Written now, not when the session ends: ocd is replaced by docker below. A repository the
    # agent creates during the session is new at the next start.
    write_git_dirs "$list" ${GITDIRS_PATHS[@]+"${GITDIRS_PATHS[@]}"}

    docker_run_args "$mode"
    # The exported secrets live only in this process, which is replaced by docker.
    exec_cmd docker run "${RUN_ARGS[@]}" "$image" "$@"
}
