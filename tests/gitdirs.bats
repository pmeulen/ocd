#!/usr/bin/env bats
# Tests the .git repositories in the project (lib/gitdirs.bash): mounted read-only by ocd run and
# ocd shell, refused when they can't be, and the ones new since the last start, also in ocd status.

load test_helper

# The list of the last start, in the project's data directory.
git_list() { printf '%s' "$OCD_HOME/projects/$TEST_ID/git-repos"; }

# Only the status lines ocd prints to stdout (the messages and shown commands go to stderr).
status_stdout() {
    run --separate-stderr /usr/bin/env PATH="$SANDBOX_BIN" "$OCD_SCRIPT" "$@" </dev/null
}

# ro_mount <rel>: the -v option that mounts <rel> in the project read-only.
ro_mount() { printf '%s' "$PROJECT/$1:$PROJECT/$1:ro"; }

# ---- mounting ------------------------------------------------------------------------------

@test "the project's .git is mounted read-only, right after the project" {
    ready_project
    mkdir "$PROJECT/.git"
    run_ocd run
    assert_success
    last_call docker run
    assert_args -v "$PROJECT:$PROJECT" -w "$PROJECT" -v "$(ro_mount .git)"
}

@test "nested repositories, .git files, node_modules and .GIT are all mounted read-only" {
    ready_project
    mkdir -p "$PROJECT/.git/modules/sub" "$PROJECT/.git/inner/.git" "$PROJECT/sub" "$PROJECT/vendor/lib/.git" \
        "$PROJECT/node_modules/dep/.git" "$PROJECT/tools/.GIT"
    printf 'gitdir: ../.git/modules/sub\n' > "$PROJECT/sub/.git"
    run_ocd run
    assert_success
    last_call docker run
    local rel
    for rel in .git sub/.git vendor/lib/.git node_modules/dep/.git tools/.GIT; do
        assert_args -v "$(ro_mount "$rel")"
    done
    # Nothing inside a .git is searched.
    refute_arg "$(ro_mount .git/inner/.git)"
}

@test "a .git file pointing outside the project, or to nothing, is mounted read-only" {
    ready_project
    mkdir -p "$HOME/main/.git/worktrees/wt" "$PROJECT/wt" "$PROJECT/stale"
    printf 'gitdir: %s\n' "$HOME/main/.git/worktrees/wt" > "$PROJECT/wt/.git"
    printf 'gitdir: ../gone' > "$PROJECT/stale/.git"
    run_ocd run
    assert_success
    last_call docker run
    assert_args -v "$(ro_mount wt/.git)"
    assert_args -v "$(ro_mount stale/.git)"
}

@test "a .git file that is not a gitdir line is mounted read-only (git refuses it)" {
    ready_project
    mkdir -p "$PROJECT/x"
    printf 'something else\n' > "$PROJECT/x/.git"
    run_ocd run
    assert_success
    last_call docker run
    assert_args -v "$(ro_mount x/.git)"
}

@test "without a .git there are no extra mounts and no message" {
    ready_project
    run_ocd run
    assert_success
    refute_output_contains "git repositories"
    last_call docker run
    local a
    for a in "${CALL[@]}"; do
        [[ $a != *.git* ]] || fail "unexpected arg: $a"
    done
}

# ---- refused -------------------------------------------------------------------------------

@test "a symlinked .git is refused, and nothing runs" {
    ready_project
    mkdir -p "$HOME/.ssh" "$PROJECT/x"
    ln -s "$HOME/.ssh" "$PROJECT/x/.git"
    run_ocd run
    assert_failure
    assert_output_contains "'x/.git' is a symlink"
    assert_output_contains "ocd only starts a container when it can mount every .git in the project read-only"
    refute_called docker run
    [ ! -e "$(git_list)" ] || fail "the list was written"
}

@test "a .git file pointing elsewhere in the project is refused" {
    ready_project
    mkdir -p "$PROJECT/data" "$PROJECT/x"
    printf 'gitdir: ../data\n' > "$PROJECT/x/.git"
    run_ocd run
    assert_failure
    assert_output_contains "the .git file 'x/.git' points to 'data'"
    refute_called docker run
}

@test "a .git file pointing into the project through an absolute path is refused" {
    ready_project
    mkdir -p "$PROJECT/data" "$PROJECT/x"
    printf 'gitdir: %s/data  \n' "$PROJECT" > "$PROJECT/x/.git"
    run_ocd run
    assert_failure
    assert_output_contains "the .git file 'x/.git' points to 'data'"
    refute_called docker run
}

@test "a .git file of more than one line is refused: git would read another path" {
    ready_project
    mkdir -p "$PROJECT/x" "$PROJECT/x/a"$'\n'"b"
    printf 'gitdir: a\nb\n' > "$PROJECT/x/.git"
    run_ocd run
    assert_failure
    assert_output_contains "the .git file 'x/.git' is not a single 'gitdir: <path>' line"
    refute_called docker run
}

@test "a .git file with a NUL byte is refused" {
    ready_project
    mkdir -p "$PROJECT/x"
    printf 'gitdir: ../.git\000x\n' > "$PROJECT/x/.git"
    run_ocd run
    assert_failure
    assert_output_contains "the .git file 'x/.git' is not a single 'gitdir: <path>' line"
}

@test "a .git path with ':' or ',' is refused" {
    local name
    ready_project
    for name in 'a:b' 'a,b'; do
        mkdir -p "$PROJECT/$name/.git"
        run_ocd run
        assert_failure
        assert_output_contains "the git repository '$name/.git' has ':' or ','"
        refute_called docker run
        rm -rf "${PROJECT:?}/$name"
    done
}

@test "a .git path with a control character is refused, and shown without it" {
    local name
    ready_project
    for name in $'a\nb' $'a\033b'; do
        mkdir -p "$PROJECT/$name/.git"
        run_ocd run
        assert_failure
        assert_output_contains "the git repository 'a?b/.git' has a control character in its path"
        refute_output_contains "$name"
        refute_called docker run
        rm -rf "${PROJECT:?}/$name"
    done
}

@test "a refused .git doesn't stop the running container" {
    ready_project
    mock_running ocd-proj
    mkdir -p "$PROJECT/x"
    ln -s "$HOME" "$PROJECT/x/.git"
    run_ocd_tty 'y\n' run
    assert_failure
    assert_output_contains "'x/.git' is a symlink"
    refute_called docker stop
    refute_called docker run
}

@test "ocd shell into the running container doesn't look at the repositories" {
    ready_project
    mock_running ocd-proj
    mkdir -p "$PROJECT/x"
    # Would be refused by a new container.
    ln -s "$HOME" "$PROJECT/x/.git"
    run_ocd shell
    assert_success
    assert_called docker exec
    [ ! -e "$(git_list)" ] || fail "the list was written"
}

# ---- the list, new repositories --------------------------------------------------------------

@test "the repositories are listed, relative to the project; the first start marks nothing new" {
    ready_project
    mkdir -p "$PROJECT/.git" "$PROJECT/vendor/lib/.git"
    run_ocd run
    assert_success
    drop_shown_cmds
    local out
    out=$(printf '%s\n' "${lines[@]}")
    [[ $out == *"ocd: git repositories, mounted read-only (the agent can't change their history, config or hooks):
ocd:     .git
ocd:     vendor/lib/.git"* ]] || fail "got: $out"
    refute_output_contains "new since the last session"
    [ "$(cat "$(git_list)")" = ".git
vendor/lib/.git" ] || fail "list: $(cat "$(git_list)")"
}

@test "a repository new since the last start is listed first, marked, with a notice" {
    ready_project
    printf '.git\n' > "$(git_list)"
    mkdir -p "$PROJECT/.git" "$PROJECT/tools/gen/.git"
    run_ocd run
    assert_success
    drop_shown_cmds
    local out
    out=$(printf '%s\n' "${lines[@]}")
    [[ $out == *"ocd: git repositories, mounted read-only (the agent can't change their history, config or hooks):
ocd:     tools/gen/.git    (new since the last session)
ocd:     .git
ocd: found 1 new git repository since the last session, which the agent may have created: check .git/config"* ]] \
        || fail "got: $out"
    # The next start has seen it.
    run_ocd run
    assert_success
    refute_output_contains "new since the last session"
}

@test "with an empty list every repository is new" {
    ready_project
    : > "$(git_list)"
    mkdir -p "$PROJECT/a/.git" "$PROJECT/b/.git"
    run_ocd run
    assert_success
    assert_output_contains "a/.git    (new since the last session)"
    assert_output_contains "b/.git    (new since the last session)"
    assert_output_contains "found 2 new git repositories since the last session"
}

@test "a removed repository gives no message and is dropped from the list" {
    ready_project
    printf '.git\nold/.git\n' > "$(git_list)"
    mkdir -p "$PROJECT/.git"
    run_ocd run
    assert_success
    refute_output_contains "old/.git"
    [ "$(cat "$(git_list)")" = ".git" ] || fail "list: $(cat "$(git_list)")"
}

@test "the list is kept in the project data, not in the project" {
    ready_project
    mkdir -p "$PROJECT/.git"
    run_ocd run
    assert_success
    [ -f "$(git_list)" ] || fail "no list"
    [ -z "$(find "$PROJECT" -name 'git-repos*')" ] || fail "a list in the project"
    # Only temp file and rename: nothing is left next to it.
    [ "$(find "$OCD_HOME/projects/$TEST_ID" -maxdepth 1 -name 'git-repos*' | wc -l)" -eq 1 ]
}

# ---- ocd status ----------------------------------------------------------------------------

@test "status shows the repositories and the new ones, without updating the list" {
    ready_project
    printf '.git\n' > "$(git_list)"
    mkdir -p "$PROJECT/.git" "$PROJECT/tools/gen/.git"
    status_stdout status
    assert_success
    [ "${lines[${#lines[@]}-2]}" = "git:       2 repositories, 1 new since the last session" ] || fail "got: $output"
    [ "${lines[${#lines[@]}-1]}" = "           new: tools/gen/.git" ] || fail "got: $output"
    [[ $stderr == *"found 1 new git repository since the last session"* ]] || fail "stderr: $stderr"
    [ "$(cat "$(git_list)")" = ".git" ] || fail "list: $(cat "$(git_list)")"
}

@test "status without a .git has no git line" {
    ready_project
    status_stdout status
    assert_success
    refute_output_contains "git:"
}

@test "status reports a refused .git, and still succeeds" {
    ready_project
    mkdir -p "$PROJECT/x"
    ln -s "$HOME" "$PROJECT/x/.git"
    status_stdout status
    assert_success
    [ "${lines[${#lines[@]}-1]}" = "git:       refused: 'x/.git' is a symlink; git follows it, but ocd can't mount what it points to read-only" ] \
        || fail "got: $output"
}

@test "status marks nothing new when the project data belongs to another directory" {
    write_settings
    make_project_data "$TEST_ID" "$HOME/elsewhere"
    mock_ocd_image ocd-img
    printf '.git\n' > "$(git_list)"
    mkdir -p "$PROJECT/.git" "$PROJECT/sub/.git"
    status_stdout status
    assert_success
    [ "${lines[${#lines[@]}-1]}" = "git:       2 repositories" ] || fail "got: $output"
}

# ---- lib/gitdirs.bash ----------------------------------------------------------------------

@test "find_git_dirs gives sorted paths relative to the project" {
    load_libs
    mkdir -p "$PROJECT/z/.git" "$PROJECT/.git" "$PROJECT/a b/.git"
    find_git_dirs "$PROJECT"
    [ "${GITDIRS_PATHS[*]}" = ".git a b/.git z/.git" ] || fail "got: ${GITDIRS_PATHS[*]}"
    [ "${#GITDIRS_PATHS[@]}" -eq 3 ]
}

@test "find_git_dirs returns the reason when find fails" {
    load_libs
    run find_git_dirs "$PROJECT/missing"
    [ "$status" -eq 1 ]
    find_git_dirs "$PROJECT/missing" || true
    [[ $GITDIRS_ERROR == "could not search $PROJECT/missing for .git directories"* ]] || fail "got: $GITDIRS_ERROR"
}

@test "new_git_dirs: no list marks nothing, an empty list marks everything" {
    load_libs
    new_git_dirs "$BATS_TEST_TMPDIR/none" .git 'a*/.git'
    [ "${#GITDIRS_NEW[@]}" -eq 0 ]
    [ "${#GITDIRS_OLD[@]}" -eq 2 ]
    : > "$BATS_TEST_TMPDIR/empty"
    new_git_dirs "$BATS_TEST_TMPDIR/empty" .git
    [ "${GITDIRS_NEW[*]}" = .git ]
    [ "${#GITDIRS_OLD[@]}" -eq 0 ]
    # A path is only known as a whole line, and * is not a pattern.
    printf 'ab/.git\nx/.git\n' > "$BATS_TEST_TMPDIR/list"
    new_git_dirs "$BATS_TEST_TMPDIR/list" 'a*/.git' x/.git b/.git
    [ "${GITDIRS_NEW[*]}" = "a*/.git b/.git" ] || fail "new: ${GITDIRS_NEW[*]}"
    [ "${GITDIRS_OLD[*]}" = x/.git ] || fail "old: ${GITDIRS_OLD[*]}"
}
