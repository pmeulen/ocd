# Getting started with ocd

This walks you through installing ocd, setting up your first project and running an agent in it. Each step links to
the [manual](MANUAL.md) for the details. Read [SECURITY.md](SECURITY.md) to understand what the agent can and can't
reach.

You need macOS with Docker Desktop running.

## 1. Install ocd

1. Clone the `ocd` repository.
2. From the cloned repo run `./install.sh`. This copies `bin/`, `lib/`, `completion/`, `opencode/`, `claude/` and
  `codex/` into `~/.ocd`, copies the documentation into `~/.ocd/docs`, creates the agent configuration in
  `~/.ocd/config` and writes `~/.ocd/VERSION`.
3. Add `~/.ocd/bin` to your PATH in your `~/.zshrc` (or, for bash, `~/.bash_profile`: the shells that macOS terminals
  open read that one, not `~/.bashrc`); `install.sh` shows the line to add.

Optional: tab completion of the commands, image names, secrets and agents. Add `. ~/.ocd/completion/ocd.zsh` to
your `~/.zshrc` (after `compinit`, if it is there), or `. ~/.ocd/completion/ocd.bash` to your `~/.bash_profile`.

The default installation directory is `~/.ocd`. To use another directory, set `OCD_HOME` (an absolute path) when you
run `install.sh`, and keep it set when you use `ocd`, e.g. in your `~/.zshrc`. `install.sh` and `update.sh` refuse an
`OCD_HOME` that is a symlink: set `OCD_HOME` to the real location instead.

Your existing opencode configuration from `~/.config/opencode` is copied into `~/.ocd/config/opencode`, and that is the
configuration that all ocd opencode containers use (see [Agent configuration](MANUAL.md#agent-configuration)).

## 2. Set up a project

Go to the directory with the files you want the agent to work on, and run setup:

```sh
cd ~/workspace/myproject
ocd setup
```

Every question has a default, so pressing Enter is fine the first time. Without any ocd images yet, setup builds one
for you and asks:
- the **agent**: opencode, Claude Code or Codex,
- the **base image**: `debian:stable` by default. Pick one with the development tools your project needs, e.g. the
  right version of node, PHP or Go, pulled or built by you (see
  [Base image requirements](MANUAL.md#base-image-requirements)),
- **extra packages**, e.g. `shellcheck jq` (none by default),
- the **image name**, e.g. `ocd-opencode-debian-stable`.

Then it asks for the name of the project's container, builds the image and writes the project's settings. They are
kept in `~/.ocd`, out of the agent's reach; the project gets a `.ocd` file with only its id. See
[`ocd setup`](MANUAL.md#ocd-setup) for all the questions.

Add `.ocd` to your `.gitignore`. Its id is the key to the project's settings and agent data (sessions and history), so
keep it out of public repositories.

## 3. Add your API key

At the end setup tells you how to give the agent its API key. You only do this once per agent: every project with
that agent uses the same key (Codex's ChatGPT sign-in is the exception, see below). ocd keeps the keys in your macOS
keychain; never put them in the files in `~/.ocd`.

**opencode**: create a service-account key (oc_sk_...) at https://opencode.ai/console, then:

```sh
ocd secret add OPENCODE_API_KEY
```

**Claude Code** with a Pro/Max subscription: run `claude setup-token` on your Mac (or in `ocd shell` of the
project, see below). It logs you in with your browser and prints a token (sk-ant-oat...). Then:

```sh
ocd secret add CLAUDE_CODE_OAUTH_TOKEN
```

**Codex** with a ChatGPT plan: Codex asks you to sign in the first time you run it in a project, and keeps the login
in that project's data, so you sign in once per project. Turn on device code login in ChatGPT's security settings
first, then choose **Sign in with Device Code** in Codex: the browser sign-in can't reach the container. To pay per
use with an OpenAI API key instead:

```sh
ocd secret add OPENAI_API_KEY
```

Codex then offers the key on its sign-in screen, once per project (see [Codex](MANUAL.md#codex)).

To pay per use with an API key instead, or to choose which agents get a key, see
[Secrets (API keys)](MANUAL.md#secrets-api-keys). `ocd secret list` shows which keys are stored and enabled.

## 4. Run the agent

```sh
ocd run
```

The first start of a claude project, and of a codex project in a git repository, asks whether you trust the folder.
Pass options to the agent after `--`, e.g. `ocd run -- --continue` (opencode), `ocd run -- --resume` (claude) or
`ocd run -- resume` (codex).

`ocd` without a command shows the status of the project and what to do next.

The agent can change every file in the project, including build scripts that run on your Mac later. Review its
changes before you run the project's code on your Mac (see [SECURITY.md](SECURITY.md#what-ocd-does-not-protect)).

ocd mounts every `.git` in the project read-only, and lists them when it starts: the agent (and `ocd shell`) can
look at the history and the changes, but not commit, so you commit on your Mac. Set up git repositories (`git init`,
`git clone`) on your Mac before you start ocd. When ocd marks a repository as new since the last session, the agent or
other software running int he container may have created it: check its `.git/config` and `.git/hooks` with `cat` or 
`less` before you use git there (see [Git repositories](MANUAL.md#git-repositories)).

## 5. Open a shell in the container

```sh
ocd shell
```

opens bash in the project's container, the same environment the agent works in. When the agent is running in another
terminal, the shell opens in that container. The agent can't use `sudo` there; to add a tool, add it to the image
(next step). To try a tool first, `ocd shell --root` opens a root shell in the running container, where you can
install it until the container stops (see [ocd shell](MANUAL.md#ocd-shell)).

When a terminal hangs or is closed while the agent runs, the container keeps running: `ocd stop` stops it.

## 6. Rebuild the image

The agent is installed when the image is built, so to get a new version of the agent, or the updates of the base
image, rebuild it:

```sh
ocd image rebuild
```

This rebuilds the image of the project in the current directory, for every project that uses it. To add a tool such
as shellcheck: `ocd image rebuild --packages "shellcheck"` (the list replaces the image's extra packages, so name all of
them). For a tool that is not a distro package, build your own base image with it (see
[Your own base image](MANUAL.md#your-own-base-image)). `ocd image list` shows your images. See
[Images](MANUAL.md#images).

`ocd run`, `ocd shell` and `ocd status` remind you when the image is more than 14 days old.

## 7. Update ocd

- Run `git pull` in the checkout.
- Run `./update.sh`.

## Working with the agent

### Writing prompts in an editor

All images come with nano, set as `EDITOR`, so you can write a longer prompt in a full editor instead of the agent's
input line. Save and exit nano (Ctrl+O, Enter, Ctrl+X) to put the text back in the prompt, then press Enter to send it.

- **opencode**: press Ctrl+X, then E (Ctrl+X is opencode's "leader" key), or type `/editor`.
- **Claude Code**: press Ctrl+G.
- **Codex**: press Ctrl+G.

### The macOS Terminal

The macOS Terminal app (Terminal.app) has limited support for OSC commands (escape sequences) that both OpenCode and
Claude use. `ocd` is set up so that both work in the macOS Terminal as well as is feasible, but you will have a much 
better experience in a terminal like [Ghostty](https://ghostty.org) that supports all the OSC commands that the OpenCode
(TUI) and Claude Code (Ink) use. ocd has no Terminal.app workarounds for Codex yet.

#### Selecting text and mouse support
In Terminal.app both OpenCode and Claude Code configured take over the mouse by default. That is a trade-off. It makes 
moving the cursor with the mouse possible, making editing easier, but selecting and copying text do not work as usual. 
You need to hold the `Fn` key to select text. For editing longer prompts using `nano` (see above) is probably the better
option.

#### Shift+Enter
Terminal.app sends the same thing for Shift+Enter as for Enter. To insert a newline in the prompt, use Ctrl+J, or type 
`\` and then Enter.

## Next

- [MANUAL.md](MANUAL.md): all commands and options, and how ocd keeps projects, images and secrets.
- [SECURITY.md](SECURITY.md): what the agent can and can't reach.
