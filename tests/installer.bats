#!/usr/bin/env bats
# Tests for install.sh and update.sh. They run on a copy of the checkout in the
# sandbox ($REPO), so a test can change the "repo" without touching the real one.

# shellcheck disable=SC2030,SC2031,SC2329 # bats runs each test on its own, after setup (see "Lint" in DEVELOPMENT.md)
load test_helper

setup() {
    setup_sandbox
    REPO=$SANDBOX_ROOT/repo
    mkdir -p "$REPO"
    cp -R "$OCD_ROOT/bin" "$OCD_ROOT/lib" "$OCD_ROOT/completion" "$OCD_ROOT/opencode" "$OCD_ROOT/claude" \
        "$OCD_ROOT/codex" "$OCD_ROOT/install.sh" "$OCD_ROOT/update.sh" "$REPO/"
    echo "# readme" > "$REPO/README.md"
    echo "# getting started" > "$REPO/GETTING_STARTED.md"
    echo "# manual" > "$REPO/MANUAL.md"
    echo "# security" > "$REPO/SECURITY.md"
    echo "# changelog" > "$REPO/CHANGELOG.md"
    DEST=$HOME/.ocd
    unset OCD_HOME
}

run_install() { run /usr/bin/env PATH="$SANDBOX_BIN" "$REPO/install.sh" "$@"; }
run_update()  { run /usr/bin/env PATH="$SANDBOX_BIN" "$REPO/update.sh" "$@"; }

assert_installed_from_repo() {
    local dir=${1:-$DEST} x
    for x in bin lib completion opencode claude codex; do
        diff -r "$REPO/$x" "$dir/$x" || fail "$dir/$x differs from the repo"
    done
    for x in README.md GETTING_STARTED.md MANUAL.md SECURITY.md CHANGELOG.md; do
        diff "$REPO/$x" "$dir/docs/$x" || fail "$dir/docs/$x differs from the repo"
    done
    [ -f "$dir/VERSION" ] || fail "no $dir/VERSION"
    grep -q "^source=$REPO\$" "$dir/VERSION" || fail "VERSION: $(cat "$dir/VERSION")"
}

refute_leftovers() {
    local dir=${1:-$DEST} left
    left=$(find "$dir" -mindepth 1 -maxdepth 1 -name '.ocd-*')
    [ -z "$left" ] || fail "leftover staging dirs in $dir: $left"
}

# ---- install.sh ----------------------------------------------------------------

# shellcheck disable=SC2016 # literally $HOME and $PATH: the lines the user copies into ~/.zshrc
@test "install into the default ~/.ocd" {
    run_install
    assert_success
    assert_installed_from_repo
    refute_leftovers
    assert_output_contains "installed ocd unknown in $DEST"
    assert_output_contains 'export PATH="$HOME/.ocd/bin:$PATH"'
    assert_output_contains '. "$HOME/.ocd/completion/ocd.zsh"'
    assert_output_contains '. "$HOME/.ocd/completion/ocd.bash"'
    refute_output_contains "OCD_HOME"
}

@test "the installed ocd works" {
    run_install
    assert_success
    run /usr/bin/env PATH="$SANDBOX_BIN" "$DEST/bin/ocd" help
    assert_success
    assert_output_contains "ocd — run a coding agent (opencode, Claude Code or Codex) in a Docker container"
}

@test "install shows the commands it runs" {
    run_install
    assert_success
    assert_output_contains "ocd: \$ cp -R $REPO/lib $DEST/.ocd-new."
}

@test "install into OCD_HOME tells to keep OCD_HOME set" {
    export OCD_HOME=$SANDBOX_ROOT/custom/
    run_install
    assert_success
    assert_installed_from_repo "$SANDBOX_ROOT/custom"
    [ ! -e "$DEST" ] || fail "$DEST was created"
    assert_output_contains "export OCD_HOME=\"$SANDBOX_ROOT/custom\""
    assert_output_contains "export PATH=\"$SANDBOX_ROOT/custom/bin:\$PATH\""
}

@test "install refuses a relative OCD_HOME" {
    cd "$SANDBOX_ROOT"
    export OCD_HOME=rel/dir
    run_install
    assert_failure
    assert_output_contains "OCD_HOME must be an absolute path, not 'rel/dir'"
    [ ! -e "$SANDBOX_ROOT/rel" ] || fail "rel/ was created"
}

@test "install keeps existing state in the directory" {
    mkdir -p "$DEST"
    echo OPENCODE_API_KEY > "$DEST/secrets.opencode"
    run_install
    assert_success
    assert_installed_from_repo
    [ "$(cat "$DEST/secrets.opencode")" = OPENCODE_API_KEY ]
}

@test "install refuses an existing installation" {
    run_install
    assert_success
    run_install
    assert_failure
    assert_output_contains "ocd is already installed in $DEST; run $REPO/update.sh"
}

@test "install refuses a directory that is a symlink to the checkout" {
    ln -s "$REPO" "$DEST"
    run_install
    assert_failure
    assert_output_contains "$DEST is a symlink (to $REPO)"
    refute_leftovers "$REPO"
}

@test "install refuses any symlink, also to an empty directory" {
    mkdir "$SANDBOX_ROOT/real"
    ln -s "$SANDBOX_ROOT/real" "$DEST"
    run_install
    assert_failure
    assert_output_contains "$DEST is a symlink"
    assert_output_contains "set OCD_HOME"
    [ -z "$(ls -A "$SANDBOX_ROOT/real")" ] || fail "$(ls -A "$SANDBOX_ROOT/real")"
}

@test "install refuses the checkout itself" {
    export OCD_HOME=$REPO
    run_install
    assert_failure
    assert_output_contains "$REPO is this checkout; nothing to install"
}

@test "install records the git version of the checkout" {
    git -C "$REPO" init -q
    git -C "$REPO" add -A
    git -C "$REPO" -c user.name=t -c user.email=t@t -c commit.gpgsign=false commit -q -m init
    local v
    v=$(git -C "$REPO" describe --always --dirty)
    run_install
    assert_success
    grep -q "^version=$v\$" "$DEST/VERSION" || fail "VERSION: $(cat "$DEST/VERSION")"
}

@test "install warns when another ocd comes first on PATH" {
    ln -s "$REPO/bin/ocd" "$SANDBOX_BIN/ocd"
    run_install
    assert_success
    assert_output_contains "warning: 'ocd' on your PATH is $SANDBOX_BIN/ocd, not $DEST/bin/ocd"
}

@test "install says nothing about PATH when the installation is on it" {
    run /usr/bin/env PATH="$DEST/bin:$SANDBOX_BIN" "$REPO/install.sh"
    assert_success
    refute_output_contains "export PATH"
}

@test "install and update take no arguments: OCD_HOME is the only way to choose the directory" {
    run_install "$SANDBOX_ROOT/custom"
    assert_failure
    assert_output_contains "unexpected argument '$SANDBOX_ROOT/custom'; set OCD_HOME to install somewhere else"
    run_install --force
    assert_failure
    run_update "$SANDBOX_ROOT/custom"
    assert_failure
    assert_output_contains "set OCD_HOME"
    [ ! -e "$SANDBOX_ROOT/custom" ] || fail "custom/ was created"
}

@test "install help" {
    run_install --help
    assert_success
    assert_output_contains "./install.sh   Install ocd into OCD_HOME"
}

@test "a failed copy leaves no installation behind" {
    [ "$(id -u)" != 0 ] || skip "root can read unreadable files"
    chmod 000 "$REPO/lib/secrets.bash"
    run_install
    chmod 644 "$REPO/lib/secrets.bash"
    assert_failure
    assert_output_contains "copying $REPO/lib failed"
    [ ! -e "$DEST/bin" ] && [ ! -e "$DEST/lib" ] && [ ! -e "$DEST/VERSION" ] || fail "$(ls -A "$DEST")"
    refute_leftovers
}

# ---- update.sh -----------------------------------------------------------------

@test "update refuses when nothing is installed" {
    run_update
    assert_failure
    assert_output_contains "ocd is not installed in $DEST; run $REPO/install.sh"
}

@test "update refuses a directory that is a symlink to the checkout" {
    ln -s "$REPO" "$DEST"
    touch "$REPO/VERSION"
    run_update
    assert_failure
    assert_output_contains "$DEST is a symlink (to $REPO)"
}

@test "update refuses a symlink to a real installation" {
    OCD_HOME=$SANDBOX_ROOT/real run_install
    assert_success
    ln -s "$SANDBOX_ROOT/real" "$DEST"
    run_update
    assert_failure
    assert_output_contains "$DEST is a symlink"
}

@test "update replaces the code and keeps the state" {
    run_install
    assert_success
    echo OPENCODE_API_KEY > "$DEST/secrets.opencode"
    mkdir -p "$DEST/config/opencode"
    echo '{}' > "$DEST/config/opencode/cli.json"
    touch "$DEST/lib/old.sh"
    echo "# changed" >> "$REPO/lib/common.bash"

    run_update
    assert_success
    assert_installed_from_repo
    refute_leftovers
    [ ! -e "$DEST/lib/old.sh" ] || fail "stale lib/old.sh was kept"
    [ "$(cat "$DEST/secrets.opencode")" = OPENCODE_API_KEY ]
    [ "$(cat "$DEST/config/opencode/cli.json")" = '{}' ]
    assert_output_contains "updated ocd in $DEST: unknown -> unknown"
    refute_output_contains "image rebuild"
    refute_output_contains "tab completion" # once, on install, is enough
}

@test "update replaces the docs" {
    run_install
    assert_success
    touch "$DEST/docs/OLD.md"
    echo "more" >> "$REPO/SECURITY.md"
    run_update
    assert_success
    assert_installed_from_repo
    [ ! -e "$DEST/docs/OLD.md" ] || fail "stale docs/OLD.md was kept"
}

@test "install without a doc warns and installs the rest" {
    rm "$REPO/SECURITY.md"
    run_install
    assert_success
    assert_output_contains "warning: $REPO/SECURITY.md not found; not installing it in $DEST/docs"
    [ -f "$DEST/docs/README.md" ]
    [ ! -e "$DEST/docs/SECURITY.md" ]
}

@test "update the installation in OCD_HOME" {
    export OCD_HOME=$SANDBOX_ROOT/custom
    run_install
    assert_success
    echo "# changed" >> "$REPO/bin/ocd"
    run_update
    assert_success
    assert_installed_from_repo "$SANDBOX_ROOT/custom"
    [ ! -e "$DEST" ] || fail "$DEST was created"
}

@test "a failed update leaves the old installation intact" {
    [ "$(id -u)" != 0 ] || skip "root can read unreadable files"
    run_install
    assert_success
    cp -R "$DEST/lib" "$SANDBOX_ROOT/lib-before"
    echo "# changed" >> "$REPO/lib/common.bash"
    chmod 000 "$REPO/lib/secrets.bash"
    run_update
    chmod 644 "$REPO/lib/secrets.bash"
    assert_failure
    diff -r "$SANDBOX_ROOT/lib-before" "$DEST/lib" || fail "lib changed"
    refute_leftovers
}

# ---- ocd's opencode configuration ----------------------------------------------

CONFIG_FILES="cli.json opencode.jsonc service.json"

password_of() { sed -n 's/.*"password": "\(.*\)".*/\1/p' "$1"; }

@test "install creates the opencode config from the .dist files" {
    run_install
    assert_success
    local c=$DEST/config/opencode files
    diff "$REPO/opencode/cli.json.dist" "$c/cli.json"
    diff "$REPO/opencode/opencode.jsonc.dist" "$c/opencode.jsonc"
    files=$(cd "$c" && echo *)
    [ "$files" = "cli.json opencode.jsonc service.json" ] || fail "$files"
}

@test "install copies opencode.json from ~/.config/opencode, next to opencode.jsonc" {
    echo '{"model": "json"}' > "$HOME/.config/opencode/opencode.json"
    run_install
    assert_success
    local c=$DEST/config/opencode
    diff "$HOME/.config/opencode/opencode.json" "$c/opencode.json"
    diff "$REPO/opencode/opencode.jsonc.dist" "$c/opencode.jsonc"
}

@test "install copies both opencode.json and opencode.jsonc when the user has both" {
    echo '{"model": "json"}' > "$HOME/.config/opencode/opencode.json"
    echo '{"model": "jsonc"}' > "$HOME/.config/opencode/opencode.jsonc"
    run_install
    assert_success
    local c=$DEST/config/opencode
    diff "$HOME/.config/opencode/opencode.json" "$c/opencode.json"
    diff "$HOME/.config/opencode/opencode.jsonc" "$c/opencode.jsonc"
}

@test "install copies cli.json and opencode.jsonc from ~/.config/opencode" {
    echo '{"theme": "mine"}' > "$HOME/.config/opencode/cli.json"
    echo '{"model": "mine"}' > "$HOME/.config/opencode/opencode.jsonc"
    echo '{"not": "copied"}' > "$HOME/.config/opencode/agents.md"
    run_install
    assert_success
    local c=$DEST/config/opencode
    [ "$(cat "$c/cli.json")" = '{"theme": "mine"}' ]
    [ "$(cat "$c/opencode.jsonc")" = '{"model": "mine"}' ]
    [ ! -e "$c/agents.md" ] || fail "agents.md was copied"
    assert_output_contains "ocd: \$ cp $HOME/.config/opencode/cli.json $c/cli.json"
}

@test "install never copies service.json from ~/.config/opencode" {
    echo '{"password": "host-secret"}' > "$HOME/.config/opencode/service.json"
    run_install
    assert_success
    local c=$DEST/config/opencode p
    p=$(password_of "$c/service.json")
    [ -n "$p" ] && [ "$p" != host-secret ] && [ "$p" != @PASSWORD@ ] || fail "password: '$p'"
    refute_output_contains "host-secret"
    refute_output_contains "$p"
}

@test "service.json gets a random password and is private" {
    run_install
    assert_success
    local one two
    one=$(password_of "$DEST/config/opencode/service.json")
    [[ $one =~ ^[A-Za-z0-9]{30,}$ ]] || fail "password: '$one'"
    # shellcheck disable=SC2012 # ls -l shows the mode the same way on macOS and Linux; stat's options differ
    [ "$(ls -l "$DEST/config/opencode/service.json" | cut -c1-10)" = "-rw-------" ]

    OCD_HOME=$SANDBOX_ROOT/other run_install
    assert_success
    two=$(password_of "$SANDBOX_ROOT/other/config/opencode/service.json")
    [ "$one" != "$two" ] || fail "the same password twice: $one"
}

@test "install keeps an existing opencode config" {
    local c=$DEST/config/opencode f
    mkdir -p "$c"
    for f in $CONFIG_FILES; do echo "mine $f" > "$c/$f"; done
    echo '{"theme": "host"}' > "$HOME/.config/opencode/cli.json"
    run_install
    assert_success
    for f in $CONFIG_FILES; do
        [ "$(cat "$c/$f")" = "mine $f" ] || fail "$f: $(cat "$c/$f")"
    done
    assert_output_contains "keeping existing $c/service.json"
}

@test "the installed ocd mounts the config in OCD_HOME" {
    export OCD_HOME=$SANDBOX_ROOT/custom
    run_install
    assert_success
    cd "$PROJECT"
    write_settings
    make_project_data
    mock_ocd_image ocd-img
    run /usr/bin/env PATH="$SANDBOX_BIN" OCD_HOME="$OCD_HOME" "$OCD_HOME/bin/ocd" run
    assert_success
    last_call docker run
    assert_args -v "$OCD_HOME/config/opencode:/home/ocd/.config/opencode:ro"
}

@test "update leaves the opencode config alone" {
    run_install
    assert_success
    cp -R "$DEST/config" "$SANDBOX_ROOT/config-before"
    echo '{"theme": "changed on host"}' > "$HOME/.config/opencode/cli.json"
    echo "// changed" >> "$REPO/opencode/opencode.jsonc.dist"
    rm "$DEST/config/opencode/opencode.jsonc"
    rm "$SANDBOX_ROOT/config-before/opencode/opencode.jsonc"
    run_update
    assert_success
    diff -r "$SANDBOX_ROOT/config-before" "$DEST/config" || fail "config changed"
}

@test "a changed .dist file does not ask for a rebuild" {
    run_install
    assert_success
    echo "// changed" >> "$REPO/opencode/opencode.jsonc.dist"
    run_update
    assert_success
    refute_output_contains "image rebuild"
}

# ---- claude --------------------------------------------------------------------

@test "install creates the claude templates from the .dist files, never from ~/.claude" {
    mkdir -p "$HOME/.claude"
    echo '{"host": "secret"}' > "$HOME/.claude.json"
    echo '{"hooks": "host"}' > "$HOME/.claude/settings.json"
    run_install
    assert_success
    diff "$REPO/claude/claude.json.dist" "$DEST/config/claude/claude.json"
    diff "$REPO/claude/settings.json.dist" "$DEST/config/claude/settings.json"
}

@test "install keeps existing claude templates" {
    mkdir -p "$DEST/config/claude"
    echo mine > "$DEST/config/claude/claude.json"
    run_install
    assert_success
    [ "$(cat "$DEST/config/claude/claude.json")" = mine ]
    assert_output_contains "keeping existing $DEST/config/claude/claude.json"
}

@test "update keeps the claude templates" {
    run_install
    assert_success
    echo mine > "$DEST/config/claude/settings.json"
    run_update
    assert_success
    [ "$(cat "$DEST/config/claude/settings.json")" = mine ]
}

