# OCD
ocd runs coding agents in Docker Desktop containers on macOS. Read the docs that fit the task:
- Before changing code: "Design" in [DEVELOPMENT.md](DEVELOPMENT.md).
- When writing bash: "Bash 3.2" in [DEVELOPMENT.md](DEVELOPMENT.md) (no associative arrays or namerefs, results in
  globals with a `# Sets:` line, return a failure the caller may handle instead of `die`).
- When adding or changing a command: "Command line and output" in [DEVELOPMENT.md](DEVELOPMENT.md). Commands are rows of
  `CLI_COMMANDS`, never hand-written parsing for one command.
- For user-facing behaviour: [MANUAL.md](MANUAL.md) (the reference) and
  [GETTING_STARTED.md](GETTING_STARTED.md). For anything that touches the sandbox boundary: 
  [SECURITY.md](SECURITY.md).

ocd should stay simple. What it does is tool calling (docker, `security`), some bookkeeping (project data, image 
labels) and string manipulation; bash only makes it verbose. When code or a proposed tool gets complicated, treat that 
as a sign the design is off and look for the simpler structure first.

## Your environment
You, the agent working on this project, are running in a docker container on this host. You have read/write access to
the project directory (e.g. ~/workspace/ocd). You do not have access to the docker socket, so you can't run `ocd` for
real: exercise it through the tests, which mock docker and the macOS specific commands. Ask the user to run docker 
commands on the host.

Your container is built from the Alpine-based `bash:3.2` image. It has two bash versions: `/usr/local/bin/bash` is 3.2
(the version macOS ships) and `/bin/bash` is 5.2. `/usr/local/bin` is first on PATH, so `bash` and 
`#!/usr/bin/env bash` resolve to 3.2, but your own tool shell is 5.2. To check that a script works on macOS bash, run it
explicitly with `/usr/local/bin/bash`.

The coreutils are busybox here, but ocd runs with the BSD tools of macOS. Use only options that both support (e.g. no
`sed -i`, `grep -P`, `readlink -f`); CI runs the checks on macOS. If a test fails because a tool is missing from the
container, tell the user rather than working around it.

Some things can't be checked here: the Dockerfiles are not built, there is no zsh, and the tools are not BSD. When a
change depends on one of them, say that it is not verified and what the user should check on the Mac.

## Making changes
Run `dev/check` after every change and make sure it passes clean. It runs shellcheck, `dev/globals-map` (the coupling
through globals, see "Bash 3.2" in [DEVELOPMENT.md](DEVELOPMENT.md)) and the tests; see "Checks" in 
[DEVELOPMENT.md](DEVELOPMENT.md). While iterating, `tests/run -f <name>` runs a subset of the tests. The checks exist to
show real problems in the design; fix the cause, don't work around the check.
- If feasible solve a shellcheck finding by fixing the cause. If a clean, understandable, readable solution is not
  feasible, you may suppress the finding locally. Add a comment explaining why you suppressed the finding.
- Solve a `dev/globals-map` finding by fixing the dependency (pass a value as an argument, move the function to the lib
  that owns the family), not by adding `requires_globals` by reflex. It is a rough tool: if it is wrong, say so rather
  than bending the code around it.

A change in behaviour comes with a test, and with updates to the docs it affects: the help text in `bin/ocd`, 
[MANUAL.md](MANUAL.md), [GETTING_STARTED.md](GETTING_STARTED.md), [README.md](README.md),
[DEVELOPMENT.md](DEVELOPMENT.md) (e.g. "Code layout") and [SECURITY.md](SECURITY.md). Add an entry under "Unreleased"
in [CHANGELOG.md](CHANGELOG.md), written for the users of ocd: what they will notice, and what they have to do when
they update.

Before changing code that reads from the project (`.ocd`, paths, names), go through the checklist in "Everything in
the project is untrusted" in [DEVELOPMENT.md](DEVELOPMENT.md). A guarantee or limitation you add to SECURITY.md needs
code that enforces it, or a source.

Discuss and explicitly ask approval before adding backwards compatibility for earlier ocd versions. These add code and
increase the risk of introducing bugs.

Do not commit to git. The user will run `git commit` and `git push`. Git commits are reviewed and signed by the user, 
something you cannot do.

## Code style
Write code that is easy to read, not code that is short or clever.
- Make the order of evaluation explicit instead of relying on precedence rules. In bash, `&&` and `||` have the same
  precedence, so write `{ [ a ] && [ b ]; } || die ...`; group arithmetic, e.g. `$(( (a * b) + c ))`.
- Prefer a few plain lines with clear names over a dense one-liner.

Check every error, and fail loudly when something fails that normally shouldn't.
- Fail at the point where it went wrong, with the context known there: what failed, and on what (the command, the
  file, the value). The layers above add their own context (which command the user ran, a hint), without repeating
  the lower one. A failure the caller may handle is returned with its reason in a global instead of a `die` (see
  "Bash 3.2" in [DEVELOPMENT.md](DEVELOPMENT.md)).
- Silence a failure (`|| true`, `2>/dev/null`) only when it is expected and handled, and say why in a comment.
- `set -e` does not catch everything: it is off in a function called from `if`, `&&`, `||` or `!`, and
  `local x=$(cmd)` hides the exit status of `cmd`. Check the status explicitly there.

## Comments and documentation
Write comments and documentation with a fellow software engineer in mind. Write comments for non-obvious, interesting or 
important parts of your code. Focus on the reasons for the code and the design decisions and tradeoffs that were made.
Don't write comments that restate what the code does, or that refer to the task or conversation ("changed to fix X",
"as requested").

Do keep [DEVELOPMENT.md](DEVELOPMENT.md) in sync with the code. However, only high level design goes in 
[DEVELOPMENT.md](DEVELOPMENT.md). Keep details out of there. If you want to add something, it should probably be added as 
comment in the code.

## Working together
Communication: be concise and clear. Treat the user as a fellow engineer. Call things as they are. Drop unnecessary 
jargon, especially business speak. 

Make sure you understand the big picture and the tradeoffs between different approaches before making a change. If you
see a simpler design than the one asked for, say so before implementing: lay out the tradeoffs and recommend one. Ask, 
discuss and push back until you are confident that we have made the best design decisions.

Keep an open mind while you work; finishing the task is not the only goal. When you run into something unexpected,
take a step back and tell the user. That can be a code smell, a red flag (a possible bug or security problem), code or
docs that disagree with each other, a convention that doesn't fit the case, an assumption of ours that turns out wrong,
or a check that fails for a reason you didn't expect.
- If it could affect the approach of the current task, stop and discuss it before you continue. When in doubt, it
  could. Don't work around it quietly to get the task done.
- Only if it clearly can't, finish the task and report the finding at the end, rather than fixing it on the side.
- Say what you saw, where (`file:line`), why it matters and what you would do about it.
