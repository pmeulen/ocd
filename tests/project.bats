#!/usr/bin/env bats
# Tests which directory is the project directory, and which directories ocd refuses to mount as project directory.

# shellcheck disable=SC2030,SC2031,SC2329 # bats runs each test on its own, after setup (see "Lint" in DEVELOPMENT.md)
load test_helper

@test "the current directory is the project" {
    ready_project
    run_ocd run
    assert_success
    last_call docker run
    assert_args -v "$PROJECT:$PROJECT"
    assert_args -w "$PROJECT"
}

@test "in a subdirectory of a git repo, only the subdirectory is mounted" {
    # the repo root has its own project; the subdirectory is a separate one
    local sub=$PROJECT/src/deep id=fedcba9876543210fedcba9876543210
    git init -q "$PROJECT"
    ready_project
    mkdir -p "$sub"
    write_settings "id=$id" "$sub"
    make_project_data "$id" "$sub"
    set_project_settings $'image=ocd-img\ncontainer=ocd-sub' "$id"
    cd "$sub"
    run_ocd run
    assert_success
    last_call docker run
    assert_args -v "$sub:$sub"
    assert_args -w "$sub"
    if assert_args -v "$PROJECT:$PROJECT" 2>/dev/null; then fail "the repo root is mounted"; fi
    assert_args -v "$OCD_HOME/projects/$id/data:/home/ocd/.local/share/opencode"
}

@test "a symlinked project directory is resolved to its real path" {
    ln -s "$PROJECT" "$BATS_TEST_TMPDIR/link"
    ready_project
    cd "$BATS_TEST_TMPDIR/link"
    run_ocd run
    assert_success
    last_call docker run
    assert_args -v "$PROJECT:$PROJECT"
}

@test "the home directory is never mounted" {
    write_settings "" "$HOME"
    cd "$HOME"
    run_ocd run
    [ "$status" -eq 1 ]
    assert_output_contains "$HOME can't be a project directory: the agent would get access to all your files"
    assert_output_contains "cd into your project's directory"
    assert_output_contains "'ocd help' lists all commands"
    refute_output_contains "  at "
    run_ocd -v run
    assert_output_contains "  at check_project (lib/project.bash:"
    refute_called docker run
}

@test "directories above the home directory are never mounted" {
    local d
    for d in "$(dirname "$HOME")" /; do
        cd "$d"
        run_ocd status
        [ "$status" -eq 1 ]
        assert_output_contains "$d can't be a project directory: the agent would get access to all your files"
    done
}

@test "a sibling of the home directory with a common prefix is allowed" {
    # /x/home-other must not be mistaken for being above /x/home
    local other=$HOME-other
    mkdir -p "$other"
    ready_project
    cp .ocd "$other/"
    make_project_data "$TEST_ID" "$other"
    cd "$other"
    run_ocd run
    assert_success
}

@test "the home directory is refused when \$HOME is a symlink" {
    ln -s "$HOME" "$SANDBOX_ROOT/homelink"
    export HOME=$SANDBOX_ROOT/homelink
    cd "$HOME"
    run_ocd status
    [ "$status" -eq 1 ]
    assert_output_contains "ocd: $SANDBOX_ROOT/home can't be a project directory"
}

# refused_dir <dir> <message part>: "ocd status" in <dir> refuses it.
refused_dir() {
    mkdir -p "$1"
    cd "$1" || return 1
    run_ocd status
    [ "$status" -eq 1 ] || fail "$1 not refused: $output"
    assert_output_contains "$1 can't be a project directory$2"
}

@test "OCD_HOME, everything in it and everything above it are never mounted" {
    # The sandbox OCD_HOME is outside $HOME, so "above" is not covered by the home check.
    local d
    for d in "$OCD_HOME" "$OCD_HOME/projects" "$OCD_HOME/config/opencode"; do
        refused_dir "$d" ": it holds ocd's state (OCD_HOME), with every project's agent data"
    done
    refused_dir "$SANDBOX_ROOT" ""
    # Deeper inside $HOME: the directory between $HOME and OCD_HOME is refused too.
    export OCD_HOME=$HOME/tools/ocd
    mkdir -p "$OCD_HOME"
    refused_dir "$HOME/tools" ": it holds ocd's state (OCD_HOME), with every project's agent data"
    refute_called docker run
}

@test "a sibling of OCD_HOME with a common prefix is allowed" {
    local other=$OCD_HOME-other
    mkdir -p "$other"
    ready_project
    cp .ocd "$other/"
    make_project_data "$TEST_ID" "$other"
    cd "$other"
    run_ocd run
    assert_success
}

@test "OCD_HOME is refused when it is given as a symlink" {
    ln -s "$OCD_HOME" "$SANDBOX_ROOT/ocdlink"
    export OCD_HOME=$SANDBOX_ROOT/ocdlink
    refused_dir "$SANDBOX_ROOT/ocdhome/projects" ": it holds ocd's state (OCD_HOME), with every project's agent data"
}

@test "hidden directories in the home directory, and ~/Library, are never mounted, with all in them" {
    local d
    for d in .ssh .ssh/sub .config .config/gh .config/dotfiles .dotfiles; do
        refused_dir "$HOME/$d" ": it is in a hidden directory of your home directory"
    done
    for d in Library Library/Keychains "Library/Mobile Documents/com~apple~CloudDocs/proj"; do
        refused_dir "$HOME/$d" ": it is in your Library folder"
    done
    refute_called docker run
}

@test "the default OCD_HOME in a hidden directory is refused as ocd's state" {
    export OCD_HOME=$HOME/.ocd
    mkdir -p "$OCD_HOME"
    refused_dir "$HOME/.ocd/projects" ": it holds ocd's state (OCD_HOME)"
}

@test "a hidden directory deeper in, and names that only start like Library, are allowed" {
    local p
    ready_project
    for p in "$HOME/projects/.work" "$HOME/Library-projects" "$HOME/projects/Library"; do
        mkdir -p "$p"
        cp "$PROJECT/.ocd" "$p/"
        make_project_data "$TEST_ID" "$p"
        cd "$p"
        run_ocd run
        assert_success
    done
}

# typed_as <dir> <on disk>: <dir> stands for <on disk> typed with other casing, as a
# case-insensitive filesystem (macOS) allows; the pwd mock gives the name on disk.
typed_as() {
    mkdir -p "$1"
    printf '%s\t%s\n' "$1" "$2" >> "$MOCK_DIR/pwd_case"
}

@test "the home directory and ~/Library are refused when typed with other casing" {
    typed_as "$SANDBOX_ROOT/HOME" "$SANDBOX_ROOT/home"
    cd "$SANDBOX_ROOT/HOME"
    run_ocd status
    [ "$status" -eq 1 ]
    assert_output_contains "ocd: $SANDBOX_ROOT/home can't be a project directory: the agent would get access to all your files"
    typed_as "$HOME/library" "$HOME/Library"
    cd "$HOME/library"
    run_ocd status
    [ "$status" -eq 1 ]
    assert_output_contains "ocd: $HOME/Library can't be a project directory: it is in your Library folder"
    refute_called docker run
}

@test "a project typed with other casing is mounted and recorded as it is on disk" {
    ready_project
    typed_as "$HOME/projects/PROJ" "$PROJECT"
    cd "$HOME/projects/PROJ"
    run_ocd run
    assert_success
    refute_output_contains "moved or copied"
    last_call docker run
    assert_args -v "$PROJECT:$PROJECT"
    [ "$(cat "$OCD_HOME/projects/$TEST_ID/path")" = "$PROJECT" ]
}

@test "the project directory is the one in the current directory, also with CDPATH set" {
    # With CDPATH, "cd proj" goes to a "proj" in CDPATH first, and prints where it went.
    mkdir -p "$HOME/elsewhere/proj"
    ready_project
    cd "$HOME/projects"
    CDPATH=$HOME/elsewhere run_ocd status proj
    assert_success
    assert_output_contains "project:   $PROJECT"$'\n'
    refute_output_contains "elsewhere"
}

@test "project paths with ':' or ',' are refused" {
    local name p
    for name in a:b a,b; do
        p=$HOME/projects/$name
        mkdir -p "$p"
        write_settings "" "$p"
        mock_ocd_image ocd-img
        cd "$p"
        run_ocd run
        [ "$status" -eq 1 ] || fail "accepted $p"
        assert_output_contains "refusing to mount $p: docker cannot mount paths containing ':' or ','"
    done
    refute_called docker run
}

