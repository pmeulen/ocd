# ocd manual

The reference for all ocd commands, their options, and the things they work on: projects, images, secrets and
agent data. New to ocd? Start with [GETTING_STARTED.md](GETTING_STARTED.md). For what the agent can and can't
reach, see [SECURITY.md](SECURITY.md).

- [Projects](#projects)
- [Commands](#commands)
- [Secrets (API keys)](#secrets-api-keys)
- [Agent configuration](#agent-configuration)
- [Project data](#project-data)
- [Images](#images)
- [Base image requirements](#base-image-requirements)
- [Output and debugging](#output-and-debugging)

## Projects

`ocd` works on a project directory on your host, i.e. where the files that you want the agent to work on are located.
This directory is mounted read-write in the Docker container where the agent runs. Every project command takes the
project directory as an optional argument, and defaults to the current directory. E.g. `ocd run ~/workspace/myproject`,
or `cd ~/workspace/myproject; ocd run`.

Exactly that directory is mounted, nothing above it. `ocd` refuses your home directory and anything
above it as a project directory, so that you can't give an agent access to all your files by mistake. It also refuses
ocd's own folder (`OCD_HOME`), and the hidden directories in your home directory (such as `~/.ssh` and `~/.config`) and
`~/Library`, with everything in them: that is where tools and apps keep their settings and credentials.

The agent can change every file in the project directory, also files that your Mac runs later, like build scripts and
git hooks. Review its changes before you run the project's code on your Mac (see
[SECURITY.md](SECURITY.md#what-ocd-does-not-protect)).

### Git repositories

Git runs commands from a repository's configuration and hooks, also on `git status` and from a shell prompt that
shows the git status. This would allow any malicious software in the container to add a malicious git configuration like
git hooks that exploit your Mac (the host os) when git used with that git repository.

To prevent this, ocd mounts every `.git` in the project read-only (directories and files, also in subdirectories such as `node_modules`), whenever it starts a container (`ocd run`, `ocd shell` without a running container). It lists these
repositories as it starts. And you can use `ocd status` to list them, and also which ones are new since the last run.

Unexpected new git repositories in your project are a security red flag. 

- **Commit on your Mac.** In the container, git can show the history and changes (`git status`, `diff`, `log`,
  `show`, `blame`), but it can't commit, stage, stash, check out, create branches, fetch or pull: that fails with
  "Read-only file system", for the agent and in `ocd shell` alike. Agents will try; your project's `AGENTS.md` or
  `CLAUDE.md` can tell them not to commit. For the same reason Codex's managed worktrees (`codex --worktree`, or
  when you ask Codex for a new worktree) don't work: `git worktree add` writes in `.git`.
- **Set up repositories on your Mac**, e.g. `git init` or `git clone` in the project, and then restart ocd. A
  repository created in the container stays writable until the next start.
- **New repositories are marked.** ocd keeps the list of the repositories at the last start (in the
  [project data](#project-data)). At the next start, and in `ocd status`, it marks the ones that are new since then,
  because the agent may have created them: check their `.git/config` and `.git/hooks` with `cat` or `less` before you
  use git there on your Mac.
- **Refused paths.** ocd doesn't start a container when it can't mount a `.git` read-only as it is: a `.git` that is
  a symlink, a `.git` file whose `gitdir:` points to another directory in the project, and paths with `:`, `,` or a
  control character. The error names the path; rename or remove it on your Mac.

What this doesn't cover is in [SECURITY.md](SECURITY.md#what-ocd-does-not-protect).

### The `.ocd` file

`ocd setup` gives each project a random project id, and writes it to a file named `.ocd` in your project directory:
`id=<project id>`. That is all `.ocd` holds. Add `.ocd` to your `.gitignore`: the id is the key to the project's
settings and agent data (see [Project data](#project-data)).

The project's settings are in its project data, `$OCD_HOME/projects/<id>/settings`, where the agent can't change them
(see [SECURITY.md](SECURITY.md#the-ocd-file)):
- `image=<image name>`: the ocd image the project runs (see [Images](#images)).
- `container=<container name>`: the name of the project's docker container.

`ocd status` shows them, and `ocd setup` changes them.

A `.ocd` written by an earlier version of ocd also holds `image=` and `container=`, and ocd refuses it. To keep the
project's history, remove those two lines and run `ocd setup`: it keeps the id and asks for the settings again.

## Commands

`ocd help` lists the commands. `list` can be shortened to `ls`.

The project commands take the project directory as an optional argument (`<dir>`) and default to the current
directory.

### ocd status

`ocd`, `ocd status [<dir>]`

`ocd` without a command shows the status of the project in the current directory and the command to run next.

`ocd status` shows whether the project is set up, its image (agent, base image and build date) and whether its
container is running. It also shows when the container name is taken by another container. When the image is more
than 14 days old, it reminds you to rebuild it (see [Keeping images up to date](#keeping-images-up-to-date)).

When the project has git repositories, it shows how many, and the ones that are new since the container last started
(see [Git repositories](#git-repositories)). It doesn't update the list: only starting a container does.

### ocd setup

`ocd setup [<dir>]`

Creates or changes the project's settings and its `.ocd` (see [The .ocd file](#the-ocd-file)). It asks you a few
questions, all of which have suitable defaults. When the project is already set up, its current settings are the
defaults.

`ocd run` in a directory without a `.ocd` file stops with a hint to run `ocd setup` first.

The questions:
1. **Image to run**: setup lists the ocd images, with their agent, base image, build date and how many projects use
   them. Choose one, or choose "build a new image" (see [`ocd image build`](#ocd-image-build)). Projects can share an
   image. When there are no ocd images yet, setup goes straight to building one.
2. **Container name to start**: the name of the docker container to start. Defaults to `ocd-<agent>-<project>`
   (e.g. `ocd-claude-myproject`), where `<project>` is the name of the project directory.
   The container name must be unique for each project: setup asks for another name when another project already uses
   it. ocd requires at least 3 characters, to catch a typo.

After accepting to "Use these settings", setup builds the new image (if you chose to build one) and then writes the
settings and `.ocd`. When the build fails, or you don't accept, the settings are not changed. Only a copied project
has its new id written to `.ocd` already, right after you answered "copied" (see
[Moved and copied projects](#moved-and-copied-projects)).

At the end setup gives you agent specific instructions for setting up its API key (see
[Secrets](#secrets-api-keys)). That is a one time setup: all your other projects that use the same agent use the
same key.

You can always run `ocd setup` again to choose another image or container name. If you want to start clean, remove
the `.ocd` file in your project and run `ocd setup` again. The project then gets a new id, and the agent data of the
old id shows up in `ocd prune` (see [Project data](#project-data)).

When the project's data records another directory than this one, setup first asks whether the project was moved or
copied (see [Moved and copied projects](#moved-and-copied-projects)).

### ocd run

`ocd run [<dir>] [-- <agent options>]`

Starts the agent in the project's container. The options after `--` are passed to the agent, e.g.:
- opencode: `ocd run -- --continue`
- claude: `ocd run -- --resume`
- codex: `ocd run -- resume`
- with a project directory: `ocd run ~/workspace/myproject -- --resume`

When `ocd run` finds the project's container already running, it asks whether to stop it and start a new one. The
default is no, because docker can't tell whether that container is a live session in another terminal.

Every `.git` in the project is mounted read-only: you commit on your Mac (see [Git repositories](#git-repositories)).

The container gets your Mac's timezone in `TZ`, so the agent and its tools show local times: your `TZ` when you have
set it, otherwise the system timezone (`/etc/localtime`, e.g. `Europe/Amsterdam`). This tells the agent the timezone
you are in.

`OCD_IMAGE=<image> ocd run` runs another ocd image than the one in the project's settings, for one run. The agent is the
one in that image. `OCD_IMAGE` must name an ocd image, or an image built `FROM` one: that inherits the labels.

When the image is more than 14 days old, `ocd run`, `ocd shell` and `ocd status` remind you to rebuild it, and say
how (see [Keeping images up to date](#keeping-images-up-to-date)).

### ocd shell

`ocd shell [<dir>] [--root] [--privileged] [-- <bash options>]`

Opens a bash shell in the project's container. When the container is already running (e.g. the agent runs in another
terminal), the shell is opened in that container. The options after `--` are passed to `bash`, e.g.
`ocd shell -- -c "ls -l"` runs `ls -l` in the container. A new container gets its `.git` mounts as with `ocd run`
(see [Git repositories](#git-repositories)); in the running one, the mounts it started with.

`--root` opens the shell as root, in the running container (start it first with `ocd run` or `ocd shell` in another
terminal), e.g. to install a package for the agent to use, or to look into a problem. What you change is gone when
the container stops; to keep a package, add it to the image (see [Extra packages](#extra-packages)).

Like everything in the container, this root has no Linux capabilities. It can change the files that root owns, which
is enough for `apk add` and `dnf install`. `apt-get` needs `-o APT::Sandbox::User=root`, because it otherwise
switches to its own user to download. Root can't change a file's owner to another user, trace processes
(`strace`, `gdb`) or read the agent's private files. `--privileged` (only with `--root`) gives the shell every
capability. Read [SECURITY.md](SECURITY.md#what-ocd-does-not-protect) before you use either.

### ocd stop

`ocd stop [<dir>]`

Stops the project's container. Use this when a terminal hung or was closed while the agent was running: the container
keeps running without it. It also ends the `ocd shell` sessions in the container.

ocd only stops, removes or opens a shell in a container whose labels say it is this project's (see
[Project data](#project-data)).

### ocd image list

Lists the ocd images: their agent, base image and its digest, build date, how many projects use them, and their
extra packages.

### ocd image build

`ocd image build [-- <docker build options>]`

Builds a new ocd image. It asks:
1. **Coding agent**: opencode (1), Claude Code (2) or Codex (3). This is the agent that `ocd` installs in the image.
   Defaults to opencode.
2. **Base image to build on**: the image that the new image is based on (`FROM <base image>`). Defaults to
   `debian:stable`. Choose a base image that has the development tools that the agent needs for your projects (see
   [Base image requirements](#base-image-requirements)). ocd offers to pull it when it is not available locally. Using
   an ocd image as the base image is not allowed.
3. **Extra packages**: packages to install in the image besides the agent's tools, e.g. `shellcheck jq`. Use the
   names of the base image's package manager (apt, apk or dnf); a version or repository works as that package manager
   takes it (`jq=1.7.1-3`, `foo@edge`). Defaults to none. See [Extra packages](#extra-packages).
4. **Name of the new image**: defaults to `ocd-<agent>-<base image>`, e.g.
   `ocd-opencode-debian-stable` for opencode on `debian:stable`, with `-2`, `-3`, ... added when that name is taken.
   Docker requires the name in lowercase (a tag after `:` may have uppercase). The name must be new: ocd never builds over an existing image, which could be used by other projects, or not be
   ocd's at all. When an image with the same agent and base image already exists, ocd says so; you can use that one,
   or build another. Use `ocd image rebuild` to rebuild an image.

`ocd setup` asks the same questions when you choose to build a new image.

The options after `--` are passed to `docker build`.

### ocd image rebuild

`ocd image rebuild [<image>] [--packages <list>] [-- <docker build options>]`

Pulls the image's base image, then rebuilds the image without the build cache, with the same agent, base image and
extra packages. Use this to get a new version of the agent, or the updates of the base image. It changes the image for
every project that uses it; it tells you how many that are.

A base image you built or tagged yourself (one that was not pulled from a registry under its name) is not pulled: the
rebuild uses it as it is, so rebuild that base first to update it. ocd tells the two apart by where Docker says the
image came from (`.Identity` in `docker image inspect`).

- Without `<image>` it rebuilds the image of the project in the current directory.
- `--packages "shellcheck jq"` replaces the image's extra packages (`--packages ""` removes them).
- The options after `--` are passed to `docker build`, e.g.
  `ocd image rebuild ocd-opencode-debian-stable -- --progress plain`.

### ocd project list

Lists the projects ocd has agent data for, with their status, image and path (see [Project data](#project-data)).

### ocd prune

Removes orphaned project data, unused ocd images and stray containers, after asking (see
[Project data](#project-data)).

### ocd secret

Manages the API keys that are passed to the agent: `ocd secret list`, `add`, `rm`, `enable` and `disable`. See
[Secrets (API keys)](#secrets-api-keys).

### Passing arguments through

Everything before the first `--` must be an ocd command and its options. Everything after `--` is passed on untouched
to the underlying tool, when the ocd command supports this: `ocd run` (the agent), `ocd shell` (bash),
`ocd image build` and `ocd image rebuild` (docker build).

## Secrets (API keys)

API keys are stored in the macOS login keychain (service `ocd`), and `ocd` passes them into the container as
environment variables on every run. Every agent has its own enable-list, `$OCD_HOME/secrets.opencode`,
`$OCD_HOME/secrets.claude` and `$OCD_HOME/secrets.codex`, so a key enabled for one agent never reaches another: a
project's agent is the agent of its image, which only `ocd setup` changes. The keychain items are shared:
`ANTHROPIC_API_KEY` is one item, whether you enable it for opencode, claude or both.

The agent can read the keys you enable for it, so only enable the keys it needs, and prefer keys you can revoke
without affecting anything else (see [SECURITY.md](SECURITY.md#api-keys)). Use `ocd secret` for API keys; do not add
them to the files in `~/.ocd`.

Storing a key and choosing the agents that get it are separate steps:

- `ocd secret add OPENCODE_API_KEY` — the `security` tool prompts for the value twice (not echoed). ocd stores it in
  the keychain as `ocd/opencode-api-key` (shown in Keychain Access as "ocd OPENCODE_API_KEY"), and enables it for every
  agent that supports the variable. One exception: it doesn't enable `ANTHROPIC_API_KEY` or `CLAUDE_CODE_OAUTH_TOKEN`
  for claude while the other one is enabled there (see [Claude Code](#claude-code)).
- `ocd secret rm OPENCODE_API_KEY` — asks first (the value can't be recovered), then disables the variable for every
  agent and deletes its keychain item.
- `ocd secret enable OPENCODE_API_KEY` / `ocd secret disable OPENCODE_API_KEY` — add the variable to, or remove it
  from, the enable-list of one agent; the keychain item stays. They work on the agent of the project in the current
  directory. Outside a project, or for another agent, add `--agent opencode`, `--agent claude` or `--agent codex`
  after `enable` or `disable`.
- `ocd secret list` — lists the environment variables ocd supports (the hardcoded `OCD_SECRET_DEFS` map in
  `lib/secrets.bash`), the keychain item each one maps to, whether it is stored, whether each agent has it enabled
  (`-` when the agent doesn't support it), and what it is for.

### OpenCode

For OpenCode's own models (`opencode/*` and `opencode-go/*`) use `OPENCODE_API_KEY` and set it to the Opencode console
service-account key (oc_sk_...) you can create at https://opencode.ai/console

On a fresh install (empty credential database, as inside the container) the `OPENCODE_API_KEY` env var alone is enough.
Other keys are untested.

### Claude Code

Claude Code needs one of these:

- **Claude Pro/Max subscription** (recommended): run `claude setup-token` once, on your Mac or in `ocd shell` of a
  claude project. It logs you in with your browser and prints a token (sk-ant-oat...) that is valid for a year. Store
  it with `ocd secret add CLAUDE_CODE_OAUTH_TOKEN`. Every claude project then uses your subscription without logging
  in: the first start of a project only asks whether you trust the folder.
- **API billing**: `ocd secret add ANTHROPIC_API_KEY` with a key (sk-ant-api...) from https://console.anthropic.com.
  Claude asks once per project whether to use the key. The key is enabled for opencode too; to keep it for one agent:
  `ocd secret disable --agent opencode ANTHROPIC_API_KEY`.

When both are enabled Claude uses `ANTHROPIC_API_KEY`, so you pay per use instead of using your subscription. That is
why `ocd secret add` doesn't enable one of them for claude while the other is enabled; switch with
`ocd secret disable --agent claude <VAR>` and `ocd secret enable --agent claude <VAR>`. ocd warns when both are enabled.

Without either, `/login` inside the container works too, but the login is stored in that project's data only: you'd
have to log in for every project.

### Codex

Codex keeps its login in the project's data (`auth.json` in its `~/.codex`, see [Project data](#project-data)), so you
sign in once per project. The first `ocd run` of a codex project shows Codex's sign-in screen:

- **ChatGPT plan**: choose **Sign in with Device Code**, open the link on your Mac and enter the code. Turn on device
  code login in your ChatGPT security settings first (for a workspace, an admin must enable this). The browser sign-in
  ("Sign in with ChatGPT") doesn't work: its callback listens on `localhost` inside the container, which your Mac's
  browser can't reach. Codex keeps the login fresh as you use it.
- **API billing**: `ocd secret add OPENAI_API_KEY` with a key from https://platform.openai.com. Codex offers it on its
  sign-in screen ("Detected OPENAI_API_KEY"); when you accept it, Codex stores the key in the project's data. A new
  key in the keychain therefore only reaches a project after you sign out in Codex (`/logout`) and in again. The key
  is enabled for opencode too; to keep it for one agent: `ocd secret disable --agent opencode OPENAI_API_KEY`.

There is no way to sign in once for all codex projects, as `CLAUDE_CODE_OAUTH_TOKEN` does for claude: Codex replaces
its refresh token every time it refreshes the login, so copies of one login in several projects sign each other out,
and one login that every project can write would let the agent of one project replace it for all of them.

## Agent configuration

All agent configuration is stored under `~/.ocd` (`OCD_HOME`).

A project's session data and the configuration that the agent writes is stored under `~/.ocd/projects/<project-id>`, so
this is isolated per project (see [Project data](#project-data)).

opencode and claude use the configuration from `~/.ocd/config/<opencode|claude>` that was created by `install.sh`. You
can change this configuration by editing the files in `~/.ocd/config/<opencode|claude>`; ocd and `update.sh` never
change them. Codex has no configuration in `~/.ocd`. How the configuration is used depends on the agent:
  - **opencode**'s configuration is mounted read-only in all opencode containers, so changes to `~/.ocd/config/opencode`
    are seen by all opencode projects, and the agent can't change them.
  - **claude**'s configuration in `~/.ocd/config/claude` is a set of templates. Each claude project gets its own copy,
    made the first time the project is set up for claude, and that copy is mounted read-write in the container. This is
    because the claude agent stores project specific configuration in its `claude.json` and `settings.json`. Changes to
    the templates are only seen by projects that are set up after the change.
  - **codex** writes needs to write to its configuration, so each codex project has its own, mounted read-write, 
    starting empty. What running in an ocd container needs is built into the codex image (see [Codex configuration](#codex-configuration)).

### OpenCode configuration

`ocd` has its own opencode configuration in `~/.ocd/config/opencode` (`$OCD_HOME/config/opencode`), mounted read-only
into opencode containers. `install.sh` creates it from the opencode config on the system in `~/.config/opencode` if it
exists and from its included .dist files otherwise.

The opencode configuration contains:
- `cli.json` and `opencode.jsonc`: copied from your own `~/.config/opencode` when they are there, otherwise from
  `opencode/*.dist`. The `cli.json.dist` sets the theme to `system`, which makes opencode work in the OSX Terminal.
- `opencode.json`: copied from your own `~/.config/opencode` when it is there. opencode reads both `opencode.json` and
  `opencode.jsonc`; when both set the same key, `opencode.jsonc` wins.
- `service.json`: always created from `opencode/service.json.dist`, with a new random password. This password is used
  between the opencode service and client running in the container.

After installation `~/.ocd/config/opencode` is an independent copy.

### Claude Code configuration

Claude Code keeps all its state in one directory (`CLAUDE_CONFIG_DIR`, normally `~/.claude` plus `~/.claude.json`). It
writes there all the time, so unlike opencode, there is no read-only configuration that all containers can share.
Instead every claude project gets its own, writable, directory in its [project data](#project-data), mounted as
`CLAUDE_CONFIG_DIR`.

That directory starts as a copy of the templates in `~/.ocd/config/claude` (`$OCD_HOME/config/claude`):

- `claude.json` becomes the project's `.claude.json`. The default (`claude/claude.json.dist`) only marks the onboarding
  as done, so a new project starts without the theme and login screens. Claude still asks once per project whether
  you trust the folder.
- `settings.json` becomes the project's user settings. The default turns on
  [spell checking](https://code.claude.com/docs/en/interactive-mode#check-spelling-as-you-type) of the prompt with
  British English (`"language": "en_GB"`); the claude image installs aspell for it. Words aspell doesn't know, such as
  "config", stay underlined: aspell's personal word list lives in the container's home directory, which is not kept.
  Put what you want in every new claude project here, e.g. `model`, `permissions` or `env`. See
  https://docs.claude.com/en/docs/claude-code/settings

### Codex configuration

Codex keeps all its state in one directory (`CODEX_HOME`, normally `~/.codex`): `config.toml`, which Codex also writes
itself (the folders you trust, `/model`), the login (`auth.json`), sessions and history. Every codex project gets its
own, writable, directory in its [project data](#project-data), mounted as the container's `~/.codex`. It starts
empty; add your own settings to its `config.toml`, or change them in Codex. See: 
https://developers.openai.com/codex/config-reference

The codex image has Codex's system configuration, `/etc/codex/config.toml` (`codex/config.toml` in ocd). It holds
what running in an ocd container needs:
- `sandbox_mode = "danger-full-access"`: Codex's own sandbox is off. It runs every command in bubblewrap (`bwrap`), 
   which Docker doesn't allow in `ocd` container setup. Making `bwrap` work would mean allowing more access to the
   Linux kernel, so this is a security tradeoff. We chose to keep the container the sandbox. See:
  [SECURITY.md](SECURITY.md#codexs-own-sandbox)). Approvals (`approval_policy`) are Codex's default, which without its sandbox means that Codex 
   runs commands without asking, except a forced `rm`.
- `check_for_update_on_startup = false`: Codex is updated with `ocd image rebuild`.
- `daemon_auto_start = false` (in `[features]`): no background app-server. It would copy Codex into the project data
  and update that copy from the internet.

This is the lowest layer of Codex's configuration: the project's own `~/.codex/config.toml` overrides it.

## Project data

The agent data of a project is kept outside the project, in `$OCD_HOME/projects/<id>`. `<id>` is a random 128-bit id
that `ocd setup` writes to the project's `.ocd`. The id is the key to that data, so keep `.ocd` out of public
repositories. It has a subdirectory per agent:

- opencode: `data/`, `state/` and `cache/`: the opencode database (sessions, prompt history, any API keys added through
  opencode's UI) and its cache.
- claude: `claude/`: Claude Code's whole configuration directory (sessions, history, settings, `/login` credentials),
  created from the templates when the project is set up for claude (see
  [Claude Code configuration](#claude-code-configuration)).
- codex: `codex/`: Codex's whole `CODEX_HOME` (sessions, history, `config.toml`, the login in `auth.json`), see
  [Codex configuration](#codex-configuration).

Next to them, `settings` holds the project's settings (see [The .ocd file](#the-ocd-file)), `path` records the project
directory (see [Moved and copied projects](#moved-and-copied-projects)) and `git-repos` the `.git` paths at the last
start (see [Git repositories](#git-repositories)). None of them is mounted.

### Moved and copied projects

Each project data directory records the path of its project. When you run `ocd run`, `ocd shell` or `ocd setup` in a
project whose recorded path is another directory, ocd first asks whether the project was:
- **moved**: the recorded path is updated and the history stays with the project.
- **copied**: the copy gets a new id with the same settings, and optionally a copy of the history.
- **abort** (the default): nothing changes. Choose this if you don't know where the `.ocd` came from. For example, a
  cloned repository can contain a `.ocd` with an id you committed somewhere else. Answering **moved** would give the
  agent in that repository your other project's history (see [SECURITY.md](SECURITY.md#the-ocd-file)).

Claude Code files its sessions under the path of the project directory. After a move its history is still there, but
`claude --resume` only lists the sessions recorded at the new path. Codex records the folders you trust by their path,
so after a move it asks again.

### Labels and cleaning up

Images and containers created by ocd carry the Docker label `ocd.managed=true`, so `ocd prune` can find them.
Containers also carry `ocd.agent=<agent>` and `ocd.project=<id>`. ocd only stops, removes or opens a shell in a
container whose `ocd.project` is the project's id; `ocd status` shows when the container name is taken by another
container. For the labels of images see [Images](#images).

- `ocd project list` lists the project data directories with their status, image and path. The status is one of:
  - `ok`
  - `missing` (the path is gone)
  - `no-settings` (no `.ocd`)
  - `invalid-settings` (the `.ocd` can't be read)
  - `other-id` (the `.ocd` has another id, e.g. after the project got a new one)
  - `no-path` (no path recorded)
- `ocd prune` removes, after asking:
  - stopped ocd containers. These are rare, since containers run with `--rm`.
  - project data whose status is not `ok`, confirmed one by one.
  - ocd images that no `ok` project uses, and untagged images left behind by rebuilds. Images you built `FROM` an
    ocd image are listed, but not removed.

  A project on a disk that is not mounted shows up as `missing`. Its data looks orphaned and its image looks unused.
  Decline removing the data. A removed image can be built again with `ocd image build`
  (or `ocd setup`).

## Images

An ocd image is a Docker image with ocd's labels: one that ocd built (an agent installed on top of a base image), or
one you built `FROM` such an image (see [Your own Dockerfile](#your-own-dockerfile)). The labels record how ocd built
it, so Docker itself is ocd's record of the images; there is no separate list to get out of date:

| Label | Value |
|---|---|
| `ocd.managed` | `true` |
| `ocd.agent` | the agent in the image: `opencode`, `claude` or `codex` |
| `ocd.base` | the base image as you named it, e.g. `debian:stable` |
| `ocd.base.digest` | the version of the base image it was built on: its repo digest, e.g. `debian@sha256:...`  |
|       | (or its image id when it has none)|
| `ocd.packages` | the extra packages installed in it, space separated (empty for none) |
| `ocd.image` | the name ocd built it as, e.g. `ocd-opencode-debian-stable:latest` |

The build date of the image is Docker's own (`.Created`). There is no date of the base image's version: with Docker
Desktop's containerd image store a pulled multi-platform base image has no creation date, only its digest. Show them
all with `docker image inspect <image> --format '{{json .Config.Labels}}'`, or use `ocd image list` and `ocd status`.

A project's settings only name the image: the agent and the base image are what that image is. Projects that name the
same image share it, so:

- `ocd image build` (and building in `ocd setup`) only creates new images: it refuses a name that already exists.
- `ocd image rebuild` rebuilds an existing ocd image from its own labels: the same agent, the same base image (pulled
  again, so you get its latest version, unless you built or tagged it yourself). It changes the image for every project 
  that uses it.

To use another base image or agent in a project, build a new image (or choose an existing one) with `ocd setup`.

### Getting the tools your project needs

There are three ways, from the simplest to the most flexible:
1. **Choose a base image that has them**, e.g. one with the right version of node, PHP or Python. Or an image provided
   by the project that you're working on. The image can be pulled from a registry or built by you with `docker build`
   (see [Your own base image](#your-own-base-image)), but it can't be an ocd image (see
   [Base image requirements](#base-image-requirements)).
2. **Add extra packages**: distro packages that ocd installs in the image together with the agent (see
   [Extra packages](#extra-packages)).
3. **Write your own Dockerfile `FROM` an ocd image**, for what needs the agent or ocd's setup to be there first (see
   [Your own Dockerfile](#your-own-dockerfile)).

Prefer them in this order. With a base image and extra packages, ocd's Dockerfile builds the last layers of the image,
and a new version of the agent is one `ocd image rebuild`. An image built `FROM` an ocd image is a copy of that image
on the day you built it: every update, also of the agent, takes two builds, ocd's and then yours. For a tool that is
not a distro package, build [your own base image](#your-own-base-image), unless it needs what ocd installs.

### Keeping images up to date

The agent, the base image and the packages in an image are the versions of the day it was built; only a rebuild
updates them. When the image of a project is more than 14 days old, `ocd run`, `ocd shell` and `ocd status` print a
reminder with what to do:
- usually `ocd image rebuild <image>`;
- when you built or tagged the base image yourself, rebuild that base first: ocd can't do that for you.
- for [your own image](#your-own-dockerfile) built `FROM` an ocd image, rebuild that ocd image, then yours (with
  `docker build --no-cache`: a build from the cache keeps the old image and its date).

### Your own base image

For runtimes and tools that are not distro packages (a specific version of node or a JDK, tools installed with curl,
pip or npm), build a base image with them and let ocd install the agent on top:

```sh
docker build -t my-base .
ocd image build        # choose my-base as the base image
```

- Write the Dockerfile `FROM` any image that meets the [base image requirements](#base-image-requirements).
- The agent runs as the user `ocd`, so install where every user can run it (e.g. `/usr/local` or `/opt`, with an
  `ENV PATH=...`), not in root's home. The `ENV` of your base image is kept in the ocd image.
- To update: rebuild your base image, then the ocd image with `ocd image rebuild <image>`. For a new version of the
  agent only the second is needed: ocd doesn't pull a base image you built, it uses it as it is.
- The same base image works for all agents, and outside ocd (e.g. in CI or a devcontainer).

### Extra packages

To add a tools like `shellcheck` or `jq` to an image, give the names of the extra packages that you want to install when 
you build the image. These go directly to the package manager in your image (`apt`, `apk` or `dnf`).

You can replace the list when you rebuild the image: `ocd image rebuild <image> --packages "shellcheck jq"`. That list 
replaces the image's extra packages, so name all of the packages that you want to install. 
`ocd image list` and `ocd status` show what extra packages an image has.

Extra packages are distro packages only. For anything else, see [Your own base image](#your-own-base-image).

### Your own Dockerfile

Write your own Dockerfile `FROM` an ocd image for what needs the agent, the user `ocd` or the tools ocd installs to be
there first: e.g. a plugin or MCP server installed with the agent's own tooling, or files in `/home/ocd`. For anything
else, [your own base image](#your-own-base-image) is easier to keep up to date.

Build it with `docker build`. ocd runs the container as its user `ocd` whatever the last `USER` in your Dockerfile is,
so you can install as root (`USER root`).

- Your image inherits the ocd labels, so it is an ocd image too: `ocd setup` and `ocd image list` list it, and
  `ocd run` uses it like any other (also for one run, with `OCD_IMAGE`).
- Its recipe is your Dockerfile, not the labels, so `ocd image rebuild` refuses it (the inherited `ocd.image` names
  the ocd image it was built from). To update it, rebuild that ocd image, then yours with `docker build --no-cache`.
- `ocd prune` lists it, but doesn't remove it.
- It can't be the base image of another ocd image: the agent is in it already.
- Your Dockerfile runs after ocd's, so it can undo what ocd's set up, such as the ownership of `/home/ocd` or the
  root-owned agent binary (see [SECURITY.md](SECURITY.md)). Change only what you add.

## Base image requirements

The base image can be pulled from a registry, or built by you with `docker build`. It can't be an ocd image, or an
image built `FROM` one: the agent is in it already, and ocd refuses it. Build on the base image of that image instead,
or use the ocd image itself in `ocd setup`.

The base image must have an `apt` (Debian, Ubuntu), `apk` (Alpine Linux) or `dnf` (Fedora, Rocky Linux, AlmaLinux) 
package manager. This is used to install the ocd tools, dependencies and the [extra packages](#extra-packages) you chose.
On Rocky Linux and AlmaLinux, some of the tools are only in EPEL, so ocd enables the EPEL and CRB repositories in the 
image; your extra packages can come from those too. Red Hat's UBI images don't work: they have no EPEL package in 
their repositories, and the minimal ones have `microdnf` instead of `dnf`.

ocd creates its own non-root user `ocd` in the image, so the base image must not have a user or group with that
name already (the build fails with a message saying so).

There are no other requirements. ocd's Dockerfile installs the agent and the tools it relies on (bash, git, curl,
ripgrep, ...), and adds nano (the editor for prompts, see
[GETTING_STARTED.md](GETTING_STARTED.md#writing-prompts-in-an-editor)), python3, aspell (the spell checker for the
prompt, claude images only), tzdata (for the [timezone](#ocd-run)) and the [extra packages](#extra-packages) you chose. 
Choose the base image for the development tools your project needs, e.g. an image with the right version of node, PHP 
or Python.

## Output and debugging

Everything ocd says goes to stderr with a dimmed `ocd: ` prefix. The text after the prefix is in the normal color for
status, questions and info, yellow for warnings and red for errors; the commands ocd runs (`ocd: $ docker ...`) are
dimmed. Colors are off when stderr is not a terminal or `NO_COLOR` is set.

The output of `ocd help`, `ocd status`, `ocd image list`, `ocd project list` and `ocd secret list` goes to stdout,
unprefixed.

When a command fails in a way ocd doesn't expect, ocd shows its error output and exit status before its own error
message. Some failures are expected and handled by ocd (e.g. looking up an image that doesn't exist yet); `ocd -v
<command>` (or `OCD_VERBOSE=1`) shows those too, for debugging, and after an error of ocd itself the functions it
was in (`at <function> (<file>:<line>)`).
