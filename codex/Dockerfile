# Generic "OpenAI Codex CLI on top of any base image" Dockerfile.
# Mirrors opencode/Dockerfile: the same packages and the same non-root user, so a project can
# switch agent without its base image needing anything else.

ARG BASE=debian:stable
FROM ${BASE}

# Codex version to install: a version number (x.y.z), or empty for the latest release.
# Override with --build-arg CODEX_VERSION=x.y.z.
ARG CODEX_VERSION=

# Extra packages from "ocd image build" (recorded in the ocd.packages label), e.g. shellcheck.
# Names for the base's package manager. Unquoted below on purpose, to split the words; ocd
# only accepts package-name characters (valid_packages), so no shell syntax gets in.
ARG OCD_PACKAGES=

USER root

# Install tools codex relies on (search, git, downloads), python3, and nano as the editor for
# composing prompts (Ctrl+G in codex). Alpine also needs shadow for groupadd/useradd (it only
# has busybox addgroup/adduser). Codex itself is a static (musl) build: no runtime libraries.
# tzdata: ocd passes the Mac's timezone as a name in TZ (see host_timezone in lib/cmd_run.bash);
# without the zone files libc silently uses UTC.
# dnf: on EL, EPEL and CRB are enabled as in opencode/Dockerfile (ripgrep is only in EPEL).
RUN set -eux; \
    if command -v apt-get >/dev/null 2>&1; then \
        apt-get update; \
        DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends \
            bash ca-certificates curl git ripgrep tar gzip less nano procps python3 tzdata ${OCD_PACKAGES}; \
        rm -rf /var/lib/apt/lists/*; \
    elif command -v apk >/dev/null 2>&1; then \
        apk add --no-cache bash ca-certificates curl git ripgrep tar gzip less nano procps python3 tzdata shadow ${OCD_PACKAGES}; \
    elif command -v dnf >/dev/null 2>&1; then \
        if dnf -q list epel-release >/dev/null 2>&1; then \
            dnf install -y epel-release; \
            crb enable; \
        fi; \
        dnf install -y --allowerasing bash ca-certificates curl git ripgrep tar gzip less nano procps-ng python3 tzdata ${OCD_PACKAGES}; \
        dnf clean all; \
    else \
        echo "Unsupported base image: no apt-get, apk or dnf found" >&2; exit 1; \
    fi

# The editor codex opens to compose a prompt (Ctrl+G; it reads VISUAL or EDITOR). The base
# image rarely has an editor of its own.
ENV EDITOR=nano

# Install Codex with the official standalone installer. It installs into CODEX_HOME
# (packages/standalone/releases/<version>, linked from ~/.local/bin/codex), where the container
# user could replace it. So install into a throwaway HOME and copy the release, root-owned, to
# /opt/codex. Unlike claude and opencode the release is a directory, not a single binary: codex
# finds its helpers (rg, codex-code-mode-host, ...) next to its own executable, through the
# codex-package.json at the top of the release, so it is copied as a whole.
# The throwaway HOME is not under /tmp: codex refuses a CODEX_HOME in the system temp directory
# and warns about it on the installer's own "codex --version". That check runs codex with this
# CODEX_HOME too, so it doesn't leave a ~/.codex for root in the image.
RUN set -eux; \
    export HOME=/var/tmp/codex-install CODEX_HOME=/var/tmp/codex-install/.codex; \
    mkdir -p "$CODEX_HOME"; \
    curl -fsSL https://chatgpt.com/codex/install.sh -o "$HOME/install.sh"; \
    CODEX_INSTALL_DIR="$HOME/bin" CODEX_NON_INTERACTIVE=1 CODEX_RELEASE="${CODEX_VERSION:-latest}" \
        sh "$HOME/install.sh"; \
    mkdir /opt/codex; \
    cp -a "$CODEX_HOME/packages/standalone/current/." /opt/codex/; \
    ln -s /opt/codex/bin/codex /usr/local/bin/codex; \
    codex --version; \
    rm -rf "$HOME"

# Codex's system configuration: what running in an ocd container needs (see the comments in it).
COPY config.toml /etc/codex/config.toml

# Create the non-root user "ocd" the container runs as: always a new one, never one the base
# image has (see opencode/Dockerfile for why). ~/.codex is where ocd mounts the project's codex
# data (CODEX_HOME); created here so it is owned by the user even without a mount.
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
    mkdir -p /home/ocd/.codex; \
    chown -R ocd:ocd /home/ocd

USER ocd
WORKDIR /home/ocd

ENTRYPOINT ["codex"]
