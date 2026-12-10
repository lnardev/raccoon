#!/usr/bin/env bash
# Publish Raccoon's own analyze and status binaries.
#
#   scripts/publish_helpers.sh           build, upload to a release, write helpers.sha256
#   scripts/publish_helpers.sh --check   fail when the Go sources are newer than helpers.sha256
#
# raccoon-install.sh downloads the release named in helpers.sha256 and verifies
# against the checksums in that file, which travel with the commit. Commit it
# after publishing. The release is named after the Go sources, so unchanged
# sources never need a new one.

set -euo pipefail

REPO="lnardev/raccoon"
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SOURCES=(cmd internal go.mod go.sum ':(exclude)*_test.go')
cd "$ROOT"

fail() {
    printf '%s\n' "$@" >&2
    exit 1
}

# Publishing is public, so a typo or --help must not fall through to it.
[[ $# -eq 0 || ($# -eq 1 && "$1" == "--check") ]] ||
    fail "Usage: scripts/publish_helpers.sh [--check]"

release_tag() {
    local hash
    hash=$(git ls-files -s -- "${SOURCES[@]}" | shasum -a 256)
    printf 'helpers-%s\n' "${hash:0:12}"
}

tag=$(release_tag)

if [[ "${1:-}" == "--check" ]]; then
    grep -qx "# tag $tag" helpers.sha256 2> /dev/null ||
        fail "helpers.sha256 does not match the Go sources. Run scripts/publish_helpers.sh, then commit it."
    exit 0
fi

[[ -z "$(git status --porcelain -- "${SOURCES[@]}")" ]] ||
    fail "The Go sources have uncommitted changes. Commit them, then publish."
if gh release view "$tag" --repo "$REPO" > /dev/null 2>&1; then
    fail "Release $tag already exists in $REPO and is not overwritten." \
        "To publish it again, delete it first: gh release delete $tag --repo $REPO"
fi

make release-arm64 release-amd64
assets=()
for name in analyze status; do
    for arch in arm64 amd64; do
        scripts/check_release_minos.sh "bin/$name-darwin-$arch"
        assets+=("bin/$name-darwin-$arch")
    done
done

manifest=$(
    echo "# tag $tag"
    cd bin && shasum -a 256 "${assets[@]#bin/}"
)
gh release create "$tag" "${assets[@]}" --repo "$REPO" --latest=false \
    --title "Raccoon helpers ${tag#helpers-}" --notes "analyze and status binaries for raccoon-install.sh."
printf '%s\n' "$manifest" > helpers.sha256
echo "Published $tag. Commit helpers.sha256."
