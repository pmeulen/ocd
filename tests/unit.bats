#!/usr/bin/env bats
# Unit tests: the lib/ functions, sourced directly instead of running bin/ocd.
# Functions that call "die" exit, so they are called through bats' "run".

# shellcheck disable=SC2030,SC2031,SC2329 # bats runs each test on its own, after setup (see "Lint" in DEVELOPMENT.md)
load test_helper

setup() {
    setup_sandbox
    load_libs
    SECRET_FILE=$OCD_HOME/secrets.opencode   # the enable-list the tests below fill
}

# ---- common.bash -----------------------------------------------------------------

@test "with -v a die in a command substitution shows the stack of its caller too" {
    inner() { die "it failed"; }
    # shellcheck disable=SC2034 # x is only there to run inner in a command substitution
    outer() { local x; x=$(inner); }
    OCD_VERBOSE=1
    run outer
    [ "$status" -eq 1 ]
    [[ $output == *"it failed"*"  at inner ("*"  at outer ("* ]] || fail "$output"
}

@test "trim removes leading and trailing whitespace only" {
    [ "$(trim "  a b	")" = "a b" ]
    [ "$(trim "")" = "" ]
    [ "$(trim "   ")" = "" ]
    [ "$(trim "x")" = "x" ]
}

@test "valid_image_name" {
    local ok bad
    for ok in debian debian:stable ghcr.io/a/b:1.0 a/b@sha256:abc my_img.v2; do
        valid_image_name "$ok" || fail "rejected '$ok'"
    done
    # shellcheck disable=SC2016 # 'a$b' is a literal $
    for bad in "" -x --privileged "a b" 'a;b' 'a$b' .a _a; do
        ! valid_image_name "$bad" || fail "accepted '$bad'"
    done
}

@test "requires_globals dies naming the caller and the global that was never set" {
    needs_x() { requires_globals SET_ONE UNSET_ONE; }
    # shellcheck disable=SC2034 # read by requires_globals, by name
    SET_ONE=x
    run needs_x
    [ "$status" -eq 1 ]
    [[ $output == *"internal error: needs_x needs UNSET_ONE"* ]] || fail "$output"
}

@test "requires_globals accepts a global that is set but empty" {
    needs_x() { requires_globals EMPTY_ONE; }
    # shellcheck disable=SC2034 # read by requires_globals, by name
    EMPTY_ONE=
    needs_x
}

@test "requires_globals accepts an empty array, and refuses an unset one" {
    needs_x() { requires_globals EMPTY_ARRAY; }
    # shellcheck disable=SC2034 # read by requires_globals, by name
    EMPTY_ARRAY=()
    needs_x
    unset EMPTY_ARRAY
    run needs_x
    [ "$status" -eq 1 ]
}

@test "docker_run_args without PROJECT_AGENT is an internal error" {
    PROJECT_DIR=$PROJECT PROJECT_CONTAINER=ocd-proj PROJECT_ID=$TEST_ID
    run docker_run_args agent
    [ "$status" -eq 1 ]
    [[ $output == *"internal error: docker_run_args needs PROJECT_AGENT"* ]] || fail "$output"
}

@test "host_timezone takes the name from the localtime symlink when TZ is not set" {
    unset TZ
    ln -s /var/db/timezone/zoneinfo/Europe/Amsterdam "$BATS_TEST_TMPDIR/localtime"
    host_timezone "$BATS_TEST_TMPDIR/localtime"
    [ "$HOST_TZ" = Europe/Amsterdam ] || fail "got '$HOST_TZ'"
}

@test "host_timezone prefers TZ over the localtime symlink" {
    ln -s /var/db/timezone/zoneinfo/Europe/Amsterdam "$BATS_TEST_TMPDIR/localtime"
    TZ=Asia/Tokyo host_timezone "$BATS_TEST_TMPDIR/localtime"
    [ "$HOST_TZ" = Asia/Tokyo ] || fail "got '$HOST_TZ'"
}

@test "host_timezone is empty without TZ and without a zoneinfo symlink" {
    unset TZ
    local lt=$BATS_TEST_TMPDIR/localtime
    host_timezone "$lt"   # missing
    [ -z "$HOST_TZ" ] || fail "missing: got '$HOST_TZ'"
    touch "$lt"
    host_timezone "$lt"   # a regular file
    [ -z "$HOST_TZ" ] || fail "regular file: got '$HOST_TZ'"
    rm "$lt"
    ln -s /somewhere/else "$lt"
    host_timezone "$lt"
    [ -z "$HOST_TZ" ] || fail "no zoneinfo/: got '$HOST_TZ'"
    TZ='' host_timezone "$lt"
    [ -z "$HOST_TZ" ] || fail "empty TZ: got '$HOST_TZ'"
}

@test "valid_container_name" {
    local ok bad
    for ok in abc ocd-proj a_b.c A12 1.x; do
        valid_container_name "$ok" || fail "rejected '$ok'"
    done
    for bad in "" a ab -ab _ab .ab a/bc a:bc "a bc"; do
        ! valid_container_name "$bad" || fail "accepted '$bad'"
    done
}

@test "sanitize_name makes docker-safe lowercase names" {
    [ "$(sanitize_name debian:stable)" = debian-stable ]
    [ "$(sanitize_name Some_Project)" = some-project ]
    [ "$(sanitize_name "--a  b--")" = a-b ]
    [ "$(sanitize_name "___")" = "" ]
}

@test "die prints to stderr and exits 1" {
    run die "boom"
    [ "$status" -eq 1 ]
    [ "$output" = "ocd: boom" ]
}

# shellcheck disable=SC2016 # '$HOME' is a literal $ that quote_cmd must quote
@test "quote_cmd quotes only arguments the shell would interpret" {
    [ "$(quote_cmd docker run -e A=b -v /x:/y:ro img)" = "docker run -e A=b -v /x:/y:ro img" ]
    [ "$(quote_cmd -e COLORTERM= "" "a b" '{{.State}}' '$HOME' '~')" = "-e COLORTERM= '' 'a b' '{{.State}}' '\$HOME' '~'" ]
    [ "$(quote_cmd "it's")" = "'it'\\''s'" ]
}

# shellcheck disable=SC2016 # '$x' is a literal $ that must survive quoting
@test "the quoted command line runs the same arguments" {
    local args=("a b" "" "it's" '$x' '*' 'c"d')
    eval "set -- $(quote_cmd "${args[@]}")"
    [ $# -eq 6 ]
    [ "$1" = "a b" ]
    [ "$2" = "" ]
    [ "$3" = "it's" ]
    [ "$4" = '$x' ]
    [ "$5" = '*' ]
    [ "$6" = 'c"d' ]
}

@test "run_cmd shows the command on stderr, then runs it" {
    run run_cmd printf '%s\n' "a b"
    [ "$status" -eq 0 ]
    [ "${lines[0]}" = "ocd: \$ printf '%s\\n' 'a b'" ]
    [ "${lines[1]}" = "a b" ]
    local out
    out=$(run_cmd printf x 2>/dev/null)
    [ "$out" = x ]
}

@test "run_quiet and run_noerr show the command but hide its output" {
    run run_quiet sh -c 'echo out; echo err >&2; exit 3'
    [ "$status" -eq 3 ]
    [ "$output" = "ocd: \$ sh -c 'echo out; echo err >&2; exit 3'" ]
    run run_noerr sh -c 'echo out; echo err >&2'
    [ "${lines[0]}" = "ocd: \$ sh -c 'echo out; echo err >&2'" ]
    [ "${lines[1]}" = out ]
    [ "${#lines[@]}" -eq 2 ]
}

@test "run_checked passes stdout on and drops stderr when the command succeeds" {
    local out
    out=$(run_checked sh -c 'echo out; echo noise >&2' 2>/dev/null)
    [ "$out" = out ]
    run run_checked sh -c 'echo noise >&2'
    [ "$status" -eq 0 ]
    [ "$output" = "ocd: \$ sh -c 'echo noise >&2'" ]
}

@test "run_checked reports the stderr and exit status of a failure, and returns the status" {
    run run_checked sh -c 'echo out; echo "first line" >&2; echo >&2; echo second >&2; exit 3'
    [ "$status" -eq 3 ]
    [ "${lines[1]}" = out ]
    [ "${lines[2]}" = "ocd: sh failed (exit status 3):" ]
    [ "${lines[3]}" = "ocd:   first line" ]
    [ "${lines[4]}" = "ocd:   second" ]
    [ "${#lines[@]}" -eq 5 ]
    run run_checked sh -c 'exit 2'
    [ "${lines[1]}" = "ocd: sh failed (exit status 2)" ]
}

@test "run_checked reports in the warning color" {
    use_color() { return 0; }
    local esc=$'\033'
    [ "$(run_checked sh -c 'echo err >&2; exit 1' 2>&1 | sed -n 2p)" = "${esc}[2mocd: ${esc}[0m${esc}[33msh failed (exit status 1):${esc}[0m" ]
}

@test "with OCD_VERBOSE, run_quiet and run_noerr report failures as handled, and keep stdout as before" {
    OCD_VERBOSE=1
    run run_quiet sh -c 'echo out; echo err >&2; exit 3'
    [ "$status" -eq 3 ]
    [ "${lines[1]}" = "ocd: sh failed (exit status 3) (handled by ocd):" ]
    [ "${lines[2]}" = "ocd:   err" ]
    [ "${#lines[@]}" -eq 3 ]
    local out
    out=$(run_noerr sh -c 'echo out; echo err >&2; exit 1' 2>/dev/null) || true
    [ "$out" = out ]
    run run_noerr sh -c 'echo out; echo err >&2'
    [ "$status" -eq 0 ]
    [ "${#lines[@]}" -eq 2 ]
    OCD_VERBOSE=0
    run run_quiet sh -c 'echo err >&2; exit 3'
    [ "${#lines[@]}" -eq 1 ]
}

@test "run_expect handles only the expected exit status, and returns the command's status" {
    run run_expect 44 sh -c 'echo out; echo missing >&2; exit 44'
    [ "$status" -eq 44 ]
    [ "${lines[1]}" = out ]
    [ "${#lines[@]}" -eq 2 ]
    run run_expect 44 sh -c 'echo locked >&2; exit 36'
    [ "$status" -eq 36 ]
    [ "${lines[1]}" = "ocd: sh failed (exit status 36):" ]
    [ "${lines[2]}" = "ocd:   locked" ]
    # shellcheck disable=SC2034 # read by is_verbose
    OCD_VERBOSE=1
    run run_expect 44 sh -c 'echo missing >&2; exit 44'
    [ "${lines[1]}" = "ocd: sh failed (exit status 44) (handled by ocd):" ]
}

@test "ask takes the default on empty input and insists on a value" {
    ask "Name" dflt <<< ""
    [ "$REPLY" = dflt ]
    ask "Name" "" < <(printf '\nvalue\n') 2>/dev/null
    [ "$REPLY" = value ]
    run ask "Name" "" < /dev/null
    [ "$status" -eq 1 ]
}

@test "ask_yes_no" {
    ask_yes_no "Q?" y <<< ""
    ! ask_yes_no "Q?" n <<< "" || fail "empty answer to a default n was yes"
    ask_yes_no "Q?" n <<< "YES"
    ! ask_yes_no "Q?" y <<< "No" || fail "'No' was yes"
    ask_yes_no "Q?" n < <(printf 'maybe\ny\n') 2>/dev/null
}

@test "new_project_id prints 32 random hex characters" {
    local a b
    a=$(new_project_id)
    b=$(new_project_id)
    valid_project_id "$a"
    valid_project_id "$b"
    [ "$a" != "$b" ]
}

@test "valid_project_id accepts only 32 lowercase hex characters" {
    valid_project_id "$TEST_ID"
    ! valid_project_id "" || fail "accepted a bad id"
    ! valid_project_id "${TEST_ID}0" || fail "accepted a bad id"
    ! valid_project_id "0123456789ABCDEF0123456789ABCDEF" || fail "accepted a bad id"
    ! valid_project_id "../0123456789abcdef0123456789ab" || fail "accepted a bad id"
}

@test "normalize_image_ref adds :latest only when there is no tag or digest" {
    [ "$(normalize_image_ref ocd-img)" = ocd-img:latest ]
    [ "$(normalize_image_ref ocd-img:1)" = ocd-img:1 ]
    [ "$(normalize_image_ref localhost:5000/ocd-img)" = localhost:5000/ocd-img:latest ]
    [ "$(normalize_image_ref ocd-img@sha256:abc)" = ocd-img@sha256:abc ]
}

@test "normalize_image_ref leaves out Docker Hub's host and library/, as docker image ls does" {
    local ref
    for ref in debian docker.io/debian docker.io/library/debian index.docker.io/library/debian library/debian \
               debian:latest docker.io/library/debian:latest; do
        [ "$(normalize_image_ref "$ref")" = debian:latest ] || fail "$ref: $(normalize_image_ref "$ref")"
    done
    [ "$(normalize_image_ref docker.io/user/img:1)" = user/img:1 ]
    [ "$(normalize_image_ref ghcr.io/user/img)" = ghcr.io/user/img:latest ]
    [ "$(normalize_image_ref docker.io/library/debian@sha256:abc)" = debian@sha256:abc ]
    [ "$(normalize_image_ref library/a/b)" = library/a/b:latest ]
}

# ---- agents.bash -----------------------------------------------------------------

@test "every agent has a Dockerfile and defines every agent function" {
    local a fn
    for a in $OCD_AGENTS; do
        [ -f "$OCD_ROOT/$a/Dockerfile" ] || fail "no $a/Dockerfile"
        for fn in seed_config data_subdirs seed_data run_args setup_notes; do
            declare -F "${a}_$fn" >/dev/null || fail "agent $a has no ${a}_$fn"
        done
    done
}

@test "agent_call refuses an unknown agent" {
    run agent_call data_subdirs 'x; rm'
    assert_failure
    assert_output_contains "internal error: unknown agent 'x; rm'"
}

@test "all_data_subdirs has the subdirs of every agent" {
    [ "$(all_data_subdirs)" = "data state cache claude codex" ]
}

# ---- project.bash ----------------------------------------------------------------

@test "image_name_for_base uses only the repository name" {
    [ "$(image_name_for_base debian:stable)" = ocd-opencode-debian-stable ]
    [ "$(image_name_for_base ghcr.io/openconext/openconext-basecontainers/php85-apache2-node24)" = ocd-opencode-php85-apache2-node24 ]
    [ "$(image_name_for_base alpine@sha256:abc)" = ocd-opencode-alpine ]
    [ "$(image_name_for_base ___)" = ocd-opencode-base ]
}

@test "container_name_for_project uses the directory name" {
    [ "$(container_name_for_project /x/Some_Project)" = ocd-opencode-some-project ]
    [ "$(container_name_for_project /x/___)" = ocd-opencode-project ]
}

@test "read_settings sets the SETTINGS_ variables and leaves the current project alone" {
    write_settings
    make_project_data
    PROJECT_ID=other PROJECT_IMAGE=other PROJECT_CONTAINER=other
    read_settings .ocd id
    [ "$SETTINGS_ID" = "$TEST_ID" ]
    [ -z "$SETTINGS_IMAGE$SETTINGS_CONTAINER$SETTINGS_ERROR" ]
    read_settings "$OCD_HOME/projects/$TEST_ID/settings" image container
    [ "$SETTINGS_IMAGE" = ocd-img ]
    [ "$SETTINGS_CONTAINER" = ocd-proj ]
    [ -z "$SETTINGS_ID$SETTINGS_ERROR" ]
    [ "$PROJECT_ID$PROJECT_IMAGE$PROJECT_CONTAINER" = otherotherother ]
}

@test "read_settings accepts only the keys it is given, and requires each" {
    printf 'image=ocd-img\n' > settings
    ! read_settings settings image container || fail "accepted a missing container"
    [ "$SETTINGS_ERROR" = "settings: missing 'container'" ] || fail "$SETTINGS_ERROR"
    write_settings "id=$TEST_ID
image=ocd-img"
    ! read_settings .ocd id || fail "accepted image in .ocd"
    [ "$SETTINGS_ERROR" = ".ocd: unknown setting 'image' (allowed: id)" ] || fail "$SETTINGS_ERROR"
    printf 'id=%s\nimage=ocd-img\ncontainer=c1\n' "$TEST_ID" > settings
    ! read_settings settings image container || fail "accepted id in settings"
    [ "$SETTINGS_ERROR" = "settings: unknown setting 'id' (allowed: image, container)" ] || fail "$SETTINGS_ERROR"
}

@test "read_settings returns 1 with the reason, and no values, instead of dying" {
    write_settings "id=nope"
    run read_settings .ocd id     # run: a die would end the test's shell too
    [ "$status" -eq 1 ] && [ -z "$output" ] || fail "status $status: $output"
    ! read_settings .ocd id || fail "accepted id=nope"
    [ "$SETTINGS_ERROR" = ".ocd: invalid id 'nope' (expected 32 hex characters)" ] || fail "$SETTINGS_ERROR"
    [ -z "$SETTINGS_ID$SETTINGS_IMAGE$SETTINGS_CONTAINER" ]
    ln -s .ocd link.ocd
    ! read_settings link.ocd id || fail "read through a symlink"
    [ "$SETTINGS_ERROR" = "link.ocd is a symlink; refusing to read it" ] || fail "$SETTINGS_ERROR"
    ! read_settings "$PROJECT/none/.ocd" id || fail "read a missing file"
    [ "$SETTINGS_ERROR" = "no .ocd file in $PROJECT/none" ] || fail "$SETTINGS_ERROR"
    rm .ocd
    ! read_settings .ocd id || fail "read a removed file"
    [ "$SETTINGS_ERROR" = "no .ocd file in ." ] || fail "$SETTINGS_ERROR"
}

@test "load_project dies with the reason and the hint to run setup" {
    write_settings
    make_project_data
    set_project_settings "image=ocd-img"
    locate_project
    run load_project
    [ "$status" -eq 1 ]
    [[ $output == *"$OCD_HOME/projects/$TEST_ID/settings: missing 'container'; run: ocd setup"* ]] || fail "$output"
    rm -r "$OCD_HOME/projects/$TEST_ID"
    run load_project
    [ "$status" -eq 1 ]
    [[ $output == *"no settings file in $OCD_HOME/projects/$TEST_ID; run: ocd setup"* ]] || fail "$output"
}

@test "try_load_project reads the id from .ocd and the settings from the project data" {
    write_settings
    make_project_data
    set_project_settings $'image=my-img\ncontainer=my-ctr'
    locate_project
    try_load_project
    [ "$PROJECT_ID" = "$TEST_ID" ]
    [ "$PROJECT_IMAGE" = my-img ]
    [ "$PROJECT_CONTAINER" = my-ctr ]
}

@test "write_project_id and write_data_settings write files read_settings accepts" {
    write_project_id out.ocd "$PROJECT" "$TEST_ID"
    read_settings out.ocd id
    [ "$SETTINGS_ID" = "$TEST_ID" ]
    write_data_settings settings my-img my-ctr
    read_settings settings image container
    [ "$SETTINGS_IMAGE" = my-img ]
    [ "$SETTINGS_CONTAINER" = my-ctr ]
    ! grep -q '^agent=\|^base=' settings || fail "$(cat settings)"
}

@test "write_settings_file replaces a symlink instead of writing through it" {
    echo keep > target
    ln -s target out.ocd
    write_project_id out.ocd "$PROJECT" "$TEST_ID"
    [ "$(cat target)" = keep ]
    [ ! -L out.ocd ]
    [ -f out.ocd ]
    # mv onto a symlink to a directory would move the file into that directory
    mkdir dir
    rm out.ocd
    ln -s dir out.ocd
    write_project_id out.ocd "$PROJECT" "$TEST_ID"
    [ -z "$(ls -A dir)" ]
    [ ! -L out.ocd ]
    [ -f out.ocd ]
    # no temp files left behind
    local files=(out.ocd*)
    [ "${#files[@]}" -eq 1 ] || fail "${files[*]}"
}

@test "write_settings_file refuses a directory" {
    mkdir out.ocd
    run write_project_id out.ocd "$PROJECT" "$TEST_ID"
    [ "$status" -eq 1 ]
    [[ $output == *"out.ocd is a directory"* ]] || fail "$output"
    [ -z "$(ls -A out.ocd)" ]
}

@test "write_settings_file gives the file the umask's mode, not mktemp's 0600" {
    umask 022
    write_project_id out.ocd "$PROJECT" "$TEST_ID"
    [ "$(stat -c %a out.ocd 2>/dev/null || stat -f %Lp out.ocd)" = 644 ]
    umask 027
    write_project_id out.ocd "$PROJECT" "$TEST_ID"
    [ "$(stat -c %a out.ocd 2>/dev/null || stat -f %Lp out.ocd)" = 640 ]
}

@test "epoch_day counts the days since 1970-01-01, also around leap days" {
    [ "$(epoch_day 1970-01-01)" = 0 ]
    [ "$(epoch_day 1970-01-02)" = 1 ]
    [ "$(epoch_day 2000-02-28)" = 11015 ]
    [ "$(epoch_day 2000-02-29)" = 11016 ]
    [ "$(epoch_day 2000-03-01)" = 11017 ]
    [ "$(epoch_day 2100-03-01)" = 47541 ]   # 2100 is not a leap year: no 2100-02-29
    [ "$(epoch_day 2026-08-09)" = 20674 ]   # leading zeros are decimal, not octal
    [ "$(epoch_day 2026-11-20T10:11:12.123456789Z)" = 20777 ]
}

@test "epoch_day fails on anything that doesn't start with a date" {
    run epoch_day ''
    [ "$status" -eq 1 ]
    run epoch_day '<no value>'
    [ "$status" -eq 1 ]
    run epoch_day 26-11-20
    [ "$status" -eq 1 ]
}

# ---- image.bash ------------------------------------------------------------------

@test "parse_image_info reads the fields in order; missing labels are empty" {
    parse_image_info 'true|claude|debian:stable|debian@sha256:abc|2026-11-20T10:11:12Z|shellcheck jq|ocd-x:latest'
    [ "$IMG_MANAGED" = true ]
    [ "$IMG_AGENT" = claude ]
    [ "$IMG_BASE" = debian:stable ]
    [ "$IMG_BASE_DIGEST" = debian@sha256:abc ]
    [ "$IMG_CREATED" = 2026-11-20T10:11:12Z ]
    [ "$IMG_PACKAGES" = "shellcheck jq" ]
    [ "$IMG_NAME" = ocd-x:latest ]
    [ "$IMG_STATE" = ok ]
    parse_image_info '<no value>||<no value>||2026-11-20T10:11:12Z|<no value>|<no value>'
    [ -z "$IMG_MANAGED" ]
    [ -z "$IMG_AGENT" ]
    [ -z "$IMG_BASE" ]
    [ -z "$IMG_PACKAGES" ]
    [ -z "$IMG_NAME" ]
    [ "$IMG_CREATED" = 2026-11-20T10:11:12Z ]
    [ "$IMG_STATE" = not-ocd ]
    parse_image_info 'true|claude|x||||'      # no ocd.image
    [ "$IMG_STATE" = not-ocd ]
    parse_image_info 'true|nosuchagent|x||||ocd-x:latest'
    [ "$IMG_STATE" = unknown-agent ]
}

@test "valid_packages accepts package names with versions and repositories, nothing else" {
    valid_packages ''
    valid_packages 'shellcheck'
    valid_packages '  shellcheck  jq=1.7-1 libstdc++ py3-foo@edge perl:any 1:2.3~rc1 '
    local bad
    # shellcheck disable=SC2016 # 'jq $(id)' is literal shell code that must be rejected
    for bad in 'jq;id' 'jq $(id)' -y 'a|b' "a'b"; do
        ! valid_packages "$bad" || fail "accepted '$bad'"
    done
    cd "$BATS_TEST_TMPDIR" && touch libfoo
    ! valid_packages 'lib*' || fail "accepted 'lib*'"
    [ "$(normalize_packages '  shellcheck   jq ')" = "shellcheck jq" ]
    [ -z "$(normalize_packages '  ')" ]
}

@test "image_repo drops the tag and digest, not a registry port" {
    [ "$(image_repo debian:stable)" = debian ]
    [ "$(image_repo debian)" = debian ]
    [ "$(image_repo localhost:5000/x/y:1)" = localhost:5000/x/y ]
    [ "$(image_repo localhost:5000/x/y)" = localhost:5000/x/y ]
    [ "$(image_repo ghcr.io/o/b@sha256:abc)" = ghcr.io/o/b ]
}

@test "short_ref, short_digest, short_date and short_time format docker's values" {
    [ "$(short_ref ocd-x:latest)" = ocd-x ]
    [ "$(short_ref ocd-x:1)" = ocd-x:1 ]
    [ "$(short_ref r/x@sha256:abc)" = r/x@sha256:abc ]
    [ "$(short_digest debian@sha256:0123456789abcdef0123)" = sha256:0123456789ab ]
    [ "$(short_digest sha256:0123456789abcdef0123)" = sha256:0123456789ab ]
    [ "$(short_date 2026-11-20T10:11:12.5Z)" = 2026-11-20 ]
    [ "$(short_time 2026-11-20T10:11:12.5Z)" = "2026-11-20 10:11" ]
    [ -z "$(short_time '')" ]
}

@test "registry_repo writes out the repository as docker reports it" {
    [ "$(registry_repo debian:stable)" = docker.io/library/debian ]
    [ "$(registry_repo debian)" = docker.io/library/debian ]
    [ "$(registry_repo debian@sha256:abc)" = docker.io/library/debian ]
    [ "$(registry_repo me/x:1)" = docker.io/me/x ]
    [ "$(registry_repo docker.io/debian)" = docker.io/library/debian ]
    [ "$(registry_repo docker.io/me/x)" = docker.io/me/x ]
    [ "$(registry_repo ghcr.io/a/b:1)" = ghcr.io/a/b ]
    [ "$(registry_repo localhost:5000/x:2)" = localhost:5000/x ]
    [ "$(registry_repo localhost/x)" = localhost/x ]
}

@test "base_version prefers the repo digest of the base's own repository, else its id" {
    docker() { printf 'sha256:id|other@sha256:o debian@sha256:d \n'; }
    base_version debian:stable 2>/dev/null
    [ "$BASE_DIGEST" = debian@sha256:d ]
    docker() { printf 'sha256:id|other@sha256:o \n'; }
    base_version debian:stable 2>/dev/null
    [ "$BASE_DIGEST" = other@sha256:o ]
    docker() { printf 'sha256:id|\n'; }
    base_version my-local-base 2>/dev/null
    [ "$BASE_DIGEST" = sha256:id ]
    unset -f docker
}

@test "count_users counts the projects of an image, with or without :latest" {
    DATA_IDS=(a b c d) DATA_STATUSES=(ok ok ok missing) DATA_IMAGES=(ocd-x:latest ocd-y ocd-x ocd-x)
    [ "$(count_users ocd-x)" = 2 ]
    [ "$(count_users ocd-y:latest)" = 1 ]
    [ "$(count_users ocd-z)" = 0 ]
    # shellcheck disable=SC2034 # read by count_users
    DATA_IDS=() DATA_STATUSES=() DATA_IMAGES=()
    [ "$(count_users ocd-x)" = 0 ]
}

@test "locate_project sets PROJECT_DIR and PROJECT_FILE to the current directory" {
    git init -q "$PROJECT"
    mkdir "$PROJECT/sub"
    cd "$PROJECT/sub"
    locate_project
    [ "$PROJECT_DIR" = "$PROJECT/sub" ]
    [ "$PROJECT_FILE" = "$PROJECT/sub/.ocd" ]
}

# ---- secrets.bash ----------------------------------------------------------------

@test "secret_def maps known names of an agent and fails for unknown ones" {
    secret_def opencode OPENCODE_API_KEY
    [ "$DEF_KEY" = opencode-api-key ]
    ! secret_def opencode PATH || fail "accepted PATH"
    ! secret_def opencode "" || fail "accepted an empty name"
    ! secret_def opencode CLAUDE_CODE_OAUTH_TOKEN || fail "accepted a claude secret for opencode"
    secret_def claude CLAUDE_CODE_OAUTH_TOKEN
    [ "$DEF_KEY" = claude-code-oauth-token ]
    secret_def claude ANTHROPIC_API_KEY
    [ "$DEF_KEY" = anthropic-api-key ]
    ! secret_def claude OPENCODE_API_KEY || fail "accepted an opencode secret for claude"
}

@test "every secret has a unique name and keychain key" {
    local def names=() keys=() agents a
    for def in "${OCD_SECRET_DEFS[@]}"; do
        names+=("${def%%:*}")
        def=${def#*:}
        keys+=("${def%%:*}")
        def=${def#*:}
        agents=${def%%:*}
        # every agent named in a definition exists
        for a in ${agents//,/ }; do valid_agent "$a" || fail "unknown agent '$a' in OCD_SECRET_DEFS"; done
    done
    [ "$(printf '%s\n' "${names[@]}" | sort | uniq -d)" = "" ]
    [ "$(printf '%s\n' "${keys[@]}" | sort | uniq -d)" = "" ]
}

@test "enabled_secrets lists names without comments and blank lines" {
    printf '# keys\n  A_KEY  # x\n\nB_KEY\nC_KEY' > "$SECRET_FILE"
    [ "$(enabled_secrets opencode)" = "$(printf 'A_KEY\nB_KEY\nC_KEY')" ]
}

@test "enabled_secrets is empty without an enable-list" {
    [ "$(enabled_secrets opencode)" = "" ]
    ! secret_enabled opencode A_KEY || fail "enabled without an enable-list"
}

@test "enable_secret and disable_secret" {
    printf '# keys\nA_KEY # a\n' > "$SECRET_FILE"
    enable_secret opencode B_KEY
    secret_enabled opencode A_KEY
    secret_enabled opencode B_KEY
    disable_secret opencode A_KEY
    ! secret_enabled opencode A_KEY || fail "still enabled after disable"
    [ "$(cat "$SECRET_FILE")" = "$(printf '# keys\nB_KEY')" ]
}

@test "secret_enabled matches whole names only" {
    printf 'OPENAI_API_KEY\n' > "$SECRET_FILE"
    ! secret_enabled opencode OPENAI || fail "matched a prefix"
    ! secret_enabled opencode AZURE_OPENAI_API_KEY || fail "matched a longer name"
}

@test "load_secrets exports values and fills SECRET_ARGS with names only" {
    mock_keychain opencode-api-key "v a l"
    enable_secrets OPENCODE_API_KEY UNKNOWN_KEY
    load_secrets opencode 2>/dev/null
    [ "${SECRET_ARGS[*]}" = "-e OPENCODE_API_KEY" ]
    [ "$OPENCODE_API_KEY" = "v a l" ]
}

@test "secret_add lets security prompt for the value, so it is not in argv" {
    is_tty() { true; }
    run secret_add OPENAI_API_KEY openai-api-key <<< $'v3ry-s3cret\nv3ry-s3cret'
    [ "$status" -eq 0 ] || fail "$output"
    [[ $output == *"ocd: \$ security add-generic-password -s ocd -a openai-api-key -l 'ocd OPENAI_API_KEY' -U -w"$'\n'* ]] || fail "$output"
    [[ $output != *s3cret* ]] || fail "value shown: $output"
    ! grep -q s3cret "$MOCK_DIR/calls" || fail "value in argv: $(cat "$MOCK_DIR/calls")"
    grep -q "v3ry-s3cret" "$MOCK_DIR/keychain"
    secret_enabled opencode OPENAI_API_KEY
}

@test "secret_add fails, and enables nothing, when security rejects the value" {
    is_tty() { true; }
    run secret_add OPENAI_API_KEY openai-api-key <<< $'one\ntwo'
    [ "$status" -ne 0 ]
    [[ $output == *"passwords don't match"* ]] || fail "$output"
    [[ $output == *"storing keychain item ocd/openai-api-key failed"* ]] || fail "$output"
    ! grep -q openai-api-key "$MOCK_DIR/keychain" || fail "stored: $(cat "$MOCK_DIR/keychain")"
    ! secret_enabled opencode OPENAI_API_KEY || fail "enabled"
}

@test "secret_add removes an empty value and enables nothing" {
    is_tty() { true; }
    run secret_add OPENAI_API_KEY openai-api-key <<< $'\n'
    [ "$status" -ne 0 ]
    [[ $output == *"empty value; keychain item ocd/openai-api-key removed"* ]] || fail "$output"
    ! grep -q openai-api-key "$MOCK_DIR/keychain" || fail "stored: $(cat "$MOCK_DIR/keychain")"
    ! secret_enabled opencode OPENAI_API_KEY || fail "enabled"
}

# ---- cmd_run.bash, container.bash ------------------------------------------------

@test "docker_run_args adds --entrypoint bash only for shell" {
    PROJECT_DIR=$PROJECT PROJECT_CONTAINER=ocd-proj PROJECT_ID=$TEST_ID PROJECT_AGENT=opencode GITDIRS_PATHS=()
    docker_run_args agent
    CALL=("${RUN_ARGS[@]}")
    refute_arg --entrypoint
    docker_run_args shell
    CALL=("${RUN_ARGS[@]}")
    [ "${CALL[${#CALL[@]}-2]}" = --entrypoint ]
    [ "${CALL[${#CALL[@]}-1]}" = bash ]
}

@test "docker_run_args runs as the ocd user without a way to more privileges, in both modes" {
    # shellcheck disable=SC2034 # read by docker_run_args
    PROJECT_DIR=$PROJECT PROJECT_CONTAINER=ocd-proj PROJECT_ID=$TEST_ID PROJECT_AGENT=opencode GITDIRS_PATHS=()
    local mode
    for mode in agent shell; do
        docker_run_args "$mode"
        CALL=("${RUN_ARGS[@]}")
        assert_args --user ocd
        assert_args --security-opt no-new-privileges
        assert_args --cap-drop ALL
        assert_args --pids-limit 4096
    done
}

@test "cmd_run on a tty offers to stop a running container" {
    ready_project
    mock_running ocd-proj
    is_tty() { true; }
    run cmd_run <<< "y"
    [ "$status" -eq 0 ] || fail "$output"
    assert_called docker stop -t 3 ocd-proj
    assert_called docker run
}

@test "cmd_run on a tty leaves the running container alone when answered no" {
    ready_project
    mock_running ocd-proj
    is_tty() { true; }
    run cmd_run <<< ""
    [ "$status" -eq 1 ]
    refute_called docker stop -t 3 ocd-proj
    refute_called docker run
}

@test "container_owner tells none, ours and foreign, and whether it runs" {
    PROJECT_ID=$TEST_ID
    container_owner ocd-proj "$PROJECT_ID"
    [ "$CONTAINER_OWNER" = none ]
    [ -z "$CONTAINER_RUNNING" ]
    mock_running ocd-proj
    container_owner ocd-proj "$PROJECT_ID"
    [ "$CONTAINER_OWNER" = ours ]
    [ "$CONTAINER_RUNNING" = true ]
    mock_exited kept
    container_owner kept "$PROJECT_ID"
    [ "$CONTAINER_OWNER" = ours ]
    [ -z "$CONTAINER_RUNNING" ]
    mock_running other fedcba9876543210fedcba9876543210
    container_owner other "$PROJECT_ID"
    [ "$CONTAINER_OWNER" = foreign ]
    [ "$CONTAINER_RUNNING" = true ]
    mock_running unlabelled "" ""
    container_owner unlabelled "$PROJECT_ID"
    [ "$CONTAINER_OWNER" = foreign ]
    mock_running unmanaged "$TEST_ID" ""    # ocd.project copied, but not started by ocd
    container_owner unmanaged "$PROJECT_ID"
    [ "$CONTAINER_OWNER" = foreign ]
    mock_exited unlabelled-stopped ""
    container_owner unlabelled-stopped "$PROJECT_ID"
    [ "$CONTAINER_OWNER" = foreign ]
    [ -z "$CONTAINER_RUNNING" ]
}

@test "container_owner without a project id finds nothing ours" {
    PROJECT_ID=
    mock_running ocd-proj ""
    container_owner ocd-proj "$PROJECT_ID"
    [ "$CONTAINER_OWNER" = foreign ]
}

# ---- cli.bash --------------------------------------------------------------------

@test "split_at_ddash splits at the first -- only" {
    split_at_ddash a b -- c -- d
    [ "${OCD_ARGS[*]}" = "a b" ]
    [ "${OCD_PASSTHROUGH[*]}" = "c -- d" ]
}

@test "split_at_ddash keeps empty arguments and handles no --" {
    split_at_ddash "" x
    [ "${#OCD_ARGS[@]}" -eq 2 ]
    [ "${#OCD_PASSTHROUGH[@]}" -eq 0 ]
    split_at_ddash -- "" ""
    [ "${#OCD_ARGS[@]}" -eq 0 ]
    [ "${#OCD_PASSTHROUGH[@]}" -eq 2 ]
}

@test "the ocd: prefix is dim; log text is not colored, warn and die text is" {
    use_color() { return 0; }
    local esc=$'\033' p=$'\033[2mocd: \033[0m'
    [ "$(log hello 2>&1)" = "${p}hello" ]
    [ "$(warn careful 2>&1)" = "${p}${esc}[33mwarning: careful${esc}[0m" ]
    [ "$( (die broken) 2>&1)" = "${p}${esc}[31mbroken${esc}[0m" ]
}

@test "logged commands are dimmed" {
    use_color() { return 0; }
    local esc=$'\033' p=$'\033[2mocd: \033[0m'
    [ "$(show_cmd docker ps 2>&1)" = "${p}${esc}[2m\$ docker ps${esc}[0m" ]
}

@test "prompts have the dim prefix and uncolored text" {
    use_color() { return 0; }
    local p=$'\033[2mocd: \033[0m'
    [ "$(ask "Name" "x" <<< "" 2>&1 >/dev/null)" = "${p}Name [x]: " ]
}

@test "no escape codes when NO_COLOR is set" {
    # shellcheck disable=SC2034 # read by use_color
    NO_COLOR=1
    [ "$(log hello 2>&1)" = "ocd: hello" ]
}
