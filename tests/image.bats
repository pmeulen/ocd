#!/usr/bin/env bats
# Tests ocd image build / rebuild / list: the ocd images, their labels and their names.

load test_helper

# The typed answers for an interactive run; empty means Enter (the default).
answers() {
    local a out=
    for a in "$@"; do out="$out$a\\n"; done
    printf '%s' "$out"
}

setup() {
    setup_sandbox
    mock_image debian:stable
    mock_image alpine:3
}

# ---- build ---------------------------------------------------------------------

@test "image build asks agent, base, packages and name, and builds with all the labels" {
    run_ocd_tty "$(answers '' '' '' '')" image build
    assert_success
    assert_output_contains "Base image to build on [debian:stable]"
    assert_output_contains "Extra packages to install: "
    assert_output_contains "Name of the new image [ocd-opencode-debian-stable]"
    assert_output_contains "building opencode image 'ocd-opencode-debian-stable' on top of base 'debian:stable'"
    last_call docker build
    [ "${CALL[*]}" = "-t ocd-opencode-debian-stable --build-arg BASE=debian:stable --label ocd.managed=true --label ocd.agent=opencode --label ocd.base=debian:stable --label ocd.base.digest=debian@sha256:mock-debian:stable --label ocd.packages= --build-arg OCD_PACKAGES= --label ocd.image=ocd-opencode-debian-stable:latest $OCD_ROOT/opencode" ]
}

@test "image build installs the extra packages and records them in a label" {
    run_ocd_tty "$(answers '' '' '  shellcheck   jq=1.7 ' '')" image build
    assert_success
    assert_output_contains "building opencode image 'ocd-opencode-debian-stable' on top of base 'debian:stable', with shellcheck jq=1.7"
    last_call docker build
    assert_args --label "ocd.packages=shellcheck jq=1.7" --build-arg "OCD_PACKAGES=shellcheck jq=1.7"
}

@test "image build asks again for packages that are not package names" {
    run_ocd_tty "$(answers '' '' 'jq;rm -rf /' 'jq' '')" image build
    assert_success
    assert_output_contains "'jq;rm -rf /' is not a list of package names"
    last_call docker build
    assert_args --label ocd.packages=jq
}

@test "image build notes an existing image only when it has the same packages" {
    mock_ocd_image ocd-x
    run_ocd_tty "$(answers '' '' shellcheck '')" image build
    assert_success
    refute_output_contains "there already is"
}

@test "image build of a claude image uses the claude dir and name" {
    run_ocd_tty "$(answers 2 alpine:3 '' '')" image build
    assert_success
    last_call docker build
    assert_args -t ocd-claude-alpine-3
    assert_args --label ocd.agent=claude
    [ "${CALL[${#CALL[@]}-1]}" = "$OCD_ROOT/claude" ]
}

@test "image build of a codex image uses the codex dir and name" {
    run_ocd_tty "$(answers 3 alpine:3 '' '')" image build
    assert_success
    last_call docker build
    assert_args -t ocd-codex-alpine-3
    assert_args --label ocd.agent=codex
    [ "${CALL[${#CALL[@]}-1]}" = "$OCD_ROOT/codex" ]
}

@test "image build passes the args after -- to docker build, before the context" {
    run_ocd_tty "$(answers '' '' '' '')" image build -- --progress plain
    assert_success
    last_call docker build
    n=${#CALL[@]}
    [ "${CALL[n-3]}" = --progress ]
    [ "${CALL[n-2]}" = plain ]
    [ "${CALL[n-1]}" = "$OCD_ROOT/opencode" ]
}

@test "image build refuses arguments before --" {
    run_ocd image build foo
    assert_failure
    assert_output_contains "arguments for docker build go after '--'"
}

@test "image build needs a terminal" {
    run_ocd image build
    assert_failure
    assert_output_contains "'ocd image build' needs an interactive terminal"
}

@test "image build proposes a free name when the default one exists" {
    mock_ocd_image ocd-opencode-debian-stable
    mock_ocd_image ocd-opencode-debian-stable-2
    run_ocd_tty "$(answers '' '' '' '')" image build
    assert_success
    assert_output_contains "Name of the new image [ocd-opencode-debian-stable-3]"
    last_call docker build
    assert_args -t ocd-opencode-debian-stable-3
}

@test "image build refuses existing names: ocd images, other images and the base" {
    mock_ocd_image ocd-x claude alpine:3
    mock_image node:20
    run_ocd_tty "$(answers '' '' '' ocd-x node:20 debian:stable new-one)" image build
    assert_success
    assert_output_contains "'ocd-x' already exists: the claude image built from alpine:3; choose another name"
    assert_output_contains "'node:20' is an existing image that ocd did not build; choose another name"
    assert_output_contains "the name must differ from the base image 'debian:stable'"
    last_call docker build
    assert_args -t new-one
}

@test "image build refuses a name with uppercase letters, but not in the tag" {
    # Docker only refuses it at "docker build", after the last question of "ocd setup".
    run_ocd_tty "$(answers '' '' '' MyImage me/Tools:v1 my-image:V2)" image build
    assert_success
    assert_output_contains "'MyImage': docker requires a lowercase image name"
    assert_output_contains "'me/Tools:v1': docker requires a lowercase image name"
    refute_output_contains "'my-image:V2': docker requires"
    last_call docker build
    assert_args -t my-image:V2
}

@test "image build notes an existing image of the same agent and base, and goes on" {
    mock_ocd_image team-image opencode debian:stable
    mock_ocd_image other claude debian:stable
    run_ocd_tty "$(answers '' '' '' '')" image build
    assert_success
    assert_output_contains "note: there already is a opencode image built from debian:stable: team-image"
    refute_output_contains "debian:stable: team-image other"
    assert_called docker build
}

@test "image build offers to pull a base that is not local" {
    run_ocd_tty "$(answers '' ubuntu:24.04 y '' '')" image build
    assert_success
    assert_called docker pull ubuntu:24.04
    last_call docker build
    assert_args --build-arg BASE=ubuntu:24.04
}

@test "image build refuses an ocd image as the base, also one built FROM an ocd image, and asks again" {
    mock_ocd_image ocd-x claude alpine:3
    mock_ocd_image my-tools claude alpine:3 '' ocd-x:latest
    run_ocd_tty "$(answers '' ocd-x my-tools '' '' '')" image build
    assert_success
    assert_output_contains "'ocd-x' is an ocd image (or built FROM one): ocd installs the agent on a base image, not on an ocd image"
    assert_output_contains "choose the base image it was built on ('alpine:3'), or choose 'ocd-x' itself as a project's image with 'ocd setup'"
    assert_output_contains "'my-tools' is an ocd image (or built FROM one)"
    last_call docker build
    assert_args --build-arg BASE=debian:stable
}

@test "a failing docker build fails image build" {
    touch "$MOCK_DIR/build_fail"
    run_ocd_tty "$(answers '' '' '' '')" image build
    assert_failure
    assert_output_contains "building 'ocd-opencode-debian-stable' failed"
}

@test "image build fails when the installation has no Dockerfile" {
    use_install_copy "$SANDBOX_ROOT/install"
    rm "$SANDBOX_ROOT/install/opencode/Dockerfile"
    run_ocd_tty "$(answers '')" image build
    assert_failure
    assert_output_contains "no Dockerfile in $SANDBOX_ROOT/install/opencode"
    refute_called docker build
}

# ---- rebuild -------------------------------------------------------------------

@test "image rebuild pulls the labelled base, then builds the labelled agent without cache" {
    mock_ocd_image ocd-x claude alpine:3
    run_ocd image rebuild ocd-x -- --progress plain
    assert_success
    assert_output_contains "rebuilding the claude image 'ocd-x' from 'alpine:3'; it is used by 0 projects"
    assert_called docker pull alpine:3
    last_call docker build
    assert_args -t ocd-x --build-arg BASE=alpine:3
    assert_args --label ocd.agent=claude --label ocd.base=alpine:3
    assert_args --no-cache --progress plain "$OCD_ROOT/claude"
    # the pull happens before the build
    [ "$(mock_calls | grep -n . | grep -m1 'docker	pull' | cut -d: -f1)" -lt \
      "$(mock_calls | grep -n . | grep -m1 'docker	build' | cut -d: -f1)" ]
}

@test "image rebuild without a name rebuilds the image of the project in the current directory" {
    ready_project
    run_ocd image rebuild
    assert_success
    assert_output_contains "rebuilding the opencode image 'ocd-img' from 'debian:stable'; it is used by 1 project"
    last_call docker build
    assert_args -t ocd-img
}

@test "image rebuild without a name outside a project says to name the image" {
    run_ocd image rebuild
    assert_failure
    assert_output_contains "name the image to rebuild: ocd image rebuild <image>"
}

@test "image rebuild refuses a missing image and an image ocd did not build" {
    mock_image node:20
    run_ocd image rebuild nope
    assert_failure
    assert_output_contains "image 'nope' not found"
    run_ocd image rebuild node:20
    assert_failure
    assert_output_contains "'node:20' is not an ocd image"
    refute_called docker build
    refute_called docker pull
}

@test "image rebuild of the project's missing image hints setup" {
    write_settings
    make_project_data
    run_ocd image rebuild
    assert_failure
    assert_output_contains "image 'ocd-img' not found; run 'ocd setup' to choose or build another image"
}

@test "image rebuild uses a base built locally as it is, without pulling" {
    mock_image llm-control
    echo llm-control > "$MOCK_DIR/built_bases"
    mock_ocd_image ocd-x claude llm-control
    run_ocd image rebuild ocd-x
    assert_success
    assert_output_contains "base image 'llm-control' was not pulled from a registry under that name: using it as it is"
    refute_called docker pull
    last_call docker build
    assert_args -t ocd-x --build-arg BASE=llm-control
    assert_args --no-cache "$OCD_ROOT/claude"
}

@test "image rebuild does not pull a base tagged locally from a pulled image" {
    mock_image my-debian
    mkdir -p "$MOCK_DIR/pull_identity"
    echo docker.io/library/debian > "$MOCK_DIR/pull_identity/my-debian_latest"
    mock_ocd_image ocd-x claude my-debian
    run_ocd image rebuild ocd-x
    assert_success
    assert_output_contains "base image 'my-debian' was not pulled from a registry under that name"
    refute_called docker pull
    assert_called docker build
}

@test "image rebuild pulls a base that was pulled, and one that is missing locally" {
    mock_image debian:stable
    mock_ocd_image ocd-x
    run_ocd image rebuild ocd-x
    assert_success
    assert_called docker pull debian:stable
    mock_ocd_image ocd-y claude alpine:3
    run_ocd image rebuild ocd-y
    assert_success
    assert_called docker pull alpine:3
}

@test "image rebuild stops on a docker that can't tell where the base came from" {
    mock_image debian:stable
    touch "$MOCK_DIR/no_identity"
    mock_ocd_image ocd-x
    run_ocd image rebuild ocd-x
    assert_failure
    assert_output_contains "can't read where base image 'debian:stable' came from (.Identity in 'docker image inspect'); ocd image rebuild needs a newer Docker"
    refute_called docker pull
    refute_called docker build
}

@test "image rebuild refuses a base that is an ocd image now" {
    # Built on my-base, which was then tagged to an ocd image.
    mock_ocd_image ocd-x opencode my-base
    mock_ocd_image my-base claude alpine:3
    run_ocd image rebuild ocd-x
    assert_failure
    assert_output_contains "base image 'my-base' of 'ocd-x' is an ocd image (or built FROM one) now; ocd installs the agent on a base image: tag the base image as 'my-base' again, or build a new one with 'ocd image build'"
    refute_called docker pull
    refute_called docker build
}

@test "image rebuild stops when pulling the base image fails" {
    mock_ocd_image ocd-x
    echo debian:stable > "$MOCK_DIR/pull_fail"
    run_ocd image rebuild ocd-x
    assert_failure
    assert_output_contains "failed to pull base image 'debian:stable'"
    refute_called docker build
}

@test "image rebuild installs the packages from the label again" {
    mock_ocd_image ocd-x opencode debian:stable "shellcheck jq"
    run_ocd image rebuild ocd-x
    assert_success
    refute_output_contains "extra packages:"
    last_call docker build
    assert_args --label "ocd.packages=shellcheck jq" --build-arg "OCD_PACKAGES=shellcheck jq"
    assert_args --label ocd.image=ocd-x:latest
}

@test "image rebuild --packages replaces the packages, also as --packages=, and \"\" clears them" {
    mock_ocd_image ocd-x opencode debian:stable shellcheck
    run_ocd image rebuild --packages "jq  shellcheck" ocd-x
    assert_success
    assert_output_contains "extra packages: 'shellcheck' -> 'jq shellcheck'"
    last_call docker build
    assert_args --label "ocd.packages=jq shellcheck"

    run_ocd image rebuild ocd-x --packages=
    assert_success
    assert_output_contains "extra packages: 'jq shellcheck' -> 'none'"
    last_call docker build
    assert_args --label ocd.packages= --build-arg OCD_PACKAGES=
}

@test "image rebuild --packages works for the project's image, before --" {
    ready_project
    run_ocd image rebuild --packages shellcheck -- --progress plain
    assert_success
    last_call docker build
    assert_args -t ocd-img
    assert_args --label ocd.packages=shellcheck
    assert_args --no-cache --progress plain
}

@test "image rebuild refuses packages that are not package names, and --packages without a list" {
    mock_ocd_image ocd-x
    run_ocd image rebuild ocd-x --packages 'jq;id'
    assert_failure
    assert_output_contains "'jq;id' is not a list of package names"
    run_ocd image rebuild ocd-x --packages
    assert_failure
    assert_output_contains "--packages needs a value"
    refute_called docker build
}

@test "image rebuild refuses an image built FROM another ocd image" {
    # Built by your own Dockerfile FROM ocd-x: it inherited ocd-x's labels.
    mock_ocd_image my-ocd opencode debian:stable '' ocd-x:latest
    run_ocd image rebuild my-ocd
    assert_failure
    assert_output_contains "'my-ocd' is not the image ocd built: its labels come from 'ocd-x'"
    assert_output_contains "Rebuild 'ocd-x' with ocd, then 'my-ocd' with your own Dockerfile"
    refute_called docker pull
    refute_called docker build
}

@test "an image without the ocd.image label is not an ocd image" {
    mock_ocd_image ocd-x opencode debian:stable '' -
    run_ocd image rebuild ocd-x
    assert_failure
    assert_output_contains "'ocd-x' is not an ocd image"
    refute_called docker build
}

@test "image rebuild takes one image, and options only after --" {
    run_ocd image rebuild a b
    assert_failure
    assert_output_contains "at most one argument before '--': the image"
    run_ocd image rebuild --no-cache
    assert_failure
    assert_output_contains "arguments for docker build go after '--'"
}

@test "image rebuild shows the docker commands it runs" {
    mock_ocd_image ocd-x
    run_ocd image rebuild ocd-x
    assert_success
    assert_output_contains "ocd: \$ docker pull debian:stable"
    assert_output_contains "ocd: \$ docker build -t ocd-x --build-arg BASE=debian:stable --label ocd.managed=true"
}

# ---- list ----------------------------------------------------------------------

@test "image list shows agent, base, its digest, build date and the number of projects" {
    ready_project
    mock_ocd_image ocd-claude-alpine claude alpine:3
    run --separate-stderr /usr/bin/env PATH="$SANDBOX_BIN" "$OCD_SCRIPT" image list </dev/null
    [ "$status" -eq 0 ] || fail "$output" "$stderr"
    [[ ${lines[0]} =~ ^NAME\ +AGENT\ +BASE\ +BASE-DIGEST\ +BUILT\ +PROJECTS\ +PACKAGES$ ]] || fail "$output"
    [[ $output =~ ocd-img\ +opencode\ +debian:stable\ +sha256:0123456789ab\ +2026-11-20\ +1\ +- ]] || fail "$output"
    [[ $output =~ ocd-claude-alpine\ +claude\ +alpine:3\ +sha256:0123456789ab\ +2026-11-20\ +0\ +- ]] || fail "$output"
}

@test "image list shows docker's error when listing or inspecting the images fails" {
    ready_project
    echo "image ls" > "$MOCK_DIR/fail"
    run_ocd image list
    [ "$status" -eq 1 ]
    assert_output_contains "ocd: docker failed (exit status 1):"
    assert_output_contains "ocd:   Error response from daemon: mock failure of 'image ls'"
    assert_output_contains "ocd: could not list images"
    echo "image inspect" > "$MOCK_DIR/fail"
    run_ocd image list
    [ "$status" -eq 1 ]
    assert_output_contains "ocd:   Error response from daemon: mock failure of 'image inspect'"
    assert_output_contains "ocd: could not inspect the ocd images"
}

@test "image list shows the extra packages" {
    mock_ocd_image ocd-x opencode debian:stable "shellcheck jq"
    run_ocd image list
    assert_success
    [[ $output =~ ocd-x\ +opencode.*\ 0\ +shellcheck\ jq ]] || fail "$output"
}

@test "image list skips images that are not tagged or not ocd's" {
    printf 'id-dangling\t<none>:<none>\n' >> "$MOCK_DIR/ocd_images"
    run_ocd image list
    assert_success
    assert_output_contains "no ocd images; build one with 'ocd image build'"
}

@test "image without a subcommand prints the usage" {
    run_ocd image
    assert_failure
    assert_output_contains "usage:"
    assert_output_contains "ocd image rebuild [<image>] [--packages <list>] [-- args for docker build]"
    run_ocd image frobnicate
    assert_failure
    assert_output_contains "unknown image command 'frobnicate'"
}
