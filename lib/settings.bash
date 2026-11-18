# The two settings files of a project, and how to read and write them:
#   .ocd                               in the project: only the project id (id=)
#   $OCD_HOME/projects/<id>/settings   in the project data: the image and the container name
# Knows nothing about "the current project" (lib/project.bash), so it reads any project's
# files the same way: the current one, and the others that the registry, setup and "ocd secret"
# look at.
# Sourced by bin/ocd; bash 3.2 compatible.
#
# Why two files: the agent can write every file in the project, .ocd too. Whatever .ocd says is
# chosen by the agent, so it holds nothing but the key to the project data, which the agent
# can't reach. The image decides the agent, and with it the secrets that are loaded
# (load_secrets), so it must not be the agent's choice. An id the agent writes is either one it
# can't guess (128 random bits), or one it learned (e.g. from a .ocd committed elsewhere): then
# the recorded path differs, and claim_project_data asks whether the project was moved or copied.

# read_settings <file> <key>...: read a settings file that holds exactly the keys <key>... (from
# id, image, container): .ocd with "id", the project data's settings with "image container".
# Returns 1 when it can't be read or is invalid, with the reason in SETTINGS_ERROR (without a
# hint: the caller decides whether that is fatal and what to suggest); the other SETTINGS_* are
# then empty.
# Sets: SETTINGS_ID SETTINGS_IMAGE SETTINGS_CONTAINER SETTINGS_ERROR
# The agent and the base are not settings: they are what the image is (see lib/image.bash).
# It is parsed, never sourced: .ocd is written by the agent, so it must not be able to run code
# on the host or add mounts. The project data's settings are only written by ocd, but you may edit
# them, and the image name ends up in docker's argv: they are checked the same way.
# Syntax: one "key=value" per line; '#' starts a comment; whitespace is allowed around
# the key and the value, but not inside them; each key may appear only once.
#
# A symlink is refused, also one to a valid .ocd: the agent could point it at another
# project's .ocd (and so get that project's id without having to guess it) or at any file
# of yours. The check is here rather than in locate_project, so it also covers the reads of
# other projects' .ocd (project_status, claim_project_data).
# The check and the read are two steps: an agent running at that moment could swap the
# file in between. That takes precise timing, and an id read that way still runs into the
# moved/copied question, which defaults to abort. Accepted.
read_settings() {
    local file=$1 line key value var allowed n=0
    shift
    allowed=$(printf '%s, ' "$@")
    allowed=${allowed%, }
    SETTINGS_ID='' SETTINGS_IMAGE='' SETTINGS_CONTAINER='' SETTINGS_ERROR=''
    if [ -L "$file" ]; then settings_invalid "$file is a symlink; refusing to read it"; return 1; fi
    if [ ! -e "$file" ]; then settings_invalid "no ${file##*/} file in $(dirname "$file")"; return 1; fi
    if [ ! -f "$file" ]; then settings_invalid "$file is not a regular file; refusing to read it"; return 1; fi
    while IFS= read -r line || [ -n "$line" ]; do
        n=$((n + 1))
        line=$(trim "${line%%#*}")
        [ -n "$line" ] || continue
        case "$line" in
            *=*) ;;
            *) settings_invalid "$file:$n: syntax error: expected key=value"; return 1 ;;
        esac
        key=$(trim "${line%%=*}")
        value=$(trim "${line#*=}")
        case "$key$value" in
            *[[:space:]]*) settings_invalid "$file:$n: syntax error: whitespace inside key or value"; return 1 ;;
        esac
        case " $* " in
            *" $key "*) ;;
            *) settings_invalid "$file: unknown setting '$key' (allowed: $allowed)"; return 1 ;;
        esac
        case "$key" in
            id)
                valid_project_id "$value" \
                    || { settings_invalid "$file: invalid id '$value' (expected 32 hex characters)"; return 1; }
                var=SETTINGS_ID ;;
            image)
                valid_image_name "$value" || { settings_invalid "$file: invalid image '$value'"; return 1; }
                var=SETTINGS_IMAGE ;;
            container)
                valid_container_name "$value" || { settings_invalid "$file: invalid container name '$value'"; return 1; }
                var=SETTINGS_CONTAINER ;;
            *)
                die "read_settings: no such setting '$key'" ;;
        esac
        if [ -n "${!var}" ]; then settings_invalid "$file:$n: '$key' is set more than once"; return 1; fi
        printf -v "$var" '%s' "$value"
    done < "$file"
    for key in "$@"; do
        case "$key" in
            id)        value=$SETTINGS_ID ;;
            image)     value=$SETTINGS_IMAGE ;;
            container) value=$SETTINGS_CONTAINER ;;
            *)         die "read_settings: no such setting '$key'" ;;
        esac
        if [ -z "$value" ]; then settings_invalid "$file: missing '$key'"; return 1; fi
    done
    if [ -n "$SETTINGS_CONTAINER" ] && [ "$SETTINGS_CONTAINER" = "$SETTINGS_IMAGE" ]; then
        settings_invalid "$file: 'container' and 'image' must not be the same name ('$SETTINGS_CONTAINER')"
        return 1
    fi
}

# settings_invalid <message>: for read_settings: no values, only the reason.
# shellcheck disable=SC2034 # SETTINGS_ERROR is read by the callers of read_settings
settings_invalid() {
    SETTINGS_ID='' SETTINGS_IMAGE='' SETTINGS_CONTAINER='' SETTINGS_ERROR=$1
}

# settings_present <file>: whether <file> exists, also as a dangling symlink. For the
# "is there a .ocd at all" checks: a symlink, dangling or not, is then refused by
# read_settings instead of being reported as missing.
settings_present() { [ -e "$1" ] || [ -L "$1" ]; }

# write_project_id <file> <project> <id>: write the .ocd file <file> of <project>.
write_project_id() {
    write_settings_file "$1" \
        "# ocd project id of $2 (parsed by ocd, never sourced)" \
        "# The key to this project's settings and agent data in \$OCD_HOME/projects; keep it private." \
        "# 'ocd status' shows the settings, 'ocd setup' changes them." \
        "id=$3"
}

# write_data_settings <file> <image> <container>: write the settings file <file> in the project
# data.
write_data_settings() {
    write_settings_file "$1" \
        "# ocd settings of the project in ./path, written by 'ocd setup' (parsed by ocd, never sourced)" \
        "# image: the ocd image to run; it determines the agent ('ocd status' shows it)" \
        "image=$2" \
        "container=$3"
}

# write_settings_file <file> <line>...: write <line>s to <file>.
# Written to a temp file that is then renamed over <file>, so a symlink at <file> (the agent can
# put one at .ocd) is replaced rather than written through: "> $file" would overwrite whatever it
# points to, e.g. ~/.zshrc or another project's .ocd. mktemp creates the temp file exclusively,
# so the agent can't plant a symlink under its name either.
# mv onto a symlink to a directory would move the file into that directory, so a symlink is
# removed first; as in read_settings an agent with precise timing could put it back in
# between, which then only drops a file with ocd's own settings there.
write_settings_file() {
    local file=$1 tmp mask mode
    shift
    if [ -L "$file" ]; then
        rm -f "$file" || die "could not remove the symlink $file"
    fi
    [ ! -d "$file" ] || die "$file is a directory; remove it and try again"
    tmp=$(mktemp "$file.XXXXXX") || die "could not create a temp file next to $file"
    # mktemp creates it with mode 0600; give it the mode a plain "> $file" would have: 0666
    # without the bits of the umask. umask prints octal (e.g. 0022), and so does mode.
    mask=$(umask)
    mode=$(printf '%o' $(( 0666 & ~(8#$mask) )))
    chmod "$mode" "$tmp" || { rm -f "$tmp"; die "could not set the mode of $tmp"; }
    printf '%s\n' "$@" > "$tmp" || { rm -f "$tmp"; die "could not write $tmp"; }
    mv -f "$tmp" "$file" || { rm -f "$tmp"; die "could not rename $tmp to $file"; }
}
