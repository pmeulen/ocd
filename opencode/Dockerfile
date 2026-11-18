# Generic "opencode on top of any base image" Dockerfile.

ARG BASE=debian:stable
FROM ${BASE}

# OpenCode 2 version to install. Override with --build-arg OPENCODE_VERSION=x.y.z
# (empty means the latest OpenCode 2 release).
ARG OPENCODE_VERSION=

# Extra packages from "ocd image build" (recorded in the ocd.packages label), e.g. shellcheck.
# Names for the base's package manager. Unquoted below on purpose, to split the words; ocd
# only accepts package-name characters (valid_packages), so no shell syntax gets in.
ARG OCD_PACKAGES=

USER root

# Install tools opencode itself relies on (search, git, downloads), python3, and nano as the
# editor for composing prompts (Ctrl+X E or /editor in opencode). Alpine also needs shadow
# for groupadd/useradd (it only has busybox addgroup/adduser).
# tzdata: ocd passes the Mac's timezone as a name in TZ (see host_timezone in lib/cmd_run.bash);
# without the zone files libc silently uses UTC.
# dnf: Rocky Linux and AlmaLinux (EL) have ripgrep only in EPEL, and EPEL packages may need
# CRB, which is off by default; epel-release is in their default repos and brings the crb
# command to enable it. Fedora has everything in its own repos and no epel-release, so the
# lookup fails there (silenced: it is the answer, and a repo error fails the install below).
# --allowerasing: the EL images ship curl-minimal, which conflicts with curl.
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

# The editor opencode opens to compose a prompt (it reads VISUAL or EDITOR). Without it the
# editor shortcut does nothing, and the base image rarely has an editor of its own.
ENV EDITOR=nano

# Install OpenCode 2 with the official v2 installer.
# NOTE: https://opencode.ai/install only installs OpenCode 1 so the v2 installer endpoint is required.
RUN set -eux; \
    curl -fsSL https://opencode.ai/v2/install -o /tmp/opencode-install; \
    HOME=/tmp/oc VERSION="${OPENCODE_VERSION}" bash /tmp/opencode-install; \
    install -m 0755 /tmp/oc/.opencode/bin/opencode /usr/local/bin/opencode; \
    rm -rf /tmp/oc /tmp/opencode-install; \
    opencode --version

# Create the non-root user "ocd" the container runs as, and make its home directory writable
# for it. Everything else in the image — including /usr/local/bin/opencode — stays root-owned
# and therefore read-only for the container process.
# Always a new user with a group of its own, never one the base image has: e.g. uid 1000 is
# "vscode" with passwordless sudo in the devcontainers images. useradd picks the ids (the first
# free ones, usually 1000); nothing depends on them: Docker Desktop presents the bind mounts as
# owned by the container user, whatever its uid. A base image that already has a user or group
# "ocd" is refused rather than reused, for the same reason.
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
    mkdir -p /home/ocd/.config/opencode \
             /home/ocd/.local/share/opencode \
             /home/ocd/.local/state/opencode \
             /home/ocd/.cache/opencode; \
    chown -R ocd:ocd /home/ocd

USER ocd
WORKDIR /home/ocd

ENTRYPOINT ["opencode"]
