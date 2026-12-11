#!/bin/bash
# Raccoon installer: puts the fork's latest release under ~/.local, without sudo.
#
#   curl -fsSL https://raw.githubusercontent.com/lnardev/raccoon/main/raccoon-install.sh | bash
#
# Each install is its own directory under versions/ and `current` points at one,
# so a failed run leaves the installed copy as it was. Only `ra` and `raccoon`
# are linked; an upstream Mole install is never touched. The Go helpers come
# from the fork's release named in helpers.sha256 (scripts/publish_helpers.sh).
#
# A release is the V<x.y.z> release GitHub marks as latest; commits on main reach
# nobody until one is published. RACCOON_COMMIT pins the commit to install
# (`ra update` sets it).

set -euo pipefail

RACCOON_REPO="lnardev/raccoon"
RACCOON_HOME="$HOME/.local/share/raccoon"
RACCOON_BIN="$HOME/.local/bin"
RACCOON_STAGING=""
RACCOON_LOCK=""

raccoon_fail() {
    printf '%s\n' "$@" >&2
    exit 1
}

raccoon_check_platform() {
    local uid="$1"
    [[ "$uid" -ne 0 ]] || raccoon_fail "Raccoon installs into your home folder. Run this again without sudo."
    [[ "$(uname -s)" == "Darwin" ]] || raccoon_fail "Raccoon runs on macOS only. Nothing was installed."
}

# A launcher path is ours when it is free or already links into RACCOON_HOME.
raccoon_check_launchers() {
    local name link
    for name in ra raccoon; do
        link="$RACCOON_BIN/$name"
        [[ -e "$link" || -L "$link" ]] || continue
        [[ -L "$link" && "$(readlink "$link")" == "$RACCOON_HOME/current/$name" ]] && continue
        raccoon_fail "$link already exists and is not Raccoon's." "Move it away, then run this again."
    done
}

raccoon_api_field() {
    local path="$1" field="$2"
    curl -fsSL --connect-timeout 10 --max-time 30 "https://api.github.com/repos/$RACCOON_REPO/$path" |
        /usr/bin/plutil -extract "$field" raw -o - -
}

# Prints "<tag> <commit>" for the latest release.
raccoon_latest_release() {
    local tag commit
    tag=$(raccoon_api_field releases/latest tag_name) || tag=""
    [[ -n "$tag" ]] ||
        raccoon_fail "Could not read the latest Raccoon release from GitHub." "Check your connection, then run this again."
    [[ "$tag" =~ ^V[0-9]+\.[0-9]+\.[0-9]+$ ]] ||
        raccoon_fail "The latest release $tag is not a version, so it was not installed." \
            "Mark a V<x.y.z> release as latest on github.com/$RACCOON_REPO, then run this again."
    commit=$(raccoon_api_field "commits/tags/$tag" sha) || commit=""
    [[ "$commit" =~ ^[0-9a-f]{40}$ ]] ||
        raccoon_fail "Could not read the commit of Raccoon $tag from GitHub." "Check your connection, then run this again."
    printf '%s %s\n' "$tag" "$commit"
}

raccoon_resolve_commit() {
    local commit="${RACCOON_COMMIT:-}" release
    if [[ -z "$commit" ]]; then
        release=$(raccoon_latest_release) || return 1
        commit="${release#* }"
    fi
    [[ "$commit" =~ ^[0-9a-f]{40}$ ]] ||
        raccoon_fail "RACCOON_COMMIT is not a full commit id." "Unset it, then run this again."
    printf '%s\n' "$commit"
}

raccoon_cleanup() {
    if [[ -n "$RACCOON_STAGING" && -d "$RACCOON_STAGING" ]]; then
        rm -rf "$RACCOON_STAGING" # SAFE: staging directory this run created with mktemp
    fi
    if [[ -n "$RACCOON_LOCK" ]]; then
        rmdir "$RACCOON_LOCK" 2> /dev/null || true
    fi
}

raccoon_lock() {
    local lock="$RACCOON_HOME/.install.lock"
    mkdir "$lock" 2> /dev/null ||
        raccoon_fail "Another Raccoon install is running." "If none is, remove $lock and run this again."
    RACCOON_LOCK="$lock"
}

raccoon_download_tree() {
    local commit="$1" archive="$RACCOON_STAGING/source.tar.gz"
    curl -fsSL --connect-timeout 10 --max-time 120 \
        "https://github.com/$RACCOON_REPO/archive/$commit.tar.gz" -o "$archive" ||
        raccoon_fail "Could not download Raccoon from GitHub." "Check your connection, then run this again."
    mkdir "$RACCOON_STAGING/tree"
    tar -xzf "$archive" -C "$RACCOON_STAGING/tree" --strip-components 1 ||
        raccoon_fail "The downloaded archive is damaged." "Run this again."
    [[ -f "$RACCOON_STAGING/tree/mole" && -f "$RACCOON_STAGING/tree/lib/core/common.sh" ]] ||
        raccoon_fail "The downloaded archive is not a Raccoon tree." "Run this again."
}

# The checksums come from the downloaded tree, not from the release, so a
# replaced release asset cannot vouch for itself.
raccoon_install_helpers() {
    local tree="$1" manifest="$1/helpers.sha256" tag arch name
    tag=$(sed -n 's/^# tag \(helpers-[0-9a-f]\{12\}\)$/\1/p' "$manifest" 2> /dev/null) || tag=""
    [[ -n "$tag" ]] ||
        raccoon_fail "helpers.sha256 is missing or damaged in this commit. Nothing was changed."
    arch="amd64"
    [[ "$(uname -m)" != "arm64" ]] || arch="arm64"
    for name in analyze status; do
        raccoon_install_helper "$tree" "$tag" "$name-darwin-$arch" "$tree/bin/$name-go"
    done
}

raccoon_install_helper() {
    local tree="$1" tag="$2" asset="$3" target="$4" expected actual
    expected=$(awk -v asset="$asset" '$2 == asset { print $1; exit }' "$tree/helpers.sha256")
    [[ "$expected" =~ ^[0-9a-f]{64}$ ]] ||
        raccoon_fail "helpers.sha256 has no checksum for $asset. Nothing was changed."
    curl -fsSL --connect-timeout 10 --max-time 120 \
        "https://github.com/$RACCOON_REPO/releases/download/$tag/$asset" -o "$target" ||
        raccoon_fail "Could not download $asset from release $tag. Nothing was changed." \
            "Check your connection; if the release is missing, publish it with scripts/publish_helpers.sh."
    actual=$(shasum -a 256 "$target")
    [[ "${actual%% *}" == "$expected" ]] ||
        raccoon_fail "$asset does not match its checksum. Nothing was changed."
    chmod +x "$target"
    xattr -c "$target" 2> /dev/null || true
}

# One-time copy, so paths protected under Mole stay protected. Mole's own files
# are left alone and no Raccoon file is written over. The marker keeps a file
# the user later deletes from coming back. Anything that cannot be read stops
# the install: skipping it would let `ra clean` delete what it protected.
raccoon_copy_mole_settings() {
    local from="$HOME/.config/mole" to="$HOME/.config/raccoon" copy="$RACCOON_STAGING/config" name
    local marker="$to/.mole_settings_copied"
    [[ -e "$from" || -L "$from" ]] || return 0
    [[ ! -e "$marker" ]] || return 0
    [[ -d "$from" && -r "$from" && -x "$from" ]] ||
        raccoon_fail "Could not read $from. Nothing was changed." \
            "Restore it or move it away, then run this again."
    mkdir "$copy"
    for name in whitelist whitelist_optimize whitelist_checks purge_paths; do
        [[ -e "$from/$name" || -L "$from/$name" ]] || continue
        cp "$from/$name" "$copy/$name" ||
            raccoon_fail "Could not copy $from/$name. Nothing was changed." \
                "Check that you can read it, then run this again."
    done
    mkdir -p "$to" || raccoon_fail "Could not create $to. Nothing was changed."
    for name in "$copy"/*; do
        [[ -f "$name" && ! -e "$to/${name##*/}" && ! -L "$to/${name##*/}" ]] || continue
        mv "$name" "$to/" || raccoon_fail "Could not write to $to." "Check its permissions, then run this again."
    done
    : > "$marker" || raccoon_fail "Could not write to $to." "Check its permissions, then run this again."
}

# Move the staged tree into versions/ and point `current` at it. A reinstall of
# the same commit gets its own directory, so a running copy is never replaced.
raccoon_activate() {
    local commit="$1" versions="$RACCOON_HOME/versions"
    local target="$versions/$commit" previous
    [[ ! -e "$target" ]] || target="$versions/$commit.$$"
    previous=$(readlink "$RACCOON_HOME/current" 2> /dev/null) || previous=""
    printf '%s\n' "$commit" > "$RACCOON_STAGING/tree/.raccoon_commit"
    mv "$RACCOON_STAGING/tree" "$target"
    ln -sfn "versions/${target##*/}" "$RACCOON_HOME/current.new"
    /bin/mv -fh "$RACCOON_HOME/current.new" "$RACCOON_HOME/current"
    raccoon_prune "${target##*/}" "${previous##*/}"
}

# Keep the active version and the one before it, for going back by hand.
raccoon_prune() {
    local keep="$1" previous="$2" dir
    for dir in "$RACCOON_HOME/versions"/*; do
        [[ -d "$dir" && "${dir##*/}" != "$keep" && "${dir##*/}" != "$previous" ]] || continue
        [[ "${dir##*/}" =~ ^[0-9a-f]{40}(\.[0-9]+)?$ ]] || continue
        rm -rf "$dir" || true # SAFE: an old commit-named version under Raccoon's own versions directory
    done
}

raccoon_link_launchers() {
    local name
    mkdir -p "$RACCOON_BIN"
    for name in ra raccoon; do
        ln -sfn "$RACCOON_HOME/current/$name" "$RACCOON_BIN/$name"
    done
}

raccoon_print_summary() {
    local commit="$1"
    printf 'Raccoon %s is installed. Run: ra\n' "${commit:0:7}"
    if [[ ":$PATH:" != *":$RACCOON_BIN:"* ]]; then
        # shellcheck disable=SC2016  # the line is printed for the user to paste
        printf '%s\n' "Add this line to ~/.zshrc, then open a new terminal:" \
            'export PATH="$HOME/.local/bin:$PATH"'
    fi
}

raccoon_main() {
    raccoon_check_platform "${EUID:-0}"
    raccoon_check_launchers
    local commit
    commit=$(raccoon_resolve_commit)

    mkdir -p "$RACCOON_HOME/versions"
    trap raccoon_cleanup EXIT
    trap 'exit 130' INT TERM
    raccoon_lock
    RACCOON_STAGING=$(mktemp -d "$RACCOON_HOME/versions/.staging.XXXXXX")

    raccoon_download_tree "$commit"
    raccoon_install_helpers "$RACCOON_STAGING/tree"
    raccoon_copy_mole_settings
    raccoon_activate "$commit"
    raccoon_link_launchers
    raccoon_print_summary "$commit"
}

# Runs when executed or piped; sourcing only loads the functions for tests. Kept
# last so a truncated download never reaches it.
[[ -n "${BASH_SOURCE[0]:-}" && "${BASH_SOURCE[0]}" != "$0" ]] || raccoon_main
