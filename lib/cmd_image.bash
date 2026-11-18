# "ocd image list|build|rebuild". The images themselves are lib/image.bash; the arguments are
# parsed by lib/cli.bash (CLI_COMMANDS).
# Sourced by bin/ocd; bash 3.2 compatible.

# ocd image list: the ocd images, what they are built from and how many projects use them.
cmd_image_list() {
    local i
    require_docker
    collect_ocd_images
    if [ "${#IMAGES_REFS[@]}" -eq 0 ]; then
        log "no ocd images; build one with 'ocd image build' (or 'ocd setup' in a project)"
        return 0
    fi
    collect_projects
    # PACKAGES last: it has no fixed width.
    printf '%-28s  %-8s  %-28s  %-19s  %-10s  %-8s  %s\n' \
        NAME AGENT BASE BASE-DIGEST BUILT PROJECTS PACKAGES
    for i in "${!IMAGES_REFS[@]}"; do
        printf '%-28s  %-8s  %-28s  %-19s  %-10s  %-8s  %s\n' "${IMAGES_REFS[i]}" "${IMAGES_AGENTS[i]}" \
            "${IMAGES_BASES[i]:--}" "$(short_digest "${IMAGES_DIGESTS[i]:--}")" \
            "$(short_date "${IMAGES_CREATED[i]:--}")" \
            "$(count_users "${IMAGES_REFS[i]}")" "${IMAGES_PACKAGES[i]:--}"
    done
}

# ocd image build [-- docker build args...]: build a new ocd image, asking what to build.
cmd_image_build() {
    require_docker
    require_tty
    ask_new_image "$DEFAULT_AGENT"
    build_image "$NEW_IMAGE" "$NEW_AGENT" "$NEW_BASE" "$NEW_PACKAGES" "$@" || die "building '$NEW_IMAGE' failed"
    log "built '$NEW_IMAGE'; choose it for a project with 'ocd setup'"
}

# ocd image rebuild [<image>] [--packages <list>] [-- docker build args...]: pull the image's
# base from the registry (unless it was built or tagged locally), then rebuild it
# without the build cache, with the agent, base and extra packages from its labels. This is
# how an image gets a new version of the agent, the base or the Dockerfile. Without <image>: the image of the project in the current directory.
# Arguments: <image> (may be empty), <packages given> (y/n), <packages>, docker build args.
# With --packages the list replaces the image's extra packages, for every project using it.
cmd_image_rebuild() {
    local name=$1 set_packages=$2 packages=$3 hint="build a new one with 'ocd image build'" n
    shift 3
    require_docker
    if [ -z "$name" ]; then
        locate_project
        settings_present "$PROJECT_FILE" \
            || die "no .ocd in $PROJECT_DIR; name the image to rebuild: ocd image rebuild <image> ('ocd image list' shows them)"
        load_project
        name=$PROJECT_IMAGE
        hint="run 'ocd setup' to choose or build another image"
    fi
    require_ocd_image "$name" "$hint"
    [ -n "$IMG_BASE" ] || die "image '$name' has no ocd.base label, so ocd doesn't know what to rebuild it from; $hint"
    # Rebuilding a derived image from its labels would lose what was added to it.
    if is_derived_image "$name"; then
        local from
        # shellcheck disable=SC2153 # not a misspelling: IMG_NAME is set by image_info (lib/image.bash)
        from=$(short_ref "$IMG_NAME")
        log "'$name' is not the image ocd built: its labels come from '$from', e.g. because"
        log "your own Dockerfile builds FROM it. Rebuilding '$name' from those labels would lose what that"
        log "Dockerfile added. Rebuild '$from' with ocd, then '$name' with your own Dockerfile;"
        die "or add distro packages to an ocd image: ocd image rebuild <image> --packages \"<packages>\""
    fi
    local agent=$IMG_AGENT base=$IMG_BASE
    check_build_context "$agent"
    if [ "$set_packages" = y ]; then
        packages=$(normalize_packages "$packages")
        if [ "$packages" != "$IMG_PACKAGES" ]; then
            log "extra packages: '${IMG_PACKAGES:-none}' -> '${packages:-none}'"
        fi
    else
        packages=$IMG_PACKAGES
    fi

    # The base is checked by "ocd image build", but its name may have been tagged to another image
    # since then.
    if has_ocd_labels "$base"; then
        die "base image '$base' of '$name' is an ocd image (or built FROM one) now; ocd installs the agent on a base image: tag the base image as '$base' again, or $hint"
    fi

    collect_projects
    n=$(count_users "$name")
    log "rebuilding the $agent image '$name' from '$base'; it is used by $(plural "$n" project)"
    # A base that is missing locally can only come from a registry.
    local pull=y pulled=0
    if run_quiet docker image inspect "$base"; then
        base_pulled "$base" || pulled=$?
        case "$pulled" in
            1) pull=n ;;
            2) die "can't read where base image '$base' came from (.Identity in 'docker image inspect'); ocd image rebuild needs a newer Docker" ;;
        esac
    fi
    if [ "$pull" = y ]; then
        log "pulling base image '$base'"
        run_cmd docker pull "$base" || die "failed to pull base image '$base'"
    else
        notice "base image '$base' was not pulled from a registry under that name: using it as it is (rebuild it first to update it)"
    fi
    build_image "$name" "$agent" "$base" "$packages" --no-cache "$@" || die "rebuilding '$name' failed"
}
