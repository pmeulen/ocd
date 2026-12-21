# OpenCode Docker (OCD)

Run a coding agent in a Docker container on your Mac, so that it works on your project without access to the rest of
your system.

`ocd` is a bash script that manages the Docker images and containers, the API keys and the agent configuration, so you
can run coding agents for different projects without them interfering with each other or with your Mac. Supported
agents are:
1. [OpenCode](https://opencode.ai)
2. [Claude Code](https://claude.com/claude-code) CLI
3. [Codex](https://developers.openai.com/codex/cli) CLI from OpenAI

## Why

A coding agent runs commands and edits files on its own. On your Mac it, and any software that it runs, can reach 
everything you can: your home directory, your ssh keys, your .git repository, your other projects. What it does is 
steered by whatever it reads: a prompt injection in a dependency, an issue or a web page, or a compromised inference 
provider or backdoored model, can make it do something you didn't ask for.

Developing in a container is a good defense against supply chain attacks in general: your build tools and the code
you're developing run in the container instead of on your Mac. `ocd` makes that practical for the agent too. It
severely limits what the agent and the software that it runs can reach. The changes it makes to your project stay 
visible, so you can review on your Mac them before you commit them or run the code. It is not a perfect sandbox: see [SECURITY.md](SECURITY.md) for what the agent can and can't reach.

## How it works

- **One container per project.** Only the project directory is mounted, nothing above it. `ocd` refuses your home
  directory and anything above it, its own folder, and the hidden directories and `~/Library` in your home directory,
  where your tools keep their settings and credentials.
- **The agent runs without privileges.** As a non-root user, without Linux capabilities, `sudo` or the Docker socket.
  It can't change its own image or binaries.
- **Agent data stays outside the project.** Sessions, history and settings of each project are kept in `~/.ocd`,
  separate from those of other projects, and separate from your own agent configuration on the Mac.
- **API keys come from the macOS keychain.** You choose which keys each agent gets.
- **Images are built from a base image you choose**, e.g. one with the right version of node, PHP or Java and the
  development tooling that you need, or one you build yourself, with the agent installed on top. Add distro packages
  when ocd builds the image. Docker's image labels are ocd's record of how each image was built and rebuilding it is
  one simple command.
- **Simple and transparent.** ocd is a thin layer of bash around `docker`: there is no daemon and no state outside 
  `~/.ocd`, the project's `.ocd` file, the keychain and Docker itself. `ocd` shows you exactly what it is doing.
- **git is mounted read-only.** The git repositories in your project are mounted read only so nothing running in the
  container can tamper with the git history or exploit one of git's many configuration options to run malicious code
  outside the container on your Mac.

## Is it for me?

`ocd` is for you if you use OpenCode, Claude Code or Codex on a Mac, and you want the agent and any code and tools that
it executes to only reach the project it works on, without having to set up a container for every project by hand.

It is not for you if you need:
- **Linux or Windows as the host.** ocd only supports macOS with Docker Desktop.
- **Network isolation.** The container has full network access: the internet, your local network and services on your
  Mac.

## Requirements

- macOS, with the bash and tools it ships with.
- [Docker Desktop](https://www.docker.com/products/docker-desktop/).
- A base image for your projects with an `apt`, `apk` or `dnf` package manager. The default, `debian:stable`, works.

## Documentation

- [GETTING_STARTED.md](GETTING_STARTED.md): install ocd, set up your first project, add your API key and run the
  agent.
- [MANUAL.md](MANUAL.md): all commands and options, and how ocd keeps projects, images, secrets and agent data.
- [SECURITY.md](SECURITY.md): what the agent can and can't reach, and what is left for you to watch out for.
- [CHANGELOG.md](CHANGELOG.md): what changed in each version, and what to do when you update.
- [DEVELOPMENT.md](DEVELOPMENT.md): for working on ocd itself.
