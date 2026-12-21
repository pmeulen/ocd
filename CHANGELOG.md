# Changelog

The notable changes in each version of ocd. A version is a git tag of this repository; `~/.ocd/VERSION` records the
version you installed.

## 1.1 — 2026-12-21

### Added
- Support for OpenAI Codex CLI. See [Codex](MANUAL.md#codex) and [Codex configuration](MANUAL.md#codex-configuration) in the manual.
- This changelog. `install.sh` and `update.sh` install it with the other docs, as `~/.ocd/docs/CHANGELOG.md`.

### Changed
- `OPENAI_API_KEY` is now offered to codex as well as opencode: `ocd secret add OPENAI_API_KEY` enables it for both.
  Your existing enable-lists don't change. Use `ocd secret enable --agent <agent> OPENAI_API_KEY` to anable it.
- `ocd secret list` has a CODEX column. `--agent` and shell completion accept `codex`.

### Upgrading
Run `git pull` and `./update.sh` in the checkout. Existing projects and images keep working as they are, and nothing in
`~/.ocd` needs migrating.

### Development
- `dev/check` now also runs shellcheck on `tests/*.bats`.
- Fixed: Some test assertions could never fail.

## 1.0 — 2026-12-11

The first release: opencode and Claude Code on macOS, each project in a Docker Desktop container of its own.
