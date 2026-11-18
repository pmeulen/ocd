# The project's container: whose it is, and stopping it. The commands that run it are
# lib/cmd_run.bash (run, shell) and lib/cmd_stop.bash.
# Sourced by bin/ocd; bash 3.2 compatible.

# container_owner <name> <project id>: whose container <name> is.
# Sets: CONTAINER_OWNER CONTAINER_RUNNING
# CONTAINER_OWNER is one of
#   none     there is no container with that name
#   ours     ocd started it for the project: labels ocd.managed=true and ocd.project=<project id>
#   foreign  anything else (also when <project id> is empty)
# CONTAINER_RUNNING is "true" when it is running (empty otherwise).
#
# The name comes from the project's settings, which the agent can't reach, but it can still be
# another container's: the user's postgres, chosen in setup, or the original's container in a
# copy or in a project whose .ocd has another project's id. So ocd only stops, removes or execs
# into a container with this project's id in its labels, which the agent can't set
# (docker_run_args does). The id is 128 random bits the agent can't guess, so it can't forge a
# match either.
# Callers must run this after claim_project: after a "copied" answer the project's id is new,
# and a running container with the old id belongs to the original project.
# --type container: otherwise docker inspect also matches an image, volume or network of
# that name.
container_owner() {
    local name=$1 id=$2 out
    CONTAINER_OWNER=none CONTAINER_RUNNING=
    out=$(run_noerr docker inspect --type container \
            -f '{{index .Config.Labels "ocd.managed"}}|{{index .Config.Labels "ocd.project"}}|{{.State.Running}}' \
            "$name") || return 0
    if [ "${out##*|}" = true ]; then
        # shellcheck disable=SC2034 # read by the callers (cmd_run, cmd_stop, project_state)
        CONTAINER_RUNNING=true
    fi
    if [ -n "$id" ] && [ "${out%|*}" = "true|$id" ]; then
        CONTAINER_OWNER=ours
    else
        CONTAINER_OWNER=foreign
    fi
}

# refuse_unusable_container <name> <settings file>: die unless container_owner found no
# container, or a running one of ours. ocd runs its containers with --rm, so a stopped one of
# ours is only left behind when docker itself was killed or crashed; "ocd prune" removes it.
refuse_unusable_container() {
    requires_globals CONTAINER_OWNER CONTAINER_RUNNING
    case "$CONTAINER_OWNER" in
        none) return 0 ;;
        foreign)
            die "container '$1' exists but is not this project's ocd container (its ocd.project label differs);" \
                "check 'container' in $2, or run: $(project_cmd setup)" ;;
    esac
    [ -z "$CONTAINER_RUNNING" ] || return 0
    die "container '$1' exists but is stopped (left behind when docker stopped while it ran);" \
        "remove it with: ocd prune"
}

# Stop the project's container. -t 3: the agent is usually the container's main process and
# may not handle SIGTERM; its data is on a bind mount, so there is nothing to shut down
# gracefully. "docker run --rm" removes the container once it has stopped.
# That removal is asynchronous: "docker stop" returns once the container has stopped, while
# the daemon may still be removing it. Until it is gone its name is taken and
# "docker run --name" fails with a name conflict, so wait for it (up to 5 seconds).
# The poll is shown once, not on every try; its failure is the answer waited for: the container
# is gone. (A docker that fails for another reason ends the wait too; "docker run" then reports
# what is wrong.)
stop_container() {
    local _ poll=(docker inspect --type container "$1")
    # stdout: docker stop prints the container's name.
    run_checked docker stop -t 3 "$1" >/dev/null || die "failed to stop container '$1'"
    show_cmd "${poll[@]}"
    for _ in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20; do
        "${poll[@]}" >/dev/null 2>&1 || return 0
        sleep 0.25
    done
    die "container '$1' was stopped but not removed; try again, or run 'docker rm -f $1'"
}
