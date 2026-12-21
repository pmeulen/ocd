# The coding agents: everything that differs per agent, apart from its Dockerfile (<agent>/ in
# OCD_ROOT) and the agents column of OCD_SECRET_DEFS (lib/secrets.bash).
# Sourced by bin/ocd and install.sh; bash 3.2 compatible.
# Library files only define constants and functions: nothing runs when they are sourced.
#
# Every agent <a> in OCD_AGENTS defines these functions, called through agent_call:
#   <a>_seed_config <dist dir>     install.sh: create ocd's configuration of the agent in OCD_HOME
#   <a>_data_subdirs               print the subdirs of the project data the agent uses
#   <a>_seed_data <data dir>       fill a project's new data subdirs (e.g. with templates)
#   <a>_run_args <home> <data dir> append the agent's "docker run" options to AGENT_ARGS
#   <a>_setup_notes <data dir>     what "ocd setup" tells about where the agent keeps its data
# tests/unit.bats checks that each agent has all of them.

# The settings below are read by the other lib files and install.sh. ShellCheck checks each
# file on its own, so it sees them as unused here; the directive covers only this group.
# shellcheck disable=SC2034
{
# The coding agents ocd can run. Each has a directory in OCD_ROOT with its Dockerfile.
OCD_AGENTS="opencode claude codex"
DEFAULT_AGENT=opencode # proposed when building a new image
OPENCODE_CONFIG_DIR="$HOME/.config/opencode" # The user's own opencode configuration: install.sh seeds ocd's from it
OCD_OPENCODE_CONFIG="$OCD_HOME/config/opencode" # ocd's opencode configuration, mounted read-only in the containers
OCD_CLAUDE_CONFIG="$OCD_HOME/config/claude" # templates for a new project's claude config (copied, never mounted)
}

# One of OCD_AGENTS.
valid_agent() {
    case " $OCD_AGENTS " in
        *" $1 "*) [ -n "$1" ] ;;
        *) return 1 ;;
    esac
}

# agent_call <function> <agent> [args...]: call <agent>_<function>. The agent is checked first,
# so a function name is never made from an unchecked string (an agent comes from an image label).
agent_call() {
    local fn=$1 agent=$2
    shift 2
    valid_agent "$agent" || die "internal error: unknown agent '$agent'"
    "${agent}_$fn" "$@"
}

# agent_run_args <agent> <home> <data dir>: the "docker run" options of <agent>.
# Sets: AGENT_ARGS
agent_run_args() {
    AGENT_ARGS=()
    agent_call run_args "$@"
}

# Print the data subdirs of every agent, space separated: what a copied project's history consists of.
all_data_subdirs() {
    local a subs='' agent_subs
    for a in $OCD_AGENTS; do
        # "|| exit 1" rather than relying on set -e, which a caller's "if" or "||" turns off; the
        # die in the subshell has already said what went wrong.
        agent_subs=$(agent_call data_subdirs "$a") || exit 1
        subs="$subs $agent_subs"
    done
    printf '%s' "${subs# }"
}

# ---- opencode ------------------------------------------------------------------------------
#
# ocd's opencode configuration (OCD_OPENCODE_CONFIG) is shared by all projects and mounted
# read-only. The project data has the opencode database, state and cache.

# The files opencode_seed_config puts in OCD_OPENCODE_CONFIG. Each comes from the user's own
# ~/.config/opencode when it is there, otherwise from opencode/<file>.dist, except
# service.json: see opencode_seed_config.
OPENCODE_CONFIG_FILES="cli.json opencode.jsonc service.json"
# Copied from the user's ~/.config/opencode only when it is there; it has no .dist. opencode
# reads both opencode.json and opencode.jsonc from its config dir, in that order, and merges
# them: a key in opencode.jsonc wins, and opencode writes its changes to opencode.jsonc. So
# copying both gives the container the configuration the user has on the host.
OPENCODE_CONFIG_OPTIONAL_FILES="opencode.json"

# Print a random password: 32 random bytes, base64 without the characters
# that are special in JSON, URLs or sed (= + /), ~40 characters.
random_password() {
    head -c 32 /dev/urandom | base64 | tr -d '\n=+/'
}

# write_service_json <template> <file>: write <template> to <file> (mode 600) with
# @PASSWORD@ replaced by a new random password.
write_service_json() {
    local template=$1 file=$2 password
    password=$(random_password)
    [ -n "$password" ] || die "could not generate a password for $file"
    ( umask 077; sed "s/@PASSWORD@/$password/" "$template" > "$file" ) \
        || die "could not write $file"
    log "wrote $file (with a new random password)"
}

# opencode_seed_config <dist dir>: create OCD_OPENCODE_CONFIG with the files in
# OPENCODE_CONFIG_FILES, and those in OPENCODE_CONFIG_OPTIONAL_FILES that the user has. Files
# that are already there are kept. The others are copied from OPENCODE_CONFIG_DIR (the user's
# ~/.config/opencode) when it has them, otherwise from <dist dir>/<file>.dist.
#
# service.json is never copied from ~/.config/opencode: it holds the password of the
# opencode service on the host, and the agent in the container can read this config.
# ocd's service.json always gets its own random password. opencode would otherwise
# generate one and write it to its config dir, which it cannot: that dir is mounted
# read-only.
opencode_seed_config() {
    local dist=$1 dir=$OCD_OPENCODE_CONFIG f
    log "creating ocd's opencode configuration in $dir"
    if [ ! -d "$dir" ]; then
        run_cmd mkdir -p "$dir" || die "could not create $dir"
    fi
    for f in $OPENCODE_CONFIG_FILES; do
        [ -f "$dist/$f.dist" ] || die "$dist/$f.dist not found"
        if [ -e "$dir/$f" ]; then
            log "keeping existing $dir/$f"
        elif [ "$f" = service.json ]; then
            write_service_json "$dist/$f.dist" "$dir/$f"
        elif [ -f "$OPENCODE_CONFIG_DIR/$f" ]; then
            run_cmd cp "$OPENCODE_CONFIG_DIR/$f" "$dir/$f" || die "could not copy $OPENCODE_CONFIG_DIR/$f"
        else
            run_cmd cp "$dist/$f.dist" "$dir/$f" || die "could not copy $dist/$f.dist"
        fi
    done
    for f in $OPENCODE_CONFIG_OPTIONAL_FILES; do
        if [ -e "$dir/$f" ]; then
            log "keeping existing $dir/$f"
        elif [ -f "$OPENCODE_CONFIG_DIR/$f" ]; then
            run_cmd cp "$OPENCODE_CONFIG_DIR/$f" "$dir/$f" || die "could not copy $OPENCODE_CONFIG_DIR/$f"
        fi
    done
}

opencode_data_subdirs() { printf '%s' "data state cache"; }

opencode_seed_data() { :; }

# opencode_run_args <home> <data dir>
opencode_run_args() {
    local home=$1 data=$2
    # Without this check docker would create the missing mount source itself.
    [ -d "$OCD_OPENCODE_CONFIG" ] \
        || die "$OCD_OPENCODE_CONFIG not found; ocd mounts its opencode configuration from there (read-only)." \
               "It is created by install.sh"
    # Terminal.app does not understand the kitty graphics probe or OSC 8
    # hyperlinks that opencode's TUI library may emit, and prints them as
    # garbage. In that case tell the TUI library (via env vars) to disable them.
    # OPENTUI_FORCE_EXPLICIT_WIDTH=0 skips the text-width probe on the alternate
    # screen: it saves and restores the cursor with CSI s/u, which in Terminal.app
    # overwrites the cursor position saved when entering the alternate screen, so
    # after exit the cursor lands at the top of the window and output overwrites
    # earlier text.
    if [ "${TERM_PROGRAM:-}" = "Apple_Terminal" ]; then
        AGENT_ARGS+=(-e OPENTUI_GRAPHICS=0 -e FORCE_HYPERLINK=0 -e OPENTUI_FORCE_EXPLICIT_WIDTH=0)
    fi
    # Config is read-only: otherwise the agent could change settings (or add MCP
    # servers) for every ocd opencode container. The data is mounted at opencode's
    # default locations, so no XDG_* variables are needed. Only opencode's own
    # subdirectories: other tools' caches stay in the container.
    # shellcheck disable=SC2034 # read by docker_run_args (lib/cmd_run.bash)
    AGENT_ARGS+=(
        -v "$OCD_OPENCODE_CONFIG:$home/.config/opencode:ro"
        -v "$data/data:$home/.local/share/opencode"
        -v "$data/state:$home/.local/state/opencode"
        -v "$data/cache:$home/.cache/opencode"
    )
}

opencode_setup_notes() {
    log "The opencode database (prompt history, any API keys you add through opencode's UI) is stored in"
    log "$1, outside the project. The id in .ocd is the key to it:"
    echo >&2
    log "* Don't commit .ocd (add it to your .gitignore), or at least keep the repository private"
    log "* Add your API keys with an ocd secret instead of in the opencode UI: the secret is kept in the"
    log "  macOS keychain and works in all your opencode projects:"
    log "  - OpenCode's own models (opencode/* and opencode-go/*): create a service-account key (oc_sk_...)"
    log "    at https://opencode.ai/console, then: ocd secret add OPENCODE_API_KEY"
    log "  - other providers: 'ocd secret list' shows the API keys ocd can pass to opencode"
}

# ---- claude --------------------------------------------------------------------------------
#
# Claude keeps all its state in one directory (CLAUDE_CONFIG_DIR): settings and the
# frequently rewritten .claude.json (onboarding, folder trust, MCP servers) sit next to
# credentials and sessions. There is no read-only part to split off as with opencode, so
# the whole directory is per project and writable. What the agent changes there affects
# only this project, which can already change its own .claude/settings.json anyway.
# A new project's directory starts with copies of the templates in OCD_CLAUDE_CONFIG.

# The templates, as "<file in OCD_CLAUDE_CONFIG>:<name in the claude data dir>". The file in
# OCD_CLAUDE_CONFIG comes from claude/<file>.dist.
CLAUDE_TEMPLATES="claude.json:.claude.json settings.json:settings.json"

# claude_seed_config <dist dir>: create OCD_CLAUDE_CONFIG with the templates from
# <dist dir>/<file>.dist. Files that are already there are kept: the user may have edited them.
#
# Unlike opencode's config these are never copied from the host's ~/.claude.json or
# ~/.claude/settings.json: those hold host project paths and trust decisions, MCP servers and
# hooks that run host commands, and account details. In a container they would leak
# information and fail in confusing ways.
claude_seed_config() {
    local dist=$1 dir=$OCD_CLAUDE_CONFIG pair f
    log "creating ocd's claude configuration in $dir"
    if [ ! -d "$dir" ]; then
        run_cmd mkdir -p "$dir" || die "could not create $dir"
    fi
    for pair in $CLAUDE_TEMPLATES; do
        f=${pair%%:*}
        [ -f "$dist/$f.dist" ] || die "$dist/$f.dist not found"
        if [ -e "$dir/$f" ]; then
            log "keeping existing $dir/$f"
        else
            run_cmd cp "$dist/$f.dist" "$dir/$f" || die "could not copy $dist/$f.dist"
        fi
    done
}

claude_data_subdirs() { printf '%s' claude; }

# claude_seed_data <data dir>: copy the templates into the new claude subdir. A missing
# template is skipped; claude then starts like a fresh install.
claude_seed_data() {
    local dir=$1/claude pair src
    for pair in $CLAUDE_TEMPLATES; do
        src=$OCD_CLAUDE_CONFIG/${pair%%:*}
        if [ -f "$src" ]; then
            run_cmd cp "$src" "$dir/${pair#*:}" || die "could not copy $src"
        else
            warn "$src not found; not seeding ${pair#*:} (install.sh creates it)"
        fi
    done
}

# claude_run_args <home> <data dir>
claude_run_args() {
    local home=$1 data=$2
    # shellcheck disable=SC2034 # read by docker_run_args (lib/cmd_run.bash)
    AGENT_ARGS+=(
        -e CLAUDE_CONFIG_DIR="$home/.claude"
        -v "$data/claude:$home/.claude"
    )
}

claude_setup_notes() {
    log "Claude's data (sessions, history, settings, credentials of a /login) is stored in"
    log "$1/claude, outside the project. The id in .ocd is the key to it:"
    echo >&2
    log "* Don't commit .ocd (add it to your .gitignore), or at least keep the repository private"
    log "* Log in once for all projects with an ocd secret instead of /login in every project:"
    log "  - Claude Pro/Max subscription: run 'claude setup-token' (on your Mac, or in 'ocd shell'),"
    log "    then: ocd secret add CLAUDE_CODE_OAUTH_TOKEN (the token starts with sk-ant-oat)"
    log "  - API billing: ocd secret add ANTHROPIC_API_KEY (used instead of the subscription when both are set)"
    log "* New projects start with the settings in $OCD_CLAUDE_CONFIG"
}

# ---- codex ---------------------------------------------------------------------------------
#
# Codex keeps all its state in CODEX_HOME (~/.codex): config.toml, which it rewrites itself
# (folder trust, notices, /model), the login (auth.json), sessions and history. As with claude
# the whole directory is per project and writable, and starts empty.
#
# What running in the container needs (Codex's own sandbox - bwrap - off, no update check, no
# background daemon) is not ocd's configuration but part of the image: codex/config.toml becomes
# /etc/codex/config.toml, the lowest layer of Codex's configuration. So there is nothing to seed,
# and installations from before codex was supported need nothing from install.sh.
#
# A Codex login is per project. Codex refreshes it and rewrites auth.json as it goes. A refresh token
# can be used only once: copies of one login in several projects would log each other out, and one
# shared, writable login would let the agent of one project swap in another account for all of them.

codex_seed_config() { :; }

codex_data_subdirs() { printf '%s' codex; }

codex_seed_data() { :; }

# codex_run_args <home> <data dir>: ~/.codex is Codex's default CODEX_HOME, so no variable
# is needed.
codex_run_args() {
    local home=$1 data=$2
    # shellcheck disable=SC2034 # read by docker_run_args (lib/cmd_run.bash)
    AGENT_ARGS+=(-v "$data/codex:$home/.codex")
}

# The ChatGPT browser login can't work here: its callback listens on 127.0.0.1 inside the
# container, where the Mac's browser can't reach it, so login must use the device code flow.
codex_setup_notes() {
    log "Codex's data (sessions, history, config.toml, the login in auth.json) is stored in"
    log "$1/codex, outside the project. The id in .ocd is the key to it:"
    echo >&2
    log "* Don't commit .ocd (add it to your .gitignore), or at least keep the repository private"
    log "* Codex asks you to log in once per project; the login is kept in the project's data:"
    log "  - ChatGPT plan: choose 'Sign in with Device Code' (the browser sign-in can't reach the"
    log "    container). Turn on device code login in ChatGPT's security settings first."
    log "  - API billing: ocd secret add OPENAI_API_KEY; Codex offers it on its sign-in screen"
}
