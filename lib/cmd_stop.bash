# "ocd stop".
# Sourced by bin/ocd; bash 3.2 compatible.

# ocd stop: stop the project's container, e.g. after a terminal hung and was closed: the
# container (and the agent in it) keeps running without a terminal. Can also be run from
# a second terminal while the first is hung. This ends "ocd shell" sessions too.
#
# Unlike run and shell this doesn't go through claim_project (it asks questions, and
# may give the project a new id). But a "cp -r" copy has the same id and container name as
# the original until its first run, and the container label would match: stop would end the
# original's session. So the id's data must belong to this directory.
cmd_stop() {
    require_docker
    locate_project
    load_project
    require_own_data "$PROJECT_ID" "$PROJECT_DIR"
    container_owner "$PROJECT_CONTAINER" "$PROJECT_ID"
    refuse_unusable_container "$PROJECT_CONTAINER" "$PROJECT_FILE"
    if [ -n "$CONTAINER_RUNNING" ]; then
        stop_container "$PROJECT_CONTAINER"
        log "stopped container '$PROJECT_CONTAINER'; run '$(project_cmd run)' to start it again"
    else
        log "container '$PROJECT_CONTAINER' is not running"
    fi
}
