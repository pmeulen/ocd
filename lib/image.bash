# ocd images: reading what they are, the questions for a new one, and building them. The
# "ocd image" commands are lib/cmd_image.bash.
# Sourced by bin/ocd; bash 3.2 compatible.
#
# An ocd image is a docker image with ocd's labels. The labels are the only record of how it
# was built, so docker itself is the database: a project's settings only name the image, and the
# agent, the base and when it was built are read from the image.
#   ocd.managed       true: an ocd image (also what "ocd prune" looks for)
#   ocd.agent         the agent installed in it: one of OCD_AGENTS (opencode, claude, codex)
#   ocd.base          the base image as the user named it (e.g. debian:stable); rebuild pulls it
#                     again, unless it was built or tagged locally (see base_pulled)
#   ocd.base.digest   which version of the base it was built on: the base's repo digest
#                     (debian@sha256:...), or its image id for a base that has none
#   ocd.packages      the extra packages installed with the agent's tools (space separated, may
#                     be empty); rebuild installs them again
#   ocd.image         the name ocd built the image as (normalized, e.g. ocd-x:latest)
# The build date of the image itself is docker's own .Created.
#
# Docker records nothing about the base of an image built with BuildKit (no Parent), which is
# why ocd inspects the base right before the build and keeps the result in labels.
# There is no date of the base: with the containerd image store (Docker Desktop's default) a
# pulled multi-platform base is an image index, whose inspect has an empty Config and no
# Created, also with --platform. Its LastTagTime is when it was pulled or tagged here, not
# when that version was made. The digest is what identifies the version anyway.
#
# An image built FROM an ocd image (e.g. your own Dockerfile adding tools) inherits these labels,
# so it counts as an ocd image of the same agent and can be used with OCD_IMAGE. Rebuilding it
# from the labels would build ocd's Dockerfile and drop what the other Dockerfile added, so ocd
# refuses to: its inherited ocd.image names the image it was built FROM, not itself. Extra
# distro packages don't need such a Dockerfile: they are part of the ocd image (ocd.packages).
#
# Images are shared: every project that names an image uses the same one. That is why a name
# is never built twice from different recipes: "build" only creates new names, and "rebuild"
# only rebuilds an existing image from its own labels.

# Docker build context of <agent> (OCD_ROOT is set by bin/ocd: the directory ocd is installed in): $OCD_ROOT/<agent>.
agent_build_dir() { printf '%s' "$OCD_ROOT/$1"; }

# check_build_context <agent>: the agent's build context must contain the Dockerfile.
check_build_context() {
    local dir
    dir=$(agent_build_dir "$1")
    [ -f "$dir/Dockerfile" ] || die "no Dockerfile in $dir; is ocd installed correctly?"
}

# The labels and .Created, in a fixed order, separated by '|' (not tabs: "read" would merge the
# empty fields between consecutive tabs). tests/mocks/docker prints the same fields in this order.
#
# Formats must use the field names of docker's Go types (e.g. .ID, not .Id as in the JSON). The
# docker CLI first applies the format to its Go type, where a missing value is just empty. Only when
# that fails does it retry on the raw JSON, where any key that is absent is an error: e.g. "Created"
# is absent for an image index (a pulled multi-platform base with the containerd image store).
IMAGE_INFO_FORMAT='{{index .Config.Labels "ocd.managed"}}|{{index .Config.Labels "ocd.agent"}}|{{index .Config.Labels "ocd.base"}}|{{index .Config.Labels "ocd.base.digest"}}|{{.Created}}|{{index .Config.Labels "ocd.packages"}}|{{index .Config.Labels "ocd.image"}}'

# parse_image_info <line>: the labels from one line of IMAGE_INFO_FORMAT output, and what kind
# of image that makes it (IMG_STATE, see image_info).
# A label the image does not have prints as "" or "<no value>", depending on the docker version.
# Sets: the IMG_* of image_info
parse_image_info() {
    local f
    IFS='|' read -r IMG_MANAGED IMG_AGENT IMG_BASE IMG_BASE_DIGEST IMG_CREATED IMG_PACKAGES IMG_NAME <<< "$1"
    for f in IMG_MANAGED IMG_AGENT IMG_BASE IMG_BASE_DIGEST IMG_CREATED IMG_PACKAGES IMG_NAME; do
        [ "${!f}" != "<no value>" ] || printf -v "$f" '%s' ""
    done
    if [ "$IMG_MANAGED" != true ] || [ -z "$IMG_NAME" ]; then IMG_STATE=not-ocd
    elif ! valid_agent "$IMG_AGENT"; then IMG_STATE=unknown-agent
    else IMG_STATE=ok
    fi
}

# image_info <ref>: the labels of the image <ref>, and what kind of image it is. Fails when the
# image does not exist. The labels are empty for an image that is not ocd's. IMG_STATE is:
#   ok             an ocd image (ocd.managed and ocd.image) for an agent ocd knows
#   not-ocd        an image without ocd's labels
#   unknown-agent  an ocd image for an agent this version of ocd doesn't know
#   missing        there is no such image
# Sets: IMG_STATE IMG_MANAGED IMG_AGENT IMG_BASE IMG_BASE_DIGEST IMG_CREATED IMG_PACKAGES IMG_NAME
image_info() {
    local out
    IMG_STATE=missing IMG_MANAGED='' IMG_AGENT='' IMG_BASE='' IMG_BASE_DIGEST=''
    IMG_CREATED='' IMG_PACKAGES='' IMG_NAME=''
    out=$(run_noerr docker image inspect --format "$IMAGE_INFO_FORMAT" "$1") || return 1
    parse_image_info "$out"
}

# is_ocd_image <ref>: image_info <ref>, and true when it is an ocd image (IMG_STATE ok).
is_ocd_image() {
    image_info "$1" && [ "$IMG_STATE" = ok ]
}

# has_ocd_labels <ref>: image_info <ref>, and true when it has ocd's labels (ocd.managed): an ocd
# image, also one built FROM an ocd image or one for an agent this ocd doesn't know. Such an
# image is never a base: the agent is in it already. The Dockerfile would refuse it anyway,
# because it has the user "ocd", but with a message about base images that bring their own user.
has_ocd_labels() {
    image_info "$1" && [ "$IMG_MANAGED" = true ]
}

# is_derived_image <ref>: after image_info of <ref>, true when ocd did not build <ref> itself:
# it was built FROM an ocd image (or tagged from one), and inherited that image's labels. Its
# ocd.image names the image it came from. Its recipe is not in the labels.
is_derived_image() {
    requires_globals IMG_NAME
    [ "$IMG_NAME" != "$(normalize_image_ref "$1")" ]
}

# require_ocd_image <ref> <hint>: image_info for the image a project runs; dies with <hint>
# (what to do about it) when it is missing or not an ocd image: without the labels ocd
# doesn't know which agent is in it.
require_ocd_image() {
    local ref=$1 hint=$2
    # A missing image is handled below: image_info then sets IMG_STATE=missing.
    image_info "$ref" || true
    case "$IMG_STATE" in
        missing)       die "image '$ref' not found; $hint" ;;
        not-ocd)       die "'$ref' is not an ocd image (it doesn't have ocd's labels); $hint" ;;
        unknown-agent) die "image '$ref' has an unknown agent '$IMG_AGENT' (allowed: $OCD_AGENTS); $hint" ;;
    esac
}

# image_repo <ref>: the repository of an image reference, without tag or digest:
# debian:stable -> debian, localhost:5000/x/y:1 -> localhost:5000/x/y.
image_repo() {
    local ref=${1%%@*} last
    last=${ref##*/}
    case "$last" in
        *:*) ref=${ref%:*} ;;
    esac
    printf '%s' "$ref"
}

# registry_repo <ref>: the repository of an image reference written out in full, as Docker
# reports it in .Identity: debian:stable -> docker.io/library/debian, me/x -> docker.io/me/x,
# ghcr.io/a/b:1 -> ghcr.io/a/b. A first component with a "." or ":", or "localhost", is a
# registry; otherwise the image is on Docker Hub, where single names are under "library/".
registry_repo() {
    local repo first
    repo=$(image_repo "$1")
    case "$repo" in
        */*) first=${repo%%/*} ;;
        *) first='' ;;
    esac
    case "$first" in
        *.*|*:*|localhost) ;;
        *) repo=docker.io/$repo ;;
    esac
    case "$repo" in
        docker.io/*/*) ;;
        docker.io/*) repo=docker.io/library/${repo#docker.io/} ;;
    esac
    printf '%s' "$repo"
}

# base_pulled <base>: true when the local <base> was pulled from a registry under its own name,
# so that "docker pull <base>" can update it. Docker records the repositories an image was
# pulled from in .Identity.Pull, which tagging doesn't change: a base built locally has none,
# and a base tagged locally from a pulled image has the repository it was pulled from, not its
# own name; pulling either name fails. Returns 0 (pulled), 1 (built or tagged locally) or 2 (can't
# tell: Docker versions without .Identity), as each caller handles that differently: "ocd image
# rebuild" stops, the rebuild notice of "ocd run" falls back to its usual text. The inspect's
# error is not shown: the base was just found, so a failure here is the missing .Identity, which
# the caller explains (with "ocd -v" it is shown).
base_pulled() {
    local base=$1 out want r
    out=$(run_noerr docker image inspect \
            --format '{{with .Identity}}{{range .Pull}}{{.Repository}} {{end}}{{end}}' "$base") \
        || return 2
    want=$(registry_repo "$base")
    for r in $out; do
        if [ "$r" = "$want" ]; then return 0; fi
    done
    return 1
}

# base_version <base>: the version of the (local) base image that the next build uses. The
# digest is the base's repo digest for its own repository (an image known under several names
# has one per name), else the first one; a base without any has its image id. A repo digest does
# not mean the base came from a registry: with the containerd image store a local build has one
# too, of its own index (base_pulled tells where a base came from).
# Sets: BASE_DIGEST
base_version() {
    local base=$1 out id digests d repo
    BASE_DIGEST=
    out=$(run_noerr docker image inspect --format '{{.ID}}|{{range .RepoDigests}}{{.}} {{end}}' "$base") \
        || return 1
    IFS='|' read -r id digests <<< "$out"
    repo=$(image_repo "$base")
    for d in $digests; do
        if [ -z "$BASE_DIGEST" ]; then BASE_DIGEST=$d; fi
        if [ "${d%@*}" = "$repo" ]; then BASE_DIGEST=$d; break; fi
    done
    BASE_DIGEST=${BASE_DIGEST:-$id}
}

# "ocd run", "ocd shell" and "ocd status" remind the user to rebuild an image older than this,
# see image_age_notice.
OCD_IMAGE_MAX_AGE_DAYS=14

# image_age_notice <image>: after image_info of <image>, tell the user how to update it
# when it is older than OCD_IMAGE_MAX_AGE_DAYS. The software in an image (the agent, the base's
# packages) is what it was when it was built; only a rebuild updates it, and that is easy to forget.
# How to update it depends on where its parts come from:
#   - a derived image (built FROM an ocd image): "ocd image rebuild" refuses it, so the user
#     rebuilds its parent with ocd and then the image itself. Its ocd.base is the parent's, whose
#     own rebuild tells about a local base.
#   - a base built or tagged locally (base_pulled): the rebuild can't pull it, so the user
#     rebuilds the base first.
#   - otherwise (pulled, missing locally so a rebuild pulls it, or Docker can't tell): only
#     "ocd image rebuild".
# The age is in whole days (UTC), from the image's own .Created.
image_age_notice() {
    requires_globals IMG_CREATED IMG_NAME IMG_BASE
    local image=$1 now created age name pulled=0
    now=$(date -u +%s) || die "could not read the current time (date -u +%s)"
    # Docker always reports .Created for an image it can run; if it can't be read, the age is
    # unknown, and a reminder must not stop the command.
    created=$(epoch_day "$IMG_CREATED") || return 0
    age=$(( (now / 86400) - created ))
    [ "$age" -gt "$OCD_IMAGE_MAX_AGE_DAYS" ] || return 0

    name=$(short_ref "$image")
    # Where the base came from is asked before the notice is printed, so the docker commands
    # that show_cmd prints don't end up between its lines.
    if is_derived_image "$image"; then
        pulled=derived
    elif [ -n "$IMG_BASE" ] && run_quiet docker image inspect "$IMG_BASE"; then
        base_pulled "$IMG_BASE" || pulled=$?
    fi
    notice "image '$name' was built $age days ago; to update the agent and the other software in it:"
    case "$pulled" in
        derived)
            notice "  1. rebuild the ocd image it is built FROM: ocd image rebuild $(short_ref "$IMG_NAME")"
            notice "  2. then rebuild or re-tag '$name' from it (docker build --no-cache, as a cached build keeps the old image)"
            ;;
        1)
            notice "  1. rebuild its base image '$IMG_BASE' yourself (it was built or tagged locally, so ocd can't pull it)"
            notice "  2. then rebuild the image: ocd image rebuild $name"
            ;;
        *)
            notice "  ocd image rebuild $name"
            ;;
    esac
}

# Image references as docker image ls prints them, so that two names for the same image
# compare equal: "name" means "name:latest", and Docker Hub's host (docker.io, or its old name
# index.docker.io) and "library/" for official images are left out, as docker does.
# The short form is kept (rather than spelling everything out in full) because it is what
# ocd has always written to the ocd.image label.
normalize_image_ref() {
    local ref=$1
    case "$ref" in
        docker.io/*)       ref=${ref#docker.io/} ;;
        index.docker.io/*) ref=${ref#index.docker.io/} ;;
    esac
    case "$ref" in
        library/*/*) ;;                          # not an official image: keep the path
        library/*) ref=${ref#library/} ;;
    esac
    case "$ref" in
        *@*) ;;                                  # by digest: leave as is
        *) case "${ref##*/}" in
               *:*) ;;
               *) ref=$ref:latest ;;
           esac ;;
    esac
    printf '%s' "$ref"
}

# same_image <ref> <ref>: true when both name the same image (see normalize_image_ref).
same_image() { [ "$(normalize_image_ref "$1")" = "$(normalize_image_ref "$2")" ]; }

# Formatting of what docker reports, for listings:
#   short_ref ocd-x:latest -> ocd-x (as the names are proposed and written to the settings)
#   short_digest debian@sha256:0123456789abcdef... -> sha256:0123456789ab
#   short_date 2026-11-20T10:11:12.123Z -> 2026-11-20, short_time -> 2026-11-20 10:11
short_ref() {
    case "$1" in
        *@*) printf '%s' "$1" ;;
        *:latest) printf '%s' "${1%:latest}" ;;
        *) printf '%s' "$1" ;;
    esac
}
short_digest() { local d=${1#*@}; printf '%s' "${d:0:19}"; }
short_date() { printf '%s' "${1:0:10}"; }
short_time() { if [ -n "$1" ]; then printf '%s %s' "${1:0:10}" "${1:11:5}"; fi; }

# list_ocd_image_refs: print the tagged images with ocd's label ("repo:tag"), one per line, sorted.
# The same image may have several tags; each is listed. Untagged images, left behind by rebuilds,
# are not: they can't be chosen. Only the listing, without inspecting the images, so it is fast
# enough for shell completion. Returns 1 when docker fails.
list_ocd_image_refs() {
    local out ref
    out=$(run_checked docker image ls --filter "label=$OCD_LABEL" \
            --format '{{.ID}}	{{.Repository}}:{{.Tag}}') || return 1
    while IFS='	' read -r _ ref; do  # _: the image id (not needed)
        case "$ref" in ''|*'<none>'*) continue ;; esac
        printf '%s\n' "$ref"
    done < <(printf '%s\n' "$out" | sort -t '	' -k2,2 -u)
}

# collect_ocd_images: the tagged ocd images (see list_ocd_image_refs) whose labels ocd can read,
# one array element per image.
# Sets: IMAGES_REFS IMAGES_AGENTS IMAGES_BASES IMAGES_DIGESTS IMAGES_CREATED IMAGES_PACKAGES
collect_ocd_images() {
    local out ref refs=() line i
    IMAGES_REFS=() IMAGES_AGENTS=() IMAGES_BASES=() IMAGES_DIGESTS=()
    IMAGES_CREATED=() IMAGES_PACKAGES=()
    out=$(list_ocd_image_refs) || die "could not list images"
    while IFS= read -r ref; do
        [ -z "$ref" ] || refs+=("$ref")
    done <<< "$out"
    [ "${#refs[@]}" -gt 0 ] || return 0
    # One inspect for all of them; docker prints one line per image, in the order given.
    out=$(run_checked docker image inspect --format "$IMAGE_INFO_FORMAT" "${refs[@]}") || die "could not inspect the ocd images"
    i=0
    while IFS= read -r line; do
        [ "$i" -lt "${#refs[@]}" ] || break
        parse_image_info "$line"
        if [ "$IMG_STATE" = ok ]; then
            IMAGES_REFS+=("$(short_ref "${refs[i]}")")
            IMAGES_AGENTS+=("$IMG_AGENT")
            IMAGES_BASES+=("$IMG_BASE")
            IMAGES_DIGESTS+=("$IMG_BASE_DIGEST")
            IMAGES_CREATED+=("$IMG_CREATED")
            IMAGES_PACKAGES+=("$IMG_PACKAGES")
        fi
        i=$((i + 1))
    done <<< "$out"
}

# check_base_image <base>: the base image must exist locally; offers to pull it when it
# doesn't. Returns 1 when the user does not want to proceed with this base image.
check_base_image() {
    local base=$1
    if run_quiet docker image inspect "$base"; then
        return 0
    fi
    log "base image '$base' is not available locally"
    if ask_yes_no "Pull '$base' now?" y; then
        if run_cmd docker pull "$base"; then
            return 0
        fi
        log "pulling '$base' failed"
    fi
    return 1
}

# Image name proposed for <base image> [<agent>], based on the repository name only
# (the last path component, without registry, namespace or digest):
#   debian:stable -> ocd-opencode-debian-stable (opencode), ocd-claude-debian-stable (claude)
#   ghcr.io/openconext/openconext-basecontainers/php85-apache2-node24 -> ocd-opencode-php85-apache2-node24
image_name_for_base() {
    local n agent=${2:-$DEFAULT_AGENT}
    n=${1%%@*}    # drop any digest (@sha256:...)
    n=${n##*/}    # keep only the last path component (drop registry/namespace)
    n=$(sanitize_name "$n")
    [ -n "$n" ] || n=base
    echo "ocd-$agent-$n"
}

# free_image_name <base> <agent>: the image name proposed for a new image: the default name
# for the base (image_name_for_base), or with -2, -3, ... when an image of that name exists.
# The default name keeps only the last part of the base's repository, so e.g. foo/php:8 and
# bar/php:8 would both get ocd-opencode-php-8.
free_image_name() {
    local name n=2
    name=$(image_name_for_base "$1" "$2")
    if ! run_quiet docker image inspect "$name"; then printf '%s' "$name"; return 0; fi
    while run_quiet docker image inspect "$name-$n"; do n=$((n + 1)); done
    printf '%s' "$name-$n"
}

# ask_agent <default agent>: ask which agent to build an image for.
# Sets: NEW_AGENT
ask_agent() {
    local default=$1 a n=0 i=1
    NEW_AGENT=''
    log "Which coding agent should the new image have? ocd installs it in the image."
    for a in $OCD_AGENTS; do
        n=$((n + 1))
        if [ "$a" = "$default" ]; then i=$n; fi
    done
    # shellcheck disable=SC2086 # OCD_AGENTS is a list of words
    choose_from "Coding agent to run" "$i" $OCD_AGENTS
    n=0
    for a in $OCD_AGENTS; do
        n=$((n + 1))
        if [ "$n" = "$REPLY" ]; then NEW_AGENT=$a; fi
    done
}

# ask_new_image <default agent>: ask what to build.
# Sets: NEW_AGENT NEW_BASE NEW_PACKAGES NEW_IMAGE
# The name must be new: building over an existing image would change it for every project
# that uses it (or overwrite an image that isn't ocd's at all, like the base itself).
ask_new_image() {
    local base parent name i same=''
    NEW_AGENT='' NEW_BASE='' NEW_PACKAGES='' NEW_IMAGE=''
    ask_agent "$1"
    check_build_context "$NEW_AGENT"

    echo >&2
    log "The base image is what the image is built on: choose one with the development tools the agent"
    log "needs for your projects. It must have apt, apk or dnf: ocd uses it to install the agent"
    log "and the tools it relies on (git, ripgrep, ...), nano and python3."
    while true; do
        ask "Base image to build on" "$DEFAULT_BASE"
        base=$REPLY
        if ! valid_image_name "$base"; then
            log "'$base' is not a valid image name"
            continue
        fi
        if ! check_base_image "$base"; then
            log "choose a base image that exists, or allow pulling '$base'"
            continue
        fi
        if has_ocd_labels "$base"; then
            parent=''
            if [ -n "$IMG_BASE" ]; then parent=" ('$IMG_BASE')"; fi
            log "'$base' is an ocd image (or built FROM one): ocd installs the agent on a base image, not on an ocd image"
            log "choose the base image it was built on$parent, or choose '$base' itself as a project's image with 'ocd setup'"
            continue
        fi
        break
    done
    NEW_BASE=$base

    echo >&2
    log "Extra packages are installed in the image together with the agent's tools, e.g. shellcheck."
    log "Use the package names of the base image's package manager (apt, apk or dnf). Enter for none."
    while true; do
        ask_optional "Extra packages to install"
        if valid_packages "$REPLY"; then break; fi
        log "'$REPLY' is not a list of package names (space separated, e.g.: shellcheck jq)"
    done
    NEW_PACKAGES=$(normalize_packages "$REPLY")

    # Not an error: e.g. one image per team or per pinned version. But the user may not know.
    collect_ocd_images
    for i in ${IMAGES_REFS[@]+"${!IMAGES_REFS[@]}"}; do
        if [ "${IMAGES_AGENTS[i]}" = "$NEW_AGENT" ] && [ "${IMAGES_BASES[i]}" = "$NEW_BASE" ] \
                && [ "${IMAGES_PACKAGES[i]}" = "$NEW_PACKAGES" ]; then
            same="$same ${IMAGES_REFS[i]}"
        fi
    done
    if [ -n "$same" ]; then
        log "note: there already is a $NEW_AGENT image built from $NEW_BASE${NEW_PACKAGES:+ with $NEW_PACKAGES}:$same"
        log "projects can share it ('ocd setup'); building another one is fine too"
    fi

    while true; do
        ask "Name of the new image" "$(free_image_name "$NEW_BASE" "$NEW_AGENT")"
        name=$REPLY
        if ! valid_image_name "$name"; then
            log "'$name' is not a valid image name"
            continue
        fi
        # Docker refuses a repository with uppercase letters, but only at "docker build", after
        # setup's last question. A tag may have them. (So may a registry host, which a name for
        # a local image has no reason to include.) [[:upper:]] rather than [A-Z]: bash 3.2
        # matches a range in the locale's collation order, where [A-Z] also matches lowercase.
        case "$(image_repo "$name")" in
            *[[:upper:]]*)
                log "'$name': docker requires a lowercase image name (a tag after ':' may have uppercase)"
                continue ;;
        esac
        if same_image "$name" "$NEW_BASE"; then
            log "the name must differ from the base image '$NEW_BASE'"
            continue
        fi
        if is_ocd_image "$name"; then
            log "'$name' already exists: the $IMG_AGENT image built from ${IMG_BASE:-an unknown base}; choose another name"
            continue
        elif [ "$IMG_STATE" != missing ]; then
            log "'$name' is an existing image that ocd did not build; choose another name"
            continue
        fi
        break
    done
    # shellcheck disable=SC2034 # read by the callers (cmd_image_build, choose_image)
    NEW_IMAGE=$name
}

# build_image <name> <agent> <base> <packages> [docker build args...]: build the ocd image
# <name> with <agent> and the extra <packages> on top of the local image <base>, labelled with
# what it is built from.
build_image() {
    local name=$1 agent=$2 base=$3 packages=$4
    shift 4
    check_build_context "$agent"
    valid_packages "$packages" || die "invalid extra packages '$packages'"
    base_version "$base" || die "base image '$base' not found"
    log "building $agent image '$name' on top of base '$base'${packages:+, with $packages}"
    # No project id in the labels: an image is shared by all projects that name it.
    run_cmd docker build -t "$name" --build-arg BASE="$base" \
        --label "$OCD_LABEL" --label ocd.agent="$agent" --label ocd.base="$base" \
        --label ocd.base.digest="$BASE_DIGEST" \
        --label ocd.packages="$packages" --build-arg OCD_PACKAGES="$packages" \
        --label ocd.image="$(normalize_image_ref "$name")" \
        "$@" "$(agent_build_dir "$agent")"
}

