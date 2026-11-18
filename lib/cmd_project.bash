# "ocd project list": the projects ocd has data for (lib/registry.bash).
# Sourced by bin/ocd; bash 3.2 compatible.

# ocd project list: the projects ocd has data for. Reads only files, no docker: the agent
# of a project is in its image ("ocd image list").
cmd_project_list() {
    local i
    collect_projects
    if [ "${#DATA_IDS[@]}" -eq 0 ]; then
        log "no projects in $OCD_PROJECTS_DIR"
        return 0
    fi
    project_row ID STATUS IMAGE PROJECT
    for ((i = 0; i < ${#DATA_IDS[@]}; i++)); do
        project_row "${DATA_IDS[i]}" "${DATA_STATUSES[i]}" "${DATA_IMAGES[i]:--}" "${DATA_PATHS[i]:--}"
    done
}

# A row of "ocd project list".
project_row() { printf '%-32s  %-16s  %-28s  %s\n' "$@"; }
