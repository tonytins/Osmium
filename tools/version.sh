#!/bin/sh
# Prints the version of the build in a checkout, following the rules of the
# GitVersion plugin (https://github.com/tonytins/GitVersion) for a
# GitVersion.txt at the repository root:
#
#   - GitVersion.txt holds the base version, such as 0.2.100.
#   - The patch goes up by one for each first-parent commit after the commit
#     that last changed GitVersion.txt.
#   - Build metadata follows: the branch, with anything but letters, digits,
#     and hyphens made a dot, then the commit, cut to GITVERSION_ABBREV
#     characters (12 by default). 0.2.103+main.a1b2c3d4e5f6
#
# Unlike the plugin, it never takes a version from a branch name or a tag:
# Osmium's GitVersion.env ignores tags, and its branches carry no versions.
# GitVersion.env is read and checked as the plugin reads it, and a setting
# in the environment, even an empty one, wins over the file.
#
# Usage: tools/version.sh [checkout]      (default: the current directory)
# Exits 1, with a message, for a missing or malformed GitVersion.txt or
# GitVersion.env. Outside a Git checkout it prints the base version alone,
# with a warning.

set -eu

fail() {
    echo "version.sh: $*" >&2
    exit 1
}

warn() {
    echo "version.sh: warning: $*" >&2
}

cd "${1:-.}" || fail "can't enter ${1:-.}"

# GitVersion.env: NAME=value lines, blank lines, and # comments.
seen=" "
if [ -f GitVersion.env ]; then
    line_number=0
    while IFS= read -r line || [ -n "$line" ]; do
        line_number=$((line_number + 1))
        line=$(printf '%s' "$line" | tr -d '\r')
        case "$line" in
            '' | '#'*) continue ;;
            *=*) ;;
            *) fail "GitVersion.env line $line_number has no '=': $line" ;;
        esac
        name=${line%%=*}
        value=${line#*=}
        case "$name" in
            GITVERSION_IGNORE_TAG_VERSION | GITVERSION_IGNORE_BRANCH_VERSION | GITVERSION_ABBREV) ;;
            GITVERSION_VERSION) fail "GitVersion.env can't set GITVERSION_VERSION, since a fixed version would stop counting commits" ;;
            *) fail "GitVersion.env line $line_number sets an unknown name: $name" ;;
        esac
        case "$seen" in
            *" $name "*) fail "GitVersion.env sets $name twice" ;;
        esac
        seen="$seen$name "
        # The environment wins, even when it holds an empty value.
        if eval "[ -z \"\${$name+set}\" ]"; then
            eval "$name=\$value"
        fi
    done < GitVersion.env
fi

for name in GITVERSION_IGNORE_TAG_VERSION GITVERSION_IGNORE_BRANCH_VERSION; do
    eval "value=\${$name-}"
    case "$(printf '%s' "$value" | tr '[:upper:]' '[:lower:]')" in
        '' | 0 | 1 | true | false | yes | no | on | off) ;;
        *) fail "$name must be 1, true, yes, or on (or 0, false, no, or off), not '$value'" ;;
    esac
done

abbrev=${GITVERSION_ABBREV:-12}
case "$abbrev" in
    '' | *[!0-9]*) fail "GITVERSION_ABBREV must be a whole number from 4 to 40, not '$abbrev'" ;;
esac
if [ "$abbrev" -lt 4 ] || [ "$abbrev" -gt 40 ]; then
    fail "GITVERSION_ABBREV must be a whole number from 4 to 40, not '$abbrev'"
fi

# GitVersion.txt: one version, with an optional v and an optional label.
[ -f GitVersion.txt ] || fail "no GitVersion.txt in $(pwd)"
base=$(tr -d ' \t\r\n' < GitVersion.txt)
base=${base#[vV]}
printf '%s\n' "$base" | grep -Eq '^[0-9]+\.[0-9]+(\.[0-9]+)?(-[0-9A-Za-z.-]+)?$' ||
    fail "GitVersion.txt holds '$(cat GitVersion.txt)', which isn't a version such as 1.2.3 or 1.2.3-preview.1"

case "$base" in
    *-*) core=${base%%-*}; label="-${base#*-}" ;;
    *) core=$base; label= ;;
esac
major=${core%%.*}
rest=${core#*.}
minor=${rest%%.*}
case "$rest" in
    *.*) patch=${rest#*.} ;;
    *) patch=0 ;;
esac

if ! git rev-parse --is-inside-work-tree > /dev/null 2>&1; then
    warn "not a Git checkout, so no commits are counted"
    echo "$major.$minor.$patch$label"
    exit 0
fi

if [ "$(git rev-parse --is-shallow-repository)" = true ]; then
    warn "this is a shallow clone, so the commit count may be short; fetch the full history"
fi

# The commits after the last one that changed GitVersion.txt. A file that's
# never been committed has no commits after it yet.
changed=$(git log -1 --first-parent --format=%H -- GitVersion.txt)
if [ -n "$changed" ]; then
    count=$(git rev-list --first-parent --count "$changed..HEAD")
else
    count=0
fi

commit=$(git rev-parse HEAD | cut -c "1-$abbrev")

branch=$(git symbolic-ref -q --short HEAD || true)
if [ -z "$branch" ] && [ "${GITHUB_ACTIONS-}" = true ]; then
    # GitHub Actions checks out a detached commit; it names the branch in
    # GITHUB_HEAD_REF for a pull request and GITHUB_REF_NAME for a push.
    if [ -n "${GITHUB_HEAD_REF-}" ]; then
        branch=$GITHUB_HEAD_REF
    elif [ "${GITHUB_REF_TYPE-}" = branch ]; then
        branch=${GITHUB_REF_NAME-}
    fi
fi

if [ -n "$branch" ]; then
    metadata="$(printf '%s' "$branch" | sed 's/[^0-9A-Za-z-]/./g').$commit"
else
    metadata=$commit
fi

echo "$major.$minor.$((patch + count))$label+$metadata"
