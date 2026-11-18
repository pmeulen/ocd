# Generic "Claude Code on top of any base image" Dockerfile.
# Mirrors opencode/Dockerfile: the same packages (plus what only claude uses) and the same
# non-root user, so a project can switch agent without its base image needing anything else.

ARG BASE=debian:stable
FROM ${BASE}

# Claude Code version to install: a version number, "stable" or "latest".
# Override with --build-arg CLAUDE_VERSION=x.y.z (empty means the installer's default).
ARG CLAUDE_VERSION=

# Extra packages from "ocd image build" (recorded in the ocd.packages label), e.g. shellcheck.
# Names for the base's package manager. Unquoted below on purpose, to split the words; ocd
# only accepts package-name characters (valid_packages), so no shell syntax gets in.
ARG OCD_PACKAGES=

USER root

# Install tools claude relies on (search, git, downloads), python3, and nano as the editor for
# composing prompts (Ctrl+G in claude). Alpine also needs the C++ runtime for claude's
# native (musl) binary, and shadow for groupadd/useradd (it only has busybox addgroup/adduser).
# aspell is the spell checker for the prompt input (spellcheck in settings.json.dist). Of the
# three claude supports it is the one it tries first, and the only one with the same package
# names on apt, apk and dnf; aspell-en includes the British (en_GB) dictionaries on all three.
# Only claude has this feature, so opencode/Dockerfile doesn't install it.
# tzdata: ocd passes the Mac's timezone as a name in TZ (see host_timezone in lib/cmd_run.bash);
# without the zone files libc silently uses UTC.
# dnf: on EL, EPEL and CRB are enabled as in opencode/Dockerfile; on EL9 claude needs them for
# aspell-en (EPEL) and aspell (CRB) as well.
RUN set -eux; \
    if command -v apt-get >/dev/null 2>&1; then \
        apt-get update; \
        DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends \
            bash ca-certificates curl git ripgrep tar gzip less nano procps python3 tzdata aspell aspell-en ${OCD_PACKAGES}; \
        rm -rf /var/lib/apt/lists/*; \
    elif command -v apk >/dev/null 2>&1; then \
        apk add --no-cache bash ca-certificates curl git ripgrep tar gzip less nano procps python3 tzdata shadow libgcc libstdc++ aspell aspell-en ${OCD_PACKAGES}; \
    elif command -v dnf >/dev/null 2>&1; then \
        if dnf -q list epel-release >/dev/null 2>&1; then \
            dnf install -y epel-release; \
            crb enable; \
        fi; \
        dnf install -y --allowerasing bash ca-certificates curl git ripgrep tar gzip less nano procps-ng python3 tzdata aspell aspell-en ${OCD_PACKAGES}; \
        dnf clean all; \
    else \
        echo "Unsupported base image: no apt-get, apk or dnf found" >&2; exit 1; \
    fi

# The binary is root-owned and can't update itself, so don't let claude try (and complain).
# The image is updated with "ocd image rebuild" instead. The system ripgrep (installed above) is
# used instead of the one bundled with claude, which does not work on every libc. EDITOR is
# the editor Ctrl+G opens to compose a prompt; the base image rarely has one of its own.
ENV DISABLE_AUTOUPDATER=1 \
    USE_BUILTIN_RIPGREP=0 \
    EDITOR=nano

# Install Claude Code with the official native installer. It installs into the user's home
# (~/.local/share/claude/versions/<version>, linked from ~/.local/bin/claude), where the
# container user could replace it. So install into a throwaway HOME and copy the single
# binary to /usr/local/bin, root-owned, like opencode.
RUN set -eux; \
    curl -fsSL https://claude.ai/install.sh -o /tmp/claude-install; \
    HOME=/tmp/cc bash /tmp/claude-install ${CLAUDE_VERSION}; \
    install -m 0755 "$(readlink -f /tmp/cc/.local/bin/claude)" /usr/local/bin/claude; \
    rm -rf /tmp/cc /tmp/claude-install; \
    claude --version

# Create the non-root user "ocd" the container runs as: always a new one, never one the base
# image has (see opencode/Dockerfile for why). ~/.claude is where ocd mounts the project's claude
# data (CLAUDE_CONFIG_DIR); created here so it is owned by the user even without a mount.
RUN set -eux; \
    if getent passwd ocd >/dev/null 2>&1 || getent group ocd >/dev/null 2>&1; then \
        echo "ocd: the base image already has a user or group named 'ocd':" \
             "$(getent passwd ocd || true) $(getent group ocd || true)" >&2; \
        echo "ocd: ocd creates its own unprivileged user 'ocd' and does not reuse one the base image" \
             "defines (it may be allowed to use sudo). Use another base image, or one without that user." >&2; \
        exit 1; \
    fi; \
    groupadd ocd; \
    useradd -m -d /home/ocd -g ocd -s /bin/bash ocd; \
    mkdir -p /home/ocd/.claude; \
    chown -R ocd:ocd /home/ocd

USER ocd
WORKDIR /home/ocd

ENTRYPOINT ["claude"]
