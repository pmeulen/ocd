# DEVELOPMENT

Information for developers of ocd: how the code is structured, the rules it follows and why. The details are in the
code and its comments. This file is intended to help you get started developing on ocd and to help you find your way 
and to explain ocd's design.

## Development setup
Install ocd normally and set it up so that it works for you. That gives you a working configuration in
`$OCD_HOME` (`~/.ocd`). Put ~/.ocd/bin in your PATH and source its completion wrapper so you can use ocd normally.

We recommend you do not put the ocd checkout on your PATH or load the completions from the ocd checkout when using an
agent (ocd) to work on ocd because that would defeat the purpose of ocd.

`bin/ocd` finds its code relative to its own location and keeps its state in `$OCD_HOME` (`~/.ocd`). So when you run
the `ocd` in your checkout by specifying the full path, you run the code from your checkout instead of from `~/.ocd/bin` 
and `~/.ocd/lib`. This way you can easily test changes to ocd, after you have reviewed the changes.

You still need `update.sh` only to test the installer or to update the installed copy. This will install whatever is in
your working tree to ~/.ocd (the default). We recommend you set `$OCD_HOME` to a different directory during testing so
you do not write unwanted changes to your ~/.ocd. 

What is always shared with development are your docker images and containers.

You can use ocd to work on ocd: a suitable base image is `bash:3.2` with the extra packages
`shellcheck parallel`. `AGENTS.md` assumes you are running such a container.

## Development requirements
ocd itself needs only what a Mac with Docker Desktop has: bash 3.2, `docker` and `security`. The tests need python3
but no docker (see [Tests](#tests)); linting needs [ShellCheck](https://www.shellcheck.net) (see [Lint](#lint)).

## Design
ocd is a bash script, run by the bash 3.2 that macOS ships, that builds and manages the docker images and containers
for coding agents. The goal is a sandbox that is convenient enough to use every day; what it protects and what not is
in [SECURITY.md](SECURITY.md).

ocd should stay simple: it calls tools (docker, `security`), keeps some bookkeeping (project data, image labels) and
manipulates strings. When code gets complicated, look for a simpler structure first.

### Code and state
- The **code** is where `bin/ocd` is (`OCD_ROOT`): `bin/`, `lib/`, `completion/`, the agent directories and `docs/`.
  `update.sh` replaces it as a whole.
- The **state** is in `$OCD_HOME`: `config/` (ocd's agent configuration), `projects/` (the data per project), the
  `secrets.*` enable-lists and `VERSION`. `install.sh` creates the configuration once. After that it belongs to the
  user and `update.sh` leaves it alone.

In a default installation both code and state are in `~/.ocd`.

### Code layout
- `bin/ocd` — the help text (its header comment), loads `lib/` and calls `main`.
- `lib/` — everything else, in three layers; calls only go down:
  1. **Building blocks**: `common` (settings, helpers), `settings` (the `.ocd` file and the project's settings
     file), `registry` (the project data in `$OCD_HOME/projects`), `gitdirs` (the `.git` repositories in a project,
     mounted read-only), `secrets`, `image`, `container`, `agents` (everything that differs per agent). Each fills its
     own result globals and takes everything else as arguments, so it works the same for the current project and any
     other one (`prune`, `project list`, `setup`). They never touch `PROJECT_*`.
  2. **The current project**: `project`, built from the building blocks, the only setter of `PROJECT_*`.
  3. **Commands**: `cli` (the command table, argument parsing, help, completion, dispatch) and one
     `cmd_<command>.bash` per command. Commands read `PROJECT_*`, never set it. `ocd setup` creates a project rather
     than using one, so it keeps its own values until it writes the settings and `.ocd`.
- `<agent>/` (`opencode/`, `claude/`, `codex/`) — the agent's Dockerfile (also the build context) and its default
  configuration (`*.dist`; codex's `config.toml` goes into the image).
- `completion/` — the bash and zsh wrappers around `ocd __complete`.
- `install.sh`, `update.sh` — install or update ocd in `~/.ocd`.
- `README.md`, `GETTING_STARTED.md`, `MANUAL.md`, `SECURITY.md` — user documentation, also installed for the
  notes of `ocd setup`.
- `tests/` — the test suite; `dev/` — development tools; `TODO.md` — known issues. Not installed.

The `lib/` files only define constants and functions, so tests can source them and call functions directly.
`dev/globals-map` checks that only `lib/project.bash` and the commands read `PROJECT_*`.

### Concepts
- **Project**: a directory with a `.ocd` file, written by `ocd setup`. Exactly that directory is mounted, at the same
  path, and is the working directory in the container.
- **Project data**: the random id in `.ocd` names `$OCD_HOME/projects/<id>`, with the project's settings (image and
  container) and the agent's sessions and history. `.ocd` holds nothing but the id: the agent can write it, and the
  image decides the agent and so the secrets that are passed in. The data records which directory it belongs to,
  which is how ocd tells a moved project from a copied one. The data is outside the project, so it can't end up in
  git or a build context.
- **Image**: an agent installed on top of a base image. Its labels are the only record of how it was built: docker is
  the database. A project's settings only name the image, so projects can share one. Build only creates new names and
  rebuild only rebuilds from an image's own labels, so a name never gets two recipes. The agent is installed at build
  time, so rebuild is also how it is updated.
- **Container**: one per project, `docker run --rm`, gone when the agent exits. Its `ocd.project` label is how ocd
  recognises the project's own container.
- **Agent**: opencode, claude or codex, read from the image's labels.
- **Secrets**: API keys in the keychain, enabled per agent. Only those in `OCD_SECRET_DEFS` exist for ocd.

Everything ocd creates carries the label `ocd.managed=true`, so `ocd prune` finds it without a list of its own.

### Everything in the project is untrusted
The agent can write every file in the project directory, so ocd never trusts what it reads there. `.ocd` holds only
the id; it is parsed, not sourced, and validated (`read_settings`). ocd never creates a data directory for an id it
read from `.ocd`, only for one it generated itself. Where only the user can decide, ocd asks, and the default answer is
the safe one.

When code reads from the project, check:
- **Should it be in the project at all?** A setting there is the agent's choice. Keep it in the project data
  instead, as the image and container name are.
- **Is it ours, not just well-formed?** A valid value can point at someone else's resource: a container is only
  started, stopped or entered for the id in `.ocd` when its data records this directory, or after the user answered
  "moved" (`claim_project_data`, `require_own_data`), and only if it has this project's `ocd.project` label
  (`container_owner`).
- **Paths are untrusted, not only contents.** Any file in the project can be a symlink: `read_settings` refuses a
  symlinked `.ocd`, and `.ocd` is written by renaming a temp file over it.
- **Check at the point every caller passes through**, so a new caller is covered too.
- **Keep values out of argv when they are secret or could be read as options.** Secrets go to `docker run` as bare
  `-e NAME`; the image name (from the settings or `OCD_IMAGE`) is validated so it can't start with `-`.
- **Think about what a mount exposes.** `check_project` refuses `$HOME` and every directory above
  it, `$OCD_HOME` with everything in it and above it, and the hidden directories and `~/Library` in `$HOME` with
  everything in them. A mount source found in the project must not be a symlink: docker resolves it on the Mac
  (`find_git_dirs` refuses a symlinked `.git`).
- **Compare paths as they are on disk.** macOS filesystems are usually case-insensitive, and bash's `pwd -P` keeps
  the casing that was typed: `/users/me` is the home directory, but doesn't compare equal to `/Users/me`. Resolve a
  directory with `physical_dir` before comparing it or recording it.

Only the project directory and its own project data are mounted read-write; every `.git` in the project is mounted
read-only over it this prevent malicious software in the container from modifying the project's git history or adding
malicious git configuration like git hooks that exploit the host when git used with that git repository.

### Agents
Everything that differs per agent is a set of `<agent>_*` functions in `lib/agents.bash`, called through `agent_call`
(the list is at the top of that file). The differences come from how the agents work: opencode only reads its
configuration, so ocd's copy is shared and mounted read-only; claude rewrites files next to its settings, so each
project gets its own copy of the templates. codex rewrites its configuration too, so each project has its own; what
the container needs is built into the image (`/etc/codex/config.toml`), so it has no configuration in `OCD_HOME`.

Adding an agent touches `OCD_AGENTS` and its functions in `lib/agents.bash`, an `<agent>/` directory with its
Dockerfile, and the agents column of `OCD_SECRET_DEFS`. A unit test checks that every agent has every function and a
Dockerfile. All Dockerfiles install the same packages, so a project can switch agent without changing its base image.

### Command line and output
Everything before the first `--` is for ocd, everything after it goes untouched to the agent, bash or
`docker build`. ocd never `cd`s into the project, so relative paths after `--` keep their meaning.

Every command is a row of `CLI_COMMANDS` in `lib/cli.bash`: its words, a spec of its arguments and a description. The
parser, the error messages, the help and shell completion are all made from that spec, so they can't disagree. Adding
a command is a row and a `cmd_*` function. Options are either `--name=kind` (with a value) or `--name` (a flag). Each argument kind has a check (`cli_check_<kind>`) and a completion
(`cli_complete_<kind>`); a test checks both exist. Completion must be quick and quiet: no errors, nothing when docker is
down.

Data goes to stdout (`help`, `status`, the `list` commands); everything else goes to stderr through `log`, `warn` and
`die`. Every docker and `security` call, and every `mkdir`, `cp` and `rm` of the user's files, runs through one of the
`run_*` helpers in `lib/common.bash`, which show the command first (secrets are never in it: they go to docker as a
bare `-e NAME`): nothing happens without
the user seeing it. Which helper depends on what a failure means:
- `run_checked`: a failure is an error; the caller dies with what it was trying to do.
- `run_quiet` / `run_noerr`: a failure is an expected answer (e.g. inspecting an image that may not exist). Use
  `run_expect <status>` when the tool has an exit status for that answer, so other failures are still errors. Docker
  exits 1 for everything, which is why `require_docker` checks up front that the daemon is reachable.
- `run_cmd` / `exec_cmd`: the output goes to the terminal as it runs (pull, build, run).

Questions are only asked on a terminal (`require_tty`). With `ocd -v`, `die` also prints the stack.

### Bash 3.2
ocd runs with `set -euo pipefail` on macOS's bash 3.2: no associative arrays or namerefs, and
`${a[@]+"${a[@]}"}` to expand an array that may be empty. So functions return values in globals.

A failure the caller may want to handle is returned, not a `die`: return 1 with the reason in a global and let the
caller decide (e.g. `read_settings` and `SETTINGS_ERROR`). A subshell to contain a `die` would also contain the
function's results.

Global names say what kind of global it is:
- `OCD_*` and `DEFAULT_*` are settings: constants, the environment, or the command line as `lib/cli.bash` parses it.
  Commands only read them.
- A result global is `<FAMILY>_<FIELD>`. A family describes one thing and is set by one setter (with its helpers) in
  one lib, e.g. `IMG_*` (one image, `image_info`), `DATA_*` (project data), `PROJECT_*` (the current project). Pick
  family names that can't be mixed up (not `STATUS_*` next to `STATE_*`).

Because results travel in globals, call order matters, and the code states it:
- A function that sets globals names them in a `# Sets:` line and assigns all of them at entry, so a failure never
  leaves an earlier call's values behind.
- A function that reads a global set by another, unrelated function starts with `requires_globals <name>...`, which
  dies on a wrong call order, also in the tests (which don't run with `set -u`).

`dev/globals-map` checks these conventions; `dev/globals-map --map` shows who sets and reads each global. Run it when
moving functions between libs.

## Checks
`dev/check` runs [ShellCheck](#lint), `dev/globals-map` and the [tests](#tests), all three even when one fails, and
exits 1 if any did. Its arguments go to `tests/run`. Run it before every commit.

GitHub Actions runs `dev/check` on macOS for pushes to `main` and `dev` and for pull requests, with `/bin/bash` 3.2
and the BSD tools: what an agent container (busybox) can't check. The runners have no Docker, so the Dockerfiles are
not built.

## Tests
The tests use [bats-core](https://github.com/bats-core/bats-core), included in `tests/bats`. `docker`, `security` and
`sleep` are mocks (`tests/mocks`) that simulate images, containers and the keychain and log their arguments to
`$MOCK_DIR/calls`; tests check what ocd did through that log. `date` is a mock with a fixed clock, so the age of the
mock images doesn't depend on the day the tests run. `pwd` is a mock that stands in for a case-insensitive
filesystem: it maps a directory to another spelling (`typed_as` in `tests/project.bats`). Every test runs in its own sandbox (`setup_sandbox` in
`tests/test_helper.bash`) with its own `HOME`, `OCD_HOME`, project and a PATH with only the mocks and a few real
tools. Interactive flows run on a pseudo terminal with `run_ocd_tty`, which types the given input.

- `tests/run` — all tests; `tests/run tests/run.bats` — one file; `tests/run -f secret` — names matching "secret"
- `tests/run -j 1` — one at a time

With GNU parallel installed, `tests/run` runs tests in parallel, so a test must only write to its own sandbox.
The tests complete much faster in parallel, so installing it is highly recommended.

To test with the macOS bash when a newer one comes first on PATH: `PATH=/bin:/usr/bin:$PATH tests/run`.

`tests/unit.bats` calls `lib/` functions directly; the other files mostly run `bin/ocd`; `tests/installer.bats` runs
the installer on a copy of the checkout. Tests named "KNOWN ISSUE" describe desired behaviour and are skipped until
fixed.

Bats fails a test on a failing command as `set -e` would, so it misses a failing `! cmd`, a failure before the last
`&&` of a list, and on bash 3.2 a failing `[[ ]]` or `(( ))`: end such an assertion with `|| fail "<message>"` (see
`fail` in `tests/test_helper.bash`).

## Lint
```sh
shellcheck -s bash -x bin/ocd lib/*.bash completion/ocd.bash install.sh update.sh tests/mocks/* tests/test_helper.bash \
    tests/*.bats tests/run dev/check
```

`dev/check` runs this; add a new shell script to the list there. Keep the code clean. Fix every `shellcheck` finding.

ShellCheck checks each file on its own, but the `lib/` files share globals, so a setting read in another lib can look
unused (SC2034) or unassigned (SC2153). Suppress such a false positive for that one command, with the reason:

```sh
# shellcheck disable=SC2034 # read by locate_project (lib/project.bash)
OCD_PROJECT_ARG=
```

A directive before a `{ ... }` group covers the group; one before the first command of a file covers the whole file,
so don't put one there by accident. Prefer rewriting the code when that makes it clearer, e.g.
`{ [ a ] && [ b ]; } || die ...` instead of `[ a ] && [ b ] || die ...` (SC2015).

ShellCheck reads a `.bats` file as one script whose tests run in order, but bats runs each test on its own, after
`setup`. So a variable that one test changes and another reads (SC2030, SC2031), and a function such as `is_tty` that a
later test defines again (SC2329), are false positives. A `.bats` file that has them disables these three for the
whole file, in a directive above `load test_helper`.
