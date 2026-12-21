# Per-project agent data in $OCD_PROJECTS_DIR. "ocd project list" and "ocd prune" are
# lib/cmd_project.bash and lib/cmd_prune.bash.
# Sourced by bin/ocd; bash 3.2 compatible.
#
# Each project has a random id (in its .ocd) and a directory $OCD_PROJECTS_DIR/<id>:
#   settings  the image and the container name (lib/settings.bash; written by ocd, never mounted:
#             they are kept here, not in .ocd, so that the agent can't choose them)
#   path      the project directory this data belongs to (written by ocd, never mounted)
#   git-repos the .git paths in the project when its last container started (lib/gitdirs.bash;
#             written by ocd, never mounted: the agent must not be able to hide a new repository)
#   data/     opencode: mounted as the container's ~/.local/share/opencode (the opencode database)
#   state/    opencode: mounted as ~/.local/state/opencode
#   cache/    opencode: mounted as ~/.cache/opencode
#   claude/   claude: mounted as CLAUDE_CONFIG_DIR (~/.claude). Claude keeps everything there:
#             .claude.json, settings.json, credentials, sessions, history
#   codex/    codex: mounted as CODEX_HOME (~/.codex). Codex keeps everything there:
#             config.toml, auth.json (the login), sessions, history
# (the <agent>_data_subdirs in lib/agents.bash). claude/ and codex/ are mounted read-write, so the
# agent can write next to settings, path and git-repos: no agent's data subdir may have one of
# their names.
#
# Only the subdirs of the project's agent are created, when they are missing. A project
# that switches to an image with another agent (ocd setup) keeps the data of the other one.
#
# The data lives outside the project so it can't end up in git, archives or docker build
# contexts, and the agent can't reach the data of other projects. The price: when a project
# is deleted its data stays behind, which is what "ocd prune" is for.
#
# The "path" file is what tells a moved project from a copied one: both copies of a
# "cp -r" have the same id in .ocd, but only one of them is at the recorded path.

project_data_dir() { printf '%s' "$OCD_PROJECTS_DIR/$1"; }

# project_settings_file <id>: the settings file (image, container) of project <id>.
project_settings_file() { printf '%s' "$OCD_PROJECTS_DIR/$1/settings"; }

# create_project_data <id> <project> [<agent>]: create the data directories (on the host, so
# they are owned by the host user) and record which project they belong to.
create_project_data() {
    local id=$1 project=$2 agent=${3:-$DEFAULT_AGENT} dir
    dir=$(project_data_dir "$id")
    run_cmd mkdir -p "$dir" || die "could not create $dir"
    ensure_agent_data "$id" "$agent"
    record_project_path "$id" "$project"
}

# ensure_agent_data <id> <agent>: create the agent's data subdirs that are missing, and seed
# them when one was missing. Without this docker would create a missing mount source itself,
# owned by root (e.g. after you cleared the cache by removing it, or when a project switches
# agent).
ensure_agent_data() {
    local id=$1 agent=$2 dir subs sub new=''
    dir=$(project_data_dir "$id")
    # Not in the word list of "for", where the exit status of $(...) is lost. "|| exit 1" rather
    # than relying on set -e, which a caller's "if" or "||" turns off; the die in the subshell
    # has already said what went wrong, so no message here.
    subs=$(agent_call data_subdirs "$agent") || exit 1
    for sub in $subs; do
        [ ! -d "$dir/$sub" ] || continue
        run_cmd mkdir -p "$dir/$sub" || die "could not create $dir/$sub"
        new=y
    done
    [ -z "$new" ] || agent_call seed_data "$agent" "$dir"
}

# record_project_path <id> <project dir>: record that the data of <id> belongs to <project dir>.
record_project_path() {
    local dir
    dir=$(project_data_dir "$1")
    log "recording $2 in $dir/path"
    printf '%s\n' "$2" > "$dir/path" || die "could not write $dir/path"
}

# Print the path recorded for <id> (empty when there is none).
recorded_project_path() {
    local file p=''
    file=$(project_data_dir "$1")/path
    # read fails on a line without a newline at its end (p is set anyway) and on an empty file
    # (p stays empty): both are answers.
    if [ -f "$file" ]; then IFS= read -r p < "$file" || true; fi
    printf '%s' "$p"
}

# require_own_data <id> <project dir>: die unless the data of <id> was recorded for <project
# dir>. For the commands that must not ask whether the project was moved or copied (see
# claim_project_data): the hint says to run the one that does.
require_own_data() {
    local recorded
    recorded=$(recorded_project_path "$1")
    [ "$recorded" = "$2" ] && return 0
    die "the agent data of this project's id ($(project_data_dir "$1")) belongs to ${recorded:-an unknown directory};" \
        "run '$(project_cmd run)' in a terminal to tell whether the project was moved or copied"
}

# claim_project_data <id> <project dir>: make sure the data of <id> belongs to
# <project dir>. When the recorded path is another directory, the project was moved or copied
# (or someone put another project's id in its .ocd), and only the user can tell which: ask.
# DATA_ID is the id to use from now on: <id>, or a new one when the project is a copy (its data
# dir then has the settings of <id>, the copied history if asked for, and the recorded path).
# The copy keeps the container name of <id>, so the two can't run at the same time. The callers
# then create the data subdirs of their agent (ensure_agent_data): setup only knows the agent
# later. Writing a new id to .ocd is up to the caller too.
# Sets: DATA_ID
#
# Abort is the default, because answering "moved" hands this project the other one's
# history: e.g. a cloned repo with a .ocd containing an id you once committed elsewhere.
claim_project_data() {
    local id=$1 project=$2 dir recorded answer settings new newdir subs sub
    DATA_ID=$id
    dir=$(project_data_dir "$id")
    recorded=$(recorded_project_path "$id")
    [ "$recorded" = "$project" ] && return 0

    is_tty || require_own_data "$id" "$project"
    log "the agent data of this project's id ($dir) belongs to another directory:"
    log "    ${recorded:-<unknown>}"
    settings=$recorded/.ocd
    if [ -z "$recorded" ] || [ ! -d "$recorded" ]; then
        log "that directory does not exist anymore"
    elif ! settings_present "$settings"; then
        log "that directory exists, but has no .ocd"
    elif read_settings "$settings" id && [ "$SETTINGS_ID" = "$id" ]; then
        log "that directory exists and its .ocd has the same id"
    else
        log "that directory exists, but its .ocd has another id (or can't be read)"
    fi
    log "moved:  this project is that one, moved here: use its data (history) from now on"
    log "copied: this project is a copy: give it a new id, optionally with a copy of the history"
    log "abort:  change nothing (if you don't know where this .ocd came from)"
    while true; do
        ask "Was the project moved or copied? (moved/copied/abort)" abort
        answer=$REPLY
        case "$answer" in
            moved|copied|abort) break ;;
            *) log "please answer 'moved', 'copied' or 'abort'" ;;
        esac
    done
    case "$answer" in
        moved)
            record_project_path "$id" "$project" ;;
        copied)
            new=$(new_project_id)
            newdir=$(project_data_dir "$new")
            run_cmd mkdir -p "$newdir" || die "could not create $newdir"
            # Missing when <id> was never fully set up: the copy then needs "ocd setup" too.
            if [ -f "$dir/settings" ]; then
                run_cmd cp "$dir/settings" "$newdir/settings" || die "could not copy $dir/settings"
            fi
            if ask_yes_no "Copy the history of ${recorded:-the other project} to this project?" n; then
                # The subdirs don't exist yet, so cp creates them instead of copying into them.
                # "|| exit 1": see ensure_agent_data.
                subs=$(all_data_subdirs) || exit 1
                for sub in $subs; do
                    [ -d "$dir/$sub" ] || continue
                    run_cmd cp -R "$dir/$sub" "$newdir/$sub" || die "could not copy the history in $dir/$sub"
                done
            fi
            record_project_path "$new" "$project"
            # shellcheck disable=SC2034 # read by the callers (claim_project, setup_claim_id)
            DATA_ID=$new ;;
        abort)
            die "aborted; nothing was changed" ;;
    esac
}

# project_status <id>: the status of a project in $OCD_PROJECTS_DIR, the path its data was
# recorded for, and its image and container (from its settings, whatever the status: also an
# orphan shows what it used; empty when they can't be read). Everything but "ok" means the data
# looks orphaned.
# Sets: DATA_STATUS DATA_PATH DATA_IMAGE DATA_CONTAINER
# DATA_STATUS is one of:
#   ok                the recorded path has a .ocd with this id
#   no-path           no path was recorded
#   missing           the recorded path does not exist (deleted, moved, or an unmounted disk)
#   no-settings       the recorded path has no .ocd
#   invalid-settings  its .ocd can't be read
#   other-id          its .ocd has another id (the project got a new one, e.g. by ocd setup)
project_status() {
    local id=$1 settings
    DATA_STATUS='' DATA_IMAGE='' DATA_CONTAINER=''
    if read_settings "$(project_settings_file "$id")" image container; then
        DATA_IMAGE=$SETTINGS_IMAGE DATA_CONTAINER=$SETTINGS_CONTAINER
    fi
    DATA_PATH=$(recorded_project_path "$id")
    settings=$DATA_PATH/.ocd
    if [ -z "$DATA_PATH" ]; then DATA_STATUS=no-path
    elif [ ! -d "$DATA_PATH" ]; then DATA_STATUS=missing
    elif ! settings_present "$settings"; then DATA_STATUS=no-settings
    elif ! read_settings "$settings" id; then DATA_STATUS=invalid-settings
    elif [ "$SETTINGS_ID" != "$id" ]; then DATA_STATUS='other-id'
    else DATA_STATUS=ok
    fi
}

# collect_projects: every project in $OCD_PROJECTS_DIR (directories with a name that is not a
# project id are ignored), with its project_status, one array element per project.
# Sets: DATA_IDS DATA_STATUSES DATA_PATHS DATA_IMAGES DATA_CONTAINERS
collect_projects() {
    local d id
    DATA_IDS=() DATA_STATUSES=() DATA_PATHS=() DATA_IMAGES=() DATA_CONTAINERS=()
    for d in "$OCD_PROJECTS_DIR"/*; do
        [ -d "$d" ] || continue
        id=${d##*/}
        valid_project_id "$id" || continue
        project_status "$id"
        DATA_IDS+=("$id")
        DATA_STATUSES+=("$DATA_STATUS")
        DATA_PATHS+=("$DATA_PATH")
        DATA_IMAGES+=("$DATA_IMAGE")
        DATA_CONTAINERS+=("$DATA_CONTAINER")
    done
}

# container_name_owner <name> <project dir>: print the directory of another project (status
# "ok") whose settings use container name <name>; fails when there is none. Two projects with the
# same container name would take each other for "already running": "ocd run" would offer to
# stop the other project's session and "ocd shell" would open a shell in the other project's
# container. The default name comes from the directory's basename, so two "app" directories
# collide. Only projects ocd has data for are checked; a project that was never set up can't
# collide.
container_name_owner() {
    local name=$1 project=$2 i
    collect_projects
    for ((i = 0; i < ${#DATA_IDS[@]}; i++)); do
        if [ "${DATA_STATUSES[i]}" = ok ] && [ "${DATA_PATHS[i]}" != "$project" ] \
                && [ "${DATA_CONTAINERS[i]}" = "$name" ]; then
            printf '%s' "${DATA_PATHS[i]}"
            return 0
        fi
    done
    return 1
}

# count_users <ref>: after collect_projects, print the number of projects (with status "ok")
# that use image <ref>.
count_users() {
    requires_globals DATA_IDS DATA_STATUSES DATA_IMAGES
    local i n=0
    for ((i = 0; i < ${#DATA_IDS[@]}; i++)); do
        if [ "${DATA_STATUSES[i]}" = ok ] && same_image "${DATA_IMAGES[i]}" "$1"; then
            n=$((n + 1))
        fi
    done
    printf '%s' "$n"
}
