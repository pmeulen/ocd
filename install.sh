#!/bin/bash
# install.sh — install ocd from this checkout into OCD_HOME (default ~/.ocd)
#
#   ./install.sh   Install ocd into OCD_HOME
#   ./update.sh    Update the installation in OCD_HOME from this checkout
#
# To install somewhere else, set OCD_HOME (an absolute path) for these scripts and
# for ocd itself. OCD_HOME must be a real directory, not a symlink.
#
# Only bin/, lib/, completion/ and the agent dirs (opencode/, claude/, codex/) are copied, plus the docs (README.md,
# GETTING_STARTED.md, MANUAL.md, SECURITY.md, CHANGELOG.md) into docs/: these are "code" and are replaced as a whole
# on every update. Everything else in OCD_HOME (the secrets enable-lists, ...) is the user's state and is not touched.
# OCD_HOME/VERSION records what was installed from where.
#
# install.sh also creates ocd's agent configuration in OCD_HOME/config/opencode and
# OCD_HOME/config/claude (see the <agent>_seed_config functions in lib/agents.bash; codex has none).
# update.sh leaves it alone.
#
# The working tree is copied as it is, including uncommitted changes.

set -euo pipefail

# The checkout this script is in, following symlinks (no "readlink -f" on older macOS).
_self=${BASH_SOURCE[0]}
while [ -L "$_self" ]; do
    _link=$(readlink "$_self")
    case "$_link" in
        /*) _self=$_link ;;
        *)  _self=$(dirname "$_self")/$_link ;;
    esac
done
# shellcheck source=lib/common.bash
. "$(dirname "$_self")/lib/common.bash"
# shellcheck source=lib/agents.bash
. "$(dirname "$_self")/lib/agents.bash"
# Spelled as on disk (physical_dir), as it is compared with OCD_HOME below.
REPO=$(physical_dir "$(dirname "$_self")")
unset _self _link

OCD_CODE_DIRS="bin lib completion docs $OCD_AGENTS" # what an installation consists of; the rest of DIR is state
# The documentation that goes into DIR/docs, so that the notes of "ocd setup" can point to it
# without needing the checkout.
OCD_DOC_FILES="README.md GETTING_STARTED.md MANUAL.md SECURITY.md CHANGELOG.md"

usage() {
    sed -n '2,/^$/p' "$REPO/install.sh" | sed 's/^# \{0,1\}//' | while IFS= read -r line; do log "$line"; done
    exit "${1:-0}"
}

# Print the value of <key> in the key=value file <file> (empty when absent). Only for VERSION,
# which only says what an update replaces: an unreadable one is shown as version "unknown".
read_key() {
    sed -n "s/^$1=//p" "$2" 2>/dev/null | head -n 1
}

# The version of the checkout: git describe, or "unknown" when it is not a git checkout.
repo_version() {
    git -C "$REPO" describe --always --dirty 2>/dev/null || echo unknown
}

# Swap state, for the EXIT trap: undo a half-finished install or update.
STAGING=
OLD=
cleanup() {
    local x
    if [ -n "$OLD" ] && [ -d "$OLD" ]; then
        # Put back every code dir that was moved aside but not replaced.
        for x in $OCD_CODE_DIRS; do
            if [ -e "$OLD/$x" ] && [ ! -e "$DIR/$x" ]; then
                mv "$OLD/$x" "$DIR/$x"
            fi
        done
        rm -rf "$OLD"
    fi
    if [ -n "$STAGING" ] && [ -d "$STAGING" ]; then
        rm -rf "$STAGING"
    fi
}

# Copy the code dirs into DIR: first into a staging dir next to them, then move
# each into place, so a failed copy leaves the existing installation as it was.
copy_code() {
    local x
    STAGING=$DIR/.ocd-new.$$
    OLD=$DIR/.ocd-old.$$
    trap cleanup EXIT
    run_cmd mkdir "$STAGING" "$OLD" "$STAGING/docs"
    for x in $OCD_CODE_DIRS; do
        [ "$x" != docs ] || continue
        run_cmd cp -R "$REPO/$x" "$STAGING/$x" || die "copying $REPO/$x failed; $DIR was not changed"
    done
    # A missing doc is no reason to refuse an install: ocd works without it.
    for x in $OCD_DOC_FILES; do
        if [ -f "$REPO/$x" ]; then
            run_cmd cp "$REPO/$x" "$STAGING/docs/$x" || die "copying $REPO/$x failed; $DIR was not changed"
        else
            warn "$REPO/$x not found; not installing it in $DIR/docs"
        fi
    done
    for x in $OCD_CODE_DIRS; do
        if [ -e "$DIR/$x" ]; then
            run_cmd mv "$DIR/$x" "$OLD/$x"
        fi
        run_cmd mv "$STAGING/$x" "$DIR/$x"
    done
    run_cmd rm -rf "$OLD" "$STAGING"
    OLD=
    STAGING=
    trap - EXIT
}

write_version() {
    {
        echo "# ocd installation (written by install.sh/update.sh)"
        echo "version=$1"
        echo "source=$REPO"
        echo "installed=$(date -u +%Y-%m-%dT%H:%M:%SZ)"
    } > "$DIR/VERSION"
    log "wrote $DIR/VERSION"
}

# print_next_steps <mode>: tell the user how to get DIR/bin/ocd on PATH, and to keep a
# non-default OCD_HOME set. After an install also how to turn on shell completion; the rc files
# are the user's, so ocd doesn't edit them.
print_next_steps() {
    local found bin_dir=$DIR/bin comp_dir=$DIR/completion
    # shellcheck disable=SC2016 # literally $HOME: the lines the user copies into ~/.zshrc
    if [ "$DIR" = "$HOME/.ocd" ]; then
        bin_dir='$HOME/.ocd/bin' comp_dir='$HOME/.ocd/completion'
    fi
    found=$(command -v ocd 2>/dev/null || true)
    echo >&2
    if [ -z "$found" ]; then
        log "Add ocd to your PATH, e.g. by adding this line to ~/.zshrc:"
        echo >&2
        log "    export PATH=\"$bin_dir:\$PATH\""
    elif [ "$found" != "$DIR/bin/ocd" ]; then
        warn "'ocd' on your PATH is $found, not $DIR/bin/ocd"
        log "Put the installation first on your PATH, e.g. in ~/.zshrc:"
        echo >&2
        log "    export PATH=\"$bin_dir:\$PATH\""
    fi
    if [ "$DIR" != "$HOME/.ocd" ]; then
        echo >&2
        log "ocd needs OCD_HOME on every run to find $DIR; keep it set, e.g. in ~/.zshrc:"
        echo >&2
        log "    export OCD_HOME=\"$DIR\""
    fi
    if [ "$1" = install ]; then
        echo >&2
        log "For tab completion of ocd's commands, images and secrets, add to ~/.zshrc:"
        echo >&2
        log "    . \"$comp_dir/ocd.zsh\""
        echo >&2
        log "or, for bash, to ~/.bash_profile:"
        echo >&2
        log "    . \"$comp_dir/ocd.bash\""
    fi
    echo >&2
}

main() {
    local mode=install
    if [ "${1:-}" = "--update" ]; then
        mode=update
        shift
    fi
    case "${1:-}" in
        "") ;;
        -h|--help|help) usage 0 ;;
        *) log "unexpected argument '$1'; set OCD_HOME to install somewhere else"; usage 1 ;;
    esac

    DIR=${OCD_HOME%/} # set by lib/common.bash: the user's OCD_HOME, or ~/.ocd
    OCD_OPENCODE_CONFIG=$DIR/config/opencode
    OCD_CLAUDE_CONFIG=$DIR/config/claude
    case "$DIR" in
        /*) ;;
        *) die "OCD_HOME must be an absolute path, not '$OCD_HOME'" ;;
    esac

    local x required="bin/ocd lib completion" a
    for a in $OCD_AGENTS; do required="$required $a/Dockerfile"; done
    for x in $required; do
        [ -e "$REPO/$x" ] || die "$REPO/$x not found; run this script from an ocd checkout"
    done

    # A symlink is never needed (OCD_HOME selects another location), and is
    # most likely the development setup ~/.ocd -> checkout: refuse it.
    if [ -L "$DIR" ]; then
        die "$DIR is a symlink (to $(readlink "$DIR")); ocd installs into a real directory only." \
            "To use another location, set OCD_HOME to it"
    fi
    if [ -d "$DIR" ] && [ "$(physical_dir "$DIR")" = "$REPO" ]; then
        die "$DIR is this checkout; nothing to $mode"
    fi

    local old_version='' new_version
    if [ "$mode" = install ]; then
        if [ -e "$DIR/bin/ocd" ] || [ -e "$DIR/VERSION" ]; then
            die "ocd is already installed in $DIR; run $REPO/update.sh to update it"
        fi
        log "installing ocd from $REPO into $DIR"
        [ -d "$DIR" ] || run_cmd mkdir -p "$DIR"
        for a in $OCD_AGENTS; do agent_call seed_config "$a" "$REPO/$a"; done
    else
        if [ ! -f "$DIR/VERSION" ] || [ ! -e "$DIR/bin/ocd" ]; then
            die "ocd is not installed in $DIR; run $REPO/install.sh to install it"
        fi
        old_version=$(read_key version "$DIR/VERSION")
        log "updating ocd in $DIR from $REPO"
    fi

    new_version=$(repo_version)
    copy_code
    write_version "$new_version"

    if [ "$mode" = install ]; then
        log "installed ocd $new_version in $DIR"
    else
        log "updated ocd in $DIR: ${old_version:-unknown} -> $new_version"
    fi
    print_next_steps "$mode"
}

main "$@"
