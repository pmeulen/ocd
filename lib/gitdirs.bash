# The git repositories in a project: every .git directory and .git file, which "ocd run" and
# "ocd shell" mount read-only, and the list of them that tells which ones are new since the last
# start. Why and what stays open: SECURING-GIT.md.
# Sourced by bin/ocd; bash 3.2 compatible.
#
# Git runs commands from a repository's config and hooks (fsmonitor on "git status", filter and
# diff drivers, hooks), also from a git-aware prompt on the Mac. A writable .git would let the
# agent put commands there that run on the Mac. Mounted read-only, .git becomes a mount point in
# the container: the agent can't write in it, nor rename or remove it to put its own in place.

# find_git_dirs <project>: every .git directory and .git file in <project>, as paths relative to
# it, sorted. Returns 1 with the reason in GITDIRS_ERROR when one can't be mounted read-only, or
# shown, as it is; the caller refuses to start rather than leave that repository writable.
# Sets: GITDIRS_PATHS GITDIRS_ERROR
#
# Refused:
#   - a path with ':' or ',' (docker's -v can't express them) or a control character (ocd shows
#     the paths: an ESC would reach the terminal, a newline would break the list file);
#   - a .git symlink: git follows it, docker would resolve it on the Mac (a .git -> ~/.ssh would
#     mount ~/.ssh), and the directory it points to wouldn't be read-only;
#   - a .git file whose gitdir is elsewhere in the project (see check_git_file).
# -iname: macOS filesystems are usually case-insensitive, so git on the Mac takes .GIT for .git.
# -mindepth 1: the project directory itself is never a .git, even when it is named like one.
find_git_dirs() {
    local project=$1 tmp err status=0 path rel shown sorted files=() i
    GITDIRS_PATHS=() GITDIRS_ERROR=''

    # The paths can contain any character but NUL, and a NUL can't be kept in a variable: find
    # writes them to a file. Its stderr is kept for the error message.
    tmp=$(mktemp) || die "could not create a temp file for the .git paths of $project"
    err=$(find "$project" -mindepth 1 -iname .git \( -type d -o -type f -o -type l \) -prune -print0 \
        2>&1 >"$tmp") || status=$?
    if [ "$status" -ne 0 ]; then
        rm -f "$tmp"
        # A directory find can't read may hide a .git. Its messages name paths, which may have
        # control characters of their own.
        err=${err//$'\n'/; }
        err=${err//[[:cntrl:]]/?}
        GITDIRS_ERROR="could not search $project for .git directories (find exit status $status): $err"
        return 1
    fi

    while IFS= read -r -d '' path; do
        rel=${path#"$project"/}
        case "$rel" in
            *[[:cntrl:]]*)
                shown=${rel//[[:cntrl:]]/?}
                GITDIRS_ERROR="the git repository '$shown' has a control character in its path (shown as ?)"
                break ;;
            *[:,]*)
                GITDIRS_ERROR="the git repository '$rel' has ':' or ',' in its path, which docker cannot mount"
                break ;;
        esac
        if [ -L "$path" ]; then
            GITDIRS_ERROR="'$rel' is a symlink; git follows it, but ocd can't mount what it points to read-only"
            break
        fi
        GITDIRS_PATHS+=("$rel")
        if [ -f "$path" ]; then files+=("$rel"); fi
    done < "$tmp"
    rm -f "$tmp"
    if [ -n "$GITDIRS_ERROR" ]; then
        GITDIRS_PATHS=()
        return 1
    fi

    # After all paths are known: a .git file may point into any .git directory.
    for ((i = 0; i < ${#files[@]}; i++)); do
        if ! check_git_file "$project" "${files[i]}"; then
            GITDIRS_PATHS=()
            return 1
        fi
    done

    # Sorted, for a stable list and output. No path has a newline (refused above).
    if [ "${#GITDIRS_PATHS[@]}" -gt 0 ]; then
        sorted=$(printf '%s\n' "${GITDIRS_PATHS[@]}" | LC_ALL=C sort) \
            || die "could not sort the .git paths of $project"
        GITDIRS_PATHS=()
        while IFS= read -r rel; do
            GITDIRS_PATHS+=("$rel")
        done <<< "$sorted"
    fi
}

# check_git_file <project> <rel>: after find_git_dirs has collected GITDIRS_PATHS, check the .git
# file <rel> (linked worktrees, submodules), which names the repository's git directory in a line
# "gitdir: <path>". The file is mounted read-only, but the directory it names is only read-only
# when it is inside a mounted .git directory (a submodule's .git/modules/x, a worktree's
# .git/worktrees/x), or out of the container's reach (outside the project). Anywhere else in the
# project the agent could write its config and hooks: returns 1 with the reason in GITDIRS_ERROR.
# A gitdir that doesn't exist is not refused: git can't use it, and when it is created later,
# the next start refuses it.
#
# The path is read the way git reads it (read_gitfile): the whole file, without its trailing
# whitespace. bash's read stops at a newline and drops NUL bytes, so the file must be one line:
# otherwise "gitdir: x<newline>y" would be x here and "x<newline>y" to git.
check_git_file() {
    requires_globals GITDIRS_PATHS
    local project=$1 rel=$2 file line size len gitdir target p
    file=$project/$rel
    size=$(wc -c < "$file") || { GITDIRS_ERROR="could not read the .git file '$rel'"; return 1; }
    size=$((size))  # BSD wc pads the number with spaces
    # A last line without a newline makes read fail; line is set anyway.
    IFS= read -r line < "$file" || true
    len=$(printf '%s' "$line" | wc -c)
    if [ "$size" -ne "$len" ] && [ "$size" -ne $((len + 1)) ]; then
        GITDIRS_ERROR="the .git file '$rel' is not a single 'gitdir: <path>' line; ocd can't tell where it points"
        return 1
    fi
    line=${line%"${line##*[![:space:]]}"}
    case "$line" in
        'gitdir: '*) gitdir=${line#gitdir: } ;;
        # git refuses it ("invalid gitfile format"): not a repository.
        *) return 0 ;;
    esac
    case "$gitdir" in
        /*) target=$gitdir ;;
        *)  target=$(dirname "$file")/$gitdir ;;
    esac
    # Resolved, as git and docker see it: symlinks followed. Not a directory: git can't use it.
    target=$(physical_dir "$target" 2>/dev/null) || return 0
    path_within "$target" "$project" || return 0
    for p in "${GITDIRS_PATHS[@]}"; do
        if [ -d "$project/$p" ] && path_within "$target" "$project/$p"; then
            return 0
        fi
    done
    GITDIRS_ERROR="the .git file '$rel' points to '${target#"$project"/}', a git directory in the project that ocd doesn't mount read-only"
    return 1
}

# new_git_dirs <list file> [<path>...]: split <path>s (as find_git_dirs gives them) into the ones
# in <list file> (written by write_git_dirs at the last start) and the new ones. Without a list
# file (the first start, a new project id; or an empty <list file> argument) nothing is new:
# there is nothing to compare with. An empty list is a list: every path is new.
# Sets: GITDIRS_NEW GITDIRS_OLD
new_git_dirs() {
    local file=$1 known p
    shift
    GITDIRS_NEW=() GITDIRS_OLD=()
    if [ ! -f "$file" ]; then
        GITDIRS_OLD=("$@")
        return 0
    fi
    # One path per line, so a path is known when it is a whole line: compare with newlines
    # around it. Quoted in the pattern, so * and ? in a path are taken literally.
    known=$(cat "$file") || die "could not read $file"
    known=$'\n'"$known"$'\n'
    for p in "$@"; do
        case "$known" in
            *$'\n'"$p"$'\n'*) GITDIRS_OLD+=("$p") ;;
            *) GITDIRS_NEW+=("$p") ;;
        esac
    done
}

# write_git_dirs <list file> [<path>...]: record <path>s for the next new_git_dirs, one per line.
# Written to a temp file and renamed, so an interrupted write doesn't leave half a list.
# The list must stay out of the agent's reach, or it could hide the repositories it made: it is
# in the project's data directory, of which only subdirectories are mounted (agent_run_args).
write_git_dirs() {
    local file=$1 tmp
    shift
    tmp=$(mktemp "$file.XXXXXX") || die "could not create a temp file next to $file"
    if [ "$#" -gt 0 ]; then
        printf '%s\n' "$@" > "$tmp" || { rm -f "$tmp"; die "could not write $tmp"; }
    fi
    mv -f "$tmp" "$file" || { rm -f "$tmp"; die "could not rename $tmp to $file"; }
}

# log_git_dirs: after new_git_dirs, the list of repositories "ocd run" mounts read-only, the new
# ones first, then the new_git_dirs_notice. Nothing when there are none.
log_git_dirs() {
    requires_globals GITDIRS_NEW GITDIRS_OLD
    local p
    [ "$(( ${#GITDIRS_NEW[@]} + ${#GITDIRS_OLD[@]} ))" -gt 0 ] || return 0
    log "git repositories, mounted read-only (the agent can't change their history, config or hooks):"
    for p in ${GITDIRS_NEW[@]+"${GITDIRS_NEW[@]}"}; do
        log "    $p    (new since the last session)"
    done
    for p in ${GITDIRS_OLD[@]+"${GITDIRS_OLD[@]}"}; do
        log "    $p"
    done
    new_git_dirs_notice
}

# new_git_dirs_notice: after new_git_dirs, the notice about new repositories (none when there are
# none). They are the security signal: one the agent made has its config and hooks.
new_git_dirs_notice() {
    requires_globals GITDIRS_NEW
    local n=${#GITDIRS_NEW[@]} what
    [ "$n" -gt 0 ] || return 0
    if [ "$n" -eq 1 ]; then what="1 new git repository"; else what="$n new git repositories"; fi
    notice "found $what since the last session, which the agent may have created: check .git/config"
    notice "and .git/hooks (with cat or less, which run nothing) before you use git there on your Mac"
}
