#!/usr/bin/env bash
# Publish Raccoon to npm as raccoon-sweep.
#
#   scripts/publish_npm.sh                build and publish the V<version> release
#   scripts/publish_npm.sh --pack <dir>   build the tarball into <dir>, publish nothing
#
# The package holds the committed shell tree and universal analyze and status
# binaries, so installing it downloads nothing else and runs no install script.
# The version is the one in `mole`. Publish only after its GitHub release exists,
# so both channels ship the same commit.

set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

fail() {
    printf '%s\n' "$@" >&2
    exit 1
}

# Publishing is public, so a typo or --help must not fall through to it.
pack_dir=""
if [[ $# -eq 2 && "$1" == "--pack" ]]; then
    mkdir -p "$2"
    pack_dir="$(cd "$2" && pwd)"
elif [[ $# -ne 0 ]]; then
    fail "Usage: scripts/publish_npm.sh [--pack <dir>]"
fi

version=$(sed -n 's/^VERSION="\(.*\)"$/\1/p' mole)
[[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || fail "mole has no VERSION=\"x.y.z\" line."

if [[ -z "$pack_dir" ]]; then
    [[ -z "$(git status --porcelain --untracked-files=no)" ]] ||
        fail "The checkout has uncommitted changes. Commit them, then publish."
    released=$(git ls-remote origin "refs/tags/V$version" | cut -f1)
    [[ "$released" == "$(git rev-parse HEAD)" ]] ||
        fail "V$version on origin is not this commit. Publish that GitHub release from here first."
fi

stage=$(mktemp -d "${TMPDIR:-/tmp}/raccoon-npm.XXXXXX")
trap 'rm -rf "$stage"' EXIT # SAFE: staging directory this run created with mktemp

git archive HEAD mole ra raccoon-install.sh lib 'bin/*.sh' LICENSE README.md | tar -x -C "$stage"
sed "s/__VERSION__/$version/" packaging/npm/package.json > "$stage/package.json"
: > "$stage/.raccoon_npm"

make release-arm64 release-amd64
for name in analyze status; do
    for arch in arm64 amd64; do
        scripts/check_release_minos.sh "bin/$name-darwin-$arch"
    done
    lipo -create "bin/$name-darwin-arm64" "bin/$name-darwin-amd64" -output "$stage/bin/$name-go"
    chmod +x "$stage/bin/$name-go"
done

cd "$stage"
if [[ -n "$pack_dir" ]]; then
    npm pack --pack-destination "$pack_dir"
else
    npm publish --access public
    printf 'Published raccoon-sweep %s.\n' "$version"
fi
