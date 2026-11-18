# "ocd prune": remove what ocd left behind: stray containers, orphaned project data
# and unused images.
# Sourced by bin/ocd; bash 3.2 compatible.

# Stray containers: ocd runs containers with --rm, so these are only left behind when
# docker itself got killed or crashed.
prune_containers() {
    local out cid name st ids=() descs=() i
    out=$(run_checked docker ps -a --filter "label=$OCD_LABEL" \
            --filter status=created --filter status=exited --filter status=dead \
            --format '{{.ID}}	{{.Names}}	{{.Status}}') || die "could not list containers"
    # Collected first: the confirmation below reads stdin, which a loop over a here-string would take over.
    while IFS='	' read -r cid name st; do
        [ -n "$cid" ] || continue
        ids+=("$cid")
        descs+=("$name ($st)")
    done <<< "$out"
    if [ "${#ids[@]}" -eq 0 ]; then
        log "no stray ocd containers"
        return 0
    fi
    log "stray ocd containers (not running):"
    for i in "${descs[@]}"; do log "    $i"; done
    ask_yes_no "Remove these containers?" n || return 0
    for cid in "${ids[@]}"; do
        run_cmd docker rm "$cid" || warn "could not remove container $cid"
    done
}

# Orphaned project data (after collect_projects), confirmed one by one: removing it deletes
# the history, and a project on a disk that is not mounted looks just like a deleted one.
prune_project_data() {
    requires_globals DATA_IDS DATA_STATUSES DATA_PATHS
    local i dir found=0
    for ((i = 0; i < ${#DATA_IDS[@]}; i++)); do
        [ "${DATA_STATUSES[i]}" != ok ] || continue
        found=1
        dir=$(project_data_dir "${DATA_IDS[i]}")
        log "project data $dir looks orphaned: ${DATA_STATUSES[i]} (${DATA_PATHS[i]:-no path recorded})"
        if ask_yes_no "Remove it, including the agent history?" n; then
            run_cmd rm -rf "$dir" || die "could not remove $dir"
        fi
    done
    [ "$found" = 1 ] || log "no orphaned project data"
}

# ocd images (by label) that no project with status "ok" uses (after collect_projects), and untagged ones left
# behind by rebuilds. Projects on an unmounted disk make their image look unused too,
# but images can be rebuilt.
# An image built FROM an ocd image inherits its labels, so it is listed too. It is left alone:
# it is the user's own, and ocd could not build it again (see "ocd image rebuild"). It is told
# apart by its inherited ocd.image, which names the image it was built FROM. Untagged images
# have no name to compare, and are removed: either way they are dangling.
prune_images() {
    local out iid ref users targets=() derived=() t
    out=$(run_checked docker image ls --filter "label=$OCD_LABEL" \
            --format '{{.ID}}	{{.Repository}}:{{.Tag}}') || die "could not list images"
    while IFS='	' read -r iid ref; do
        [ -n "$iid" ] || continue
        case "$ref" in
            *'<none>'*) targets+=("$iid") ;;    # untagged: only removable by id
            *)
                users=$(count_users "$ref")
                if [ "$users" -gt 0 ]; then continue; fi
                if image_info "$ref" && is_derived_image "$ref"; then
                    derived+=("$ref (built FROM $(short_ref "$IMG_NAME"))")
                else
                    targets+=("$ref")
                fi ;;
        esac
    done <<< "$out"
    if [ "${#derived[@]}" -gt 0 ]; then
        log "not removed, built FROM an ocd image but not by ocd:"
        for t in "${derived[@]}"; do log "    $t"; done
    fi
    if [ "${#targets[@]}" -eq 0 ]; then
        log "no unused ocd images"
        return 0
    fi
    log "ocd images that no project uses:"
    for t in "${targets[@]}"; do log "    $t"; done
    ask_yes_no "Remove these images?" n || return 0
    for t in "${targets[@]}"; do
        run_cmd docker rmi "$t" || warn "could not remove image $t (still used by a container?)"
    done
}

# ocd prune: containers first, because a stopped container keeps its image in use.
cmd_prune() {
    require_tty
    require_docker
    prune_containers
    collect_projects
    prune_project_data
    prune_images
}
