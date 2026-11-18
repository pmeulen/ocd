# The current project: which directory it is, which directories are refused, and its settings,
# agent and id. The only lib that sets PROJECT_*; commands read them. The settings files are
# lib/settings.bash, the agent data lib/registry.bash.
# Sourced by bin/ocd; bash 3.2 compatible.

# refuse_project <message>: die with <message>, and a hint on what to do instead: a new user may
# well run ocd in their home directory first.
refuse_project() {
    emit 31 "$1"
    print_stack 1
    log "cd into your project's directory and run 'ocd' there, or name it, e.g.: ocd setup ~/code/myproject"
    log "'ocd help' lists all commands"
    exit 1
}

# Refuse the directories the agent must never get: mounting one would give it what ocd keeps
# from it. The project path is already resolved (physical_dir), so every directory is compared
# both as given and resolved.
#   - $HOME and everything above it.
#   - $OCD_HOME, inside it and above it: every project's history, and the opencode config with
#     the service password. "Above" matters when OCD_HOME is outside $HOME, or deeper inside it.
#     Checked before the hidden directories, to say why the default ~/.ocd is refused.
#   - Every hidden directory in $HOME (~/.ssh, ~/.aws, ~/.config/gh, ...) and ~/Library, with
#     everything in them: that is where tools and apps keep settings and credentials (keys,
#     tokens, cloud logins, browser cookies), and no place for a project. A rule rather than a
#     list of credential dirs, which could never name every tool.
# The messages say why the directory can't be a project, without suggesting that ocd was about
# to mount it: bare "ocd" (a status report) in the home directory is a likely first try.
# Paths with ':' or ',' are refused: docker uses them as separators in mount specs.
check_project() {
    local project=$1 home ocdhome h d no="$1 can't be a project directory"
    # A directory that doesn't exist (an OCD_HOME before install.sh) can't be resolved: then it
    # is compared only as given. The cd error says nothing more than that.
    home=$(physical_dir "$HOME" 2>/dev/null) || home=$HOME
    ocdhome=$(physical_dir "$OCD_HOME" 2>/dev/null) || ocdhome=$OCD_HOME
    for h in "$HOME" "$home"; do
        if path_within "$h" "$project"; then
            refuse_project "$no: the agent would get access to all your files"
        fi
    done
    for d in "$OCD_HOME" "$ocdhome"; do
        if path_within "$project" "$d" || path_within "$d" "$project"; then
            refuse_project "$no: it holds ocd's state (OCD_HOME), with every project's agent data"
        fi
    done
    for h in "$HOME" "$home"; do
        # The project's path relative to the home directory. Outside it the prefix doesn't
        # match and the path stays absolute, starting with '/', which matches neither pattern.
        case "${project#"${h%/}"/}" in
            .*)
                refuse_project "$no: it is in a hidden directory of your home directory, where tools keep their settings and credentials" ;;
            Library|Library/*)
                refuse_project "$no: it is in your Library folder, where macOS and apps keep their data and credentials" ;;
        esac
    done
    case "$project" in
        *[:,]*) die "refusing to mount $project: docker cannot mount paths containing ':' or ','" ;;
    esac
}

# Container name proposed for <project dir> [<agent>], e.g. /x/some_project ->
# ocd-opencode-some-project, or ocd-claude-some-project for claude.
container_name_for_project() {
    local n agent=${2:-$DEFAULT_AGENT}
    n=$(sanitize_name "$(basename "$1")")
    [ -n "$n" ] || n=project
    echo "ocd-$agent-$n"
}

# The project is OCD_PROJECT_ARG (the directory given on the command line) or the current
# directory, resolved, and exactly that is mounted. Not the enclosing git repo: the agent
# sees what you'd expect from the directory you named, and no more. The price is that a
# subdirectory of a repo has no .git in the container.
# ocd itself does not cd there, so relative paths in arguments after "--" (e.g. for
# docker build) keep meaning what they meant where you typed them.
# Sets: PROJECT_DIR PROJECT_FILE
locate_project() {
    local arg=${OCD_PROJECT_ARG:-.}
    [ -d "$arg" ] || die "$arg is not a directory"
    PROJECT_DIR=$(physical_dir "$arg") || die "cannot access $arg"
    check_project "$PROJECT_DIR"
    PROJECT_FILE=$PROJECT_DIR/.ocd
}

# project_cmd <command>: print "ocd <command>" for the project being worked on, with the
# directory when one was given on the command line, for hints the user can copy.
project_cmd() {
    if [ -n "${OCD_PROJECT_ARG:-}" ]; then
        printf 'ocd %s %s' "$1" "$(quote_cmd "$OCD_PROJECT_ARG")"
    else
        printf 'ocd %s' "$1"
    fi
}

# try_load_project: after locate_project, read the project's id from its .ocd, and its settings
# from the project data of that id (lib/settings.bash). Returns 1 when either is missing or
# can't be read, with the reason in SETTINGS_ERROR; for "ocd status", which reports that instead
# of failing. An id without project data has no settings file either, so it is never used: the
# data is never created for an id read from .ocd, which the agent can write.
# Sets: PROJECT_ID PROJECT_IMAGE PROJECT_CONTAINER
# The settings are read before the moved/copied question (claim_project): with an id that is
# another project's, they are that project's settings until the user has answered.
try_load_project() {
    requires_globals PROJECT_FILE
    local id
    PROJECT_ID='' PROJECT_IMAGE='' PROJECT_CONTAINER=''
    read_settings "$PROJECT_FILE" id || return 1
    id=$SETTINGS_ID
    read_settings "$(project_settings_file "$id")" image container || return 1
    # shellcheck disable=SC2034 # PROJECT_CONTAINER is read by the commands
    PROJECT_ID=$id PROJECT_IMAGE=$SETTINGS_IMAGE PROJECT_CONTAINER=$SETTINGS_CONTAINER
}

# load_project: try_load_project, and die with a hint to run setup when that fails.
# Sets: PROJECT_ID PROJECT_IMAGE PROJECT_CONTAINER
load_project() {
    try_load_project || die "$SETTINGS_ERROR; run: $(project_cmd setup)"
}

# project_run_image: the image the project runs: OCD_IMAGE, or else the image in its settings.
# Sets: PROJECT_RUN_IMAGE
# OCD_IMAGE is checked like the image in the settings, so a value such as "--privileged" never
# reaches docker as an option. Only the user sets it, but then ocd doesn't depend on docker
# rejecting it.
project_run_image() {
    requires_globals PROJECT_IMAGE
    if [ -n "${OCD_IMAGE:-}" ]; then
        valid_image_name "$OCD_IMAGE" || die "OCD_IMAGE: '$OCD_IMAGE' is not a valid image name"
        PROJECT_RUN_IMAGE=$OCD_IMAGE
    else
        # shellcheck disable=SC2034 # read by the commands (cmd_run, project_state)
        PROJECT_RUN_IMAGE=$PROJECT_IMAGE
    fi
}

# use_project_image <image> <hint>: the project runs <image>, so its agent is the one
# installed there (they can't disagree). Dies with <hint> when <image> is not an ocd image.
# Sets: PROJECT_AGENT
use_project_image() {
    require_ocd_image "$1" "$2"
    PROJECT_AGENT=$IMG_AGENT
}

# claim_project: for "ocd run" and "ocd shell", after load_project and use_project_image:
# make sure the project's agent data is this project's (claim_project_data, which may ask
# whether the project was moved or copied), create what its agent needs, and write the new id
# to .ocd when it got one (its data then has a copy of the settings).
# load_project has read the settings in the project data, so the data exists: it is never
# created for an id read from .ocd, which the agent can write.
# Sets: PROJECT_ID
claim_project() {
    requires_globals PROJECT_DIR PROJECT_FILE PROJECT_ID PROJECT_AGENT
    claim_project_data "$PROJECT_ID" "$PROJECT_DIR"
    ensure_agent_data "$DATA_ID" "$PROJECT_AGENT"
    if [ "$DATA_ID" != "$PROJECT_ID" ]; then
        PROJECT_ID=$DATA_ID
        write_project_id "$PROJECT_FILE" "$PROJECT_DIR" "$PROJECT_ID"
        log "wrote the new id to $PROJECT_FILE"
    fi
}
