# Security

We assume that you are using OSX and Docker Desktop. This is relevant because the way Docker is setup affects the
isolation properties that the Docker container offers. A Docker Desktop on OSX runs a Linux VM, and Docker containers 
run in that VM. This is different from how e.g. Docker or another container runtime on Linux works.

`ocd` runs a coding agent in a Docker container with the project directory mounted read-only so that the agent and tools
can only see and modify the files of the project you're working on, and not the rest of your Mac. Any .git directories 
that `ocd` finds in the project dir are mounted read-only into the container. The idea is that you review and commit 
changes in your IDE on your Mac. This also protects you from attacks that use the git config to execute arbitrary code
on your Mac.

This document describes what the agent can and can't reach, and what is left for you to watch out for.

The boundary is the Docker container (and the Linux VM of Docker Desktop around it). `ocd` makes it hard for the agent
and any tools that it runs to reach your files by accident or because a prompt in some file told it to or some 
dependency of your code contains malicious code. It does not protect you from everything an agent can do with your 
project, your API keys and the network. See [What ocd does not protect](#what-ocd-does-not-protect).

The security goal of ocd is to provide a layer of defense against supply chain attacks and prompt injection attacks.
Developing in a container is a good way to protect yourself from supply chain attacks, in general. This means that you
run your build and ci tools and the code you're developing in a container, instead of on your host machine. `ocd` makes
it practical to do this for your coding agent too, as a defense against prompt injection attacks and attacks coming from
(compromised) inference providers or backdoored models. It severely limits what the agent, and any software that it 
runs, can reach and do. It makes unwanted changes to your project more visible because you can review them on your host 
though git before they're committed or executed as code.

## What the agent can reach

From here on when we speak about something the agent can do, this includes what any of the tools, commands etc. that the
agent executes can do. E.g. running `npm install`.

- **The project directory, read-write.** Exactly the directory you run `ocd` for, nothing above it. `ocd` refuses your 
  home directory as a project directory and any directory above it. And it refuses `$OCD_HOME` (every project's agent 
  data and ocd configration), every hidden directory in your home directory (e.g. `~/.ssh`,
- ~/.config`) and `~/Library` and any subdirectories of these directories.
- **The project's git repositories, read-only.** Every `.git` directory and file in the project when the container
  starts is mounted read-only, so the agent can't change their history, configuration or hooks, nor replace them (see
  [Git repositories](MANUAL.md#git-repositories)). Not a repository created after the container started: see
  "Git on your Mac" below.
- **The project's agent data, read-write.** The sessions, history and settings of this project's agent in
  `$OCD_HOME/projects/<id>` (see [Project data](MANUAL.md#project-data)). Not the data of other projects, and not
  the files ocd keeps there for itself: the project's ocd settings, its path and its list of git repositories.
- **opencode: ocd's opencode configuration, read-only.** `$OCD_HOME/config/opencode` is mounted read-only, so the agent
  can't change its own settings, or add MCP servers, for this or any other project.
- **claude: the project's claude configuration, read-write.** Claude writes its configuration all the time, so every
  claude project gets its own copy. The agent can change it, but only for its own project, which it could do through
  the project's `.claude/settings.json` anyway.
- **codex: the project's codex configuration, read-write.** Codex writes its configuration and login too, so every
  codex project has its own `~/.codex`. The agent can change it, e.g. hooks or the `.env` that Codex loads when it
  starts, but only for its own project. What the container needs is in the image (see
  [Codex's own sandbox](#codexs-own-sandbox)).
- **The API keys you enabled for the agent.** They are environment variables in the container, and the agent can
  read them. See [API keys](#api-keys).
- **The network.** The container has full network access: the internet, your local network, and services on your
  Mac through `host.docker.internal`.

## What the agent can't reach

- The rest of your files: your home directory, `~/.ssh`, your other projects.
- The project's ocd settings: the image to run, and with it the agent, and the container name. They are in the project
  data, not in the project (see [The .ocd file](#the-ocd-file)).
- Your own agent configuration on the Mac: `~/.config/opencode`, `~/.claude`, `~/.claude.json` and `~/.codex` are
  never mounted or copied into the container. ocd's opencode configuration is copied from `~/.config/opencode` once,
  at install, except `service.json`, which holds the password of the opencode service on your Mac.
- The macOS keychain. ocd reads the enabled API keys on the host and passes only their values.
- The Docker socket: the agent can't start containers or change the mounts of its own.
- The image itself: the container runs as a non-root user, and the image, including the `opencode` and `claude`
  binaries and `codex` (in `/opt/codex`), is owned by root. The agent can't replace or update itself;
  `ocd image rebuild` does that.
- Root in the container. This doesn't depend on the base image:
  - The user is always one that ocd creates, with a group of its own. Never a user the base image already has: in
    some images that user may use `sudo` without a password (e.g. `vscode` in the devcontainers images). The build
    fails when the base image already has a user or group named `ocd`.
  - The container runs with `--security-opt no-new-privileges`: `sudo`, `su` and other setuid programs can't give the
    agent more privileges than it has.
  - The container runs with `--cap-drop ALL`: nothing in the container can get any Linux capability. Networking
    doesn't need one; neither does `ping`.
  - `--pids-limit 4096` stops a runaway process tree from taking down the Docker VM.

  So the agent can't install packages with `sudo apt-get install` in the container. Add them to the image instead
  (see [Extra packages](MANUAL.md#extra-packages)).

  You can become root in the container: `ocd shell --root` runs `docker exec -u 0` on your Mac, which the agent can't
  reach. That root process inherits the container's security options, so it has no capabilities either, unless you
  add `--privileged`. See "A root shell" in [What ocd does not protect](#what-ocd-does-not-protect).

## Codex's own sandbox

Codex normally runs every command in a sandbox of its own, made with
[bubblewrap](https://github.com/containers/bubblewrap): a command can only write in the project, and has no network
unless approved. Bubblewrap creates Linux user namespaces, and Docker's default
[seccomp profile](https://docs.docker.com/engine/security/seccomp/) doesn't allow that in a container, not even with
`CAP_SYS_ADMIN` (`pivot_root` is always denied). Allowing it would make much more of the Linux kernel reachable for
everything in the container, also for the commands that Codex sandboxes. A bug in that part of the kernel is a way
out of the container, into the Docker VM: to the containers of all projects, and to the folders Docker Desktop
shares from your Mac.

We chose not to weaken the Docker profile that `ocd` uses with Codex, and to turn Codex's own bubblewrap sandbox off
(`sandbox_mode = "danger-full-access"` in `/etc/codex/config.toml`). The Docker container is the security boundary, 
as for the other agents. This means that the commands Codex runs can use the network and write everything the agent can.

This changes what Codex's approvals do. With its sandbox on, the default (`approval_policy = "on-request"`) asks
before a command goes outside the sandbox: writing outside the project, or using the network. With the sandbox off
there is no outside, so Codex runs every command without asking, except a forced `rm` (`rm -f`, `rm -rf`) and
commands that match a `prompt` rule in Codex's own rules. Those rules are in the project data, like the rest of
Codex's configuration, so the agent can change them too.

## The `.ocd` file

The `.ocd` file is in the project directory, so the agent can change it. That is why it holds only the project's id,
which is a random string that is generated per project when that project is setup.
The project's settings, the image to run and the name of its container, are in the project data
(`$OCD_HOME/projects/<id>/settings`), which the agent can't reach, managed through `ocd setup`. 

ocd parses `.ocd`, and never sources it as a shell script: the id is checked, and any other key is refused. The agent
can delete `.ocd`, or put another id in it.

ocd refuses a `.ocd` file that is a symlink and replaces a symlinked `.ocd` by a regular file and leaves what it pointed 
to alone.

`ocd stop`, `ocd shell` and `ocd run` only stop, remove or open a shell in a container that ocd started for this
project: its labels `ocd.managed=true` and `ocd.project=<id>` must match, and the agent can't set those. Any other
container with the project's container name, e.g. your `postgres` or the original's container in a copied project, is
left alone and ocd stops with an error. `ocd stop` also refuses when the project's id belongs to another directory (a
copy that hasn't been run yet), so that it doesn't stop the original's session.

The `id` in `.ocd` is the key to the project's settings and agent data. It is 128 random bits, so the agent can't
guess the id of another project to get that project's history. Nevertheless, keep `.ocd` out of public repositories: add it to your 
`.gitignore`. Someone who knows one of your ids could put it in the `.ocd` of a repository that you then clone. 
ocd then notices that the data of that id belongs to another directory and asks whether the project was moved or copied. 
The default is **abort**: choose it when you don't know where the `.ocd` came from. Answering **moved** gives the agent 
in that repository the history of your other project.

## API keys

Use `ocd secret` to manage API keys, see [Secrets](MANUAL.md#secrets-api-keys). This stores them in your macOS login 
keychain (instead of somewhere in a config in your home dir). ocd passes AP keys to `docker run` as bare `-e NAME`, so 
the values don't show up in `ps` or your shell history. 

Every agent type (OpenCode, Claude or Codex) has its own list of enabled keys, so a key enabled for one agent never
reaches another. `ocd secret add` enables a key for every agent that supports it, disable it with
`ocd secret disable --agent <agent> <VAR>`.

Inside the container an API key is an environment variable that agent can read (and send anywhere). 

API keys you add through opencode's UI, a claude `/login`, and Codex's sign-in (also an `OPENAI_API_KEY` that you
accept there) are stored in the project's agent data. The agent can read those too, and they are not in the keychain.

## What ocd does not protect

- **Your project.** The agent can change and delete every file in the project directory, except the `.git`
  repositories that existed when the container started. Your git signing key, git credentials and ssh keys are not
  in the container (unless you put them there), so the agent can't push or sign commits as you: you push from your
  Mac, and signing your commits there protects their integrity.
- **Code that runs on your Mac later.** The agent can change files in the project that you later run on your Mac (or 
  your infrastructure): build scripts, `package.json` scripts, a `Makefile`, an `.envrc` and IDE run configurations.
  Review what the agent changed before you run the project's code on your Mac.
- **Git on your Mac, in a repository created during a session.** Git runs commands from a repository's
  configuration and hooks: hooks when you commit, check out or merge; filter and diff drivers (named in
  `.gitattributes`) on `git add`, `git status`, `git diff` and `git log`; the pager, credential helper and ssh command
  on everyday commands. Some of this may run without anything you type: a shell prompt that shows the git status runs
  `git status` as soon as you `cd` into the repository. Git's own assumption is that a repository's configuration
  and hooks come from you: `git clone` never copies them from someone else. ocd mounts the repositories that exist when
  the container starts read-only, but a repository the agent creates during the session (`git init`, or a `.git`
  directory or file it writes, in any subdirectory) is the agent's, with its configuration and hooks. So is a bare
  repository in the project (a directory with `HEAD`, `objects` and `refs`, not named `.git`), which ocd doesn't
  look for; `git config --global safe.bareRepository explicit` makes git on your Mac refuse it. What you can do:
  - Set up repositories on your Mac, and restart ocd after you created one.
  - At the next start, and in `ocd status`, ocd marks the repositories that are new since the last start. Before you
    use git in one on your Mac, or `cd` into it with a git-aware prompt, read its `.git/config` with `cat` or `less`,
    which run nothing, and look at what is in `.git/hooks`.
- **Your API keys.** See [API keys](#api-keys).
- **The network.** The agent can download and upload anything, and reach services on your local network and on your
  Mac.
- **A root shell.** `ocd shell --root` runs in the same container as the agent, so root
  shares its files and processes with the agent. Whatever root runs that the agent could have written runs as root:
  the project's scripts, `make`, `npm install`, anything in `/home/ocd` or in a directory the agent can write to on
  `PATH`. ocd sets `HOME=/root` for the root shell, so that bash doesn't run the agent's `~/.bashrc`. git refuses to
  work in a repository owned by another user (see `safe.directory` in `git help config`); don't add the project to
  `safe.directory` for root. Without `--privileged`, root has no capabilities: what it can do beyond the agent is
  change the files that root owns in this container, e.g. the agent's binary, until the container stops. With
  `--privileged` it has every capability, such as `CAP_SYS_ADMIN`, and a process that gets one of those can break out
  of the container into the Docker VM, and from there reach the other containers and every project they have
  mounted. On Docker Desktop the container's seccomp filter still applies to a `--privileged` exec
  (`/proc/self/status` shows `Seccomp: 2`). That filter was made when the container started, without capabilities,
  so it blocks the system calls those capabilities would unlock. This is what we observed, not something ocd
  enforces: don't count on it. Use `--privileged` only for a short look at a problem, and run nothing the agent
  could have changed.
- **The base image.** The base image you choose runs with your project mounted. Use images you trust. The agent is
  installed at build time with the official installers downloaded from opencode.ai, claude.ai and chatgpt.com using the 
  tools in the base image.
