#!/usr/bin/env bats

# raccoon-install.sh against a stubbed GitHub: curl serves fixtures from disk,
# so nothing here reaches the network, brew or sudo.
# shellcheck disable=SC2016,SC2030,SC2031  # single-quoted shell bodies, per-test HOME

setup_file() {
	PROJECT_ROOT="$(cd "${BATS_TEST_DIRNAME}/.." && pwd)"
	export PROJECT_ROOT
}

setup() {
	TEST_ROOT="$(mktemp -d "${BATS_TEST_TMPDIR}/raccoon.XXXXXX")"
	export TEST_ROOT
	export HOME="$TEST_ROOT/home"
	export WEB="$TEST_ROOT/web"
	export STUBS="$TEST_ROOT/stubs"
	mkdir -p "$HOME" "$WEB" "$STUBS"
	SHA_ONE="1111111111111111111111111111111111111111"
	SHA_TWO="2222222222222222222222222222222222222222"
	APP="$HOME/.local/share/raccoon"
	VERSION_NUMBER=$(sed -n 's/^VERSION="\(.*\)"$/\1/p' "$PROJECT_ROOT/mole")
	make_stubs
	serve_commit "$SHA_ONE"
	serve_binaries
}

make_stubs() {
	cat > "$STUBS/curl" <<'STUB'
#!/bin/bash
url="" out=""
while [[ $# -gt 0 ]]; do
    case "$1" in
        -o) out="$2"; shift ;;
        https://*) url="$1" ;;
    esac
    shift
done
echo "$url" >> "$TEST_ROOT/curl.log"
file="$WEB/${url#https://}"
[[ -f "$file" ]] || exit 22
if [[ -n "$out" ]]; then cp "$file" "$out"; else cat "$file"; fi
STUB
	local tool
	for tool in brew sudo; do
		printf '#!/bin/sh\necho "%s $*" >> "%s/forbidden.log"\nexit 1\n' "$tool" "$TEST_ROOT" > "$STUBS/$tool"
	done
	printf '#!/bin/sh\nexit 1\n' > "$STUBS/gh"
	chmod +x "$STUBS"/*
}

# Publish the working tree as the tip of the fork's main branch.
serve_commit() {
	local sha="$1" tree="$TEST_ROOT/tree/raccoon-$1"
	mkdir -p "$tree" "$WEB/api.github.com/repos/lnardev/raccoon/commits" "$WEB/github.com/lnardev/raccoon/archive"
	cp -R "$PROJECT_ROOT/mole" "$PROJECT_ROOT/ra" "$PROJECT_ROOT/raccoon" \
		"$PROJECT_ROOT/lib" "$PROJECT_ROOT/bin" "$PROJECT_ROOT/install.sh" "$tree/"
	rm -f "$tree"/bin/*-go "$tree"/bin/*-darwin-*
	tar -czf "$WEB/github.com/lnardev/raccoon/archive/$sha.tar.gz" -C "$TEST_ROOT/tree" "raccoon-$sha"
	printf '{"sha":"%s"}\n' "$sha" > "$WEB/api.github.com/repos/lnardev/raccoon/commits/main"
	mkdir -p "$WEB/raw.githubusercontent.com/lnardev/raccoon/$sha"
	cp "$PROJECT_ROOT/raccoon-install.sh" "$WEB/raw.githubusercontent.com/lnardev/raccoon/$sha/"
}

serve_binaries() {
	local dir="$WEB/github.com/tw93/mole/releases/download/V$VERSION_NUMBER" name arch
	mkdir -p "$dir"
	: > "$dir/SHA256SUMS"
	for name in analyze status; do
		for arch in arm64 amd64; do
			printf '#!/bin/sh\necho %s\n' "$name" > "$dir/$name-darwin-$arch"
			(cd "$dir" && shasum -a 256 "$name-darwin-$arch" >> SHA256SUMS)
		done
	done
}

run_installer() {
	run env PATH="$STUBS:$PATH" /bin/bash -c '/bin/bash < "$1"' _ "$PROJECT_ROOT/raccoon-install.sh"
}

installed_commit() {
	cat "$APP/current/.raccoon_commit"
}

@test "installs ra and raccoon from the fork without brew, sudo, mole or mo" {
	run_installer
	[ "$status" -eq 0 ] || { echo "$output"; return 1; }
	[ "$(installed_commit)" = "$SHA_ONE" ]
	[ "$(readlink "$HOME/.local/bin/ra")" = "$APP/current/ra" ]
	[ "$(readlink "$HOME/.local/bin/raccoon")" = "$APP/current/raccoon" ]
	[ ! -e "$HOME/.local/bin/mole" ]
	[ ! -e "$HOME/.local/bin/mo" ]
	[ -x "$APP/current/bin/analyze-go" ]
	[ -x "$APP/current/bin/status-go" ]
	[ ! -e "$TEST_ROOT/forbidden.log" ]

	run env PATH="$STUBS:$PATH" "$HOME/.local/bin/ra" --version
	[ "$status" -eq 0 ] || return 1
	[[ "$output" == *"$VERSION_NUMBER"* ]]
}

@test "a second install switches to the new commit and keeps only the previous one" {
	run_installer
	[ "$status" -eq 0 ] || return 1
	serve_commit "$SHA_TWO"
	run_installer
	[ "$status" -eq 0 ] || { echo "$output"; return 1; }
	[ "$(installed_commit)" = "$SHA_TWO" ]
	[ -d "$APP/versions/$SHA_ONE" ]

	serve_commit "3333333333333333333333333333333333333333"
	run_installer
	[ "$status" -eq 0 ] || return 1
	[ ! -e "$APP/versions/$SHA_ONE" ]
	[ -d "$APP/versions/$SHA_TWO" ]
}

@test "reinstalling the same commit does not delete the running copy" {
	run_installer
	[ "$status" -eq 0 ] || return 1
	run_installer
	[ "$status" -eq 0 ] || { echo "$output"; return 1; }
	[ "$(installed_commit)" = "$SHA_ONE" ]
	[ -d "$APP/versions/$SHA_ONE" ]
}

@test "a checksum mismatch aborts and leaves the installed version in place" {
	run_installer
	[ "$status" -eq 0 ] || return 1
	serve_commit "$SHA_TWO"
	printf 'tampered\n' >> "$WEB/github.com/tw93/mole/releases/download/V$VERSION_NUMBER/analyze-darwin-arm64"
	printf 'tampered\n' >> "$WEB/github.com/tw93/mole/releases/download/V$VERSION_NUMBER/analyze-darwin-amd64"
	run_installer
	[ "$status" -ne 0 ] || return 1
	[ "$(installed_commit)" = "$SHA_ONE" ]
	[ -z "$(find "$APP/versions" -name '.staging.*')" ]
}

@test "a failed download changes nothing" {
	rm "$WEB/github.com/lnardev/raccoon/archive/$SHA_ONE.tar.gz"
	run_installer
	[ "$status" -ne 0 ] || return 1
	[[ "$output" == *"Could not download"* ]] || return 1
	[ ! -e "$APP/current" ]
	[ ! -e "$HOME/.local/bin/ra" ]
}

@test "a truncated script runs nothing" {
	head -n 60 "$PROJECT_ROOT/raccoon-install.sh" > "$TEST_ROOT/half.sh"
	run env PATH="$STUBS:$PATH" /bin/bash -c '/bin/bash < "$1"' _ "$TEST_ROOT/half.sh"
	[ ! -e "$HOME/.local" ]
	[ ! -e "$TEST_ROOT/curl.log" ]
}

@test "an ra that is not Raccoon's is left alone" {
	mkdir -p "$HOME/.local/bin"
	echo "mine" > "$HOME/.local/bin/ra"
	run_installer
	[ "$status" -ne 0 ] || return 1
	[[ "$output" == *"is not Raccoon's"* ]] || return 1
	[[ "$output" == *"Move it away"* ]] || return 1
	[ "$(cat "$HOME/.local/bin/ra")" = "mine" ]
	[ ! -e "$TEST_ROOT/curl.log" ]
}

@test "refuses to run outside macOS" {
	printf '#!/bin/sh\necho Linux\n' > "$STUBS/uname"
	chmod +x "$STUBS/uname"
	run_installer
	[ "$status" -ne 0 ] || return 1
	[[ "$output" == *"macOS only"* ]] || return 1
	[ ! -e "$HOME/.local" ]
}

@test "refuses to run as root" {
	run /bin/bash -c 'source "$1"; raccoon_check_platform 0' _ "$PROJECT_ROOT/raccoon-install.sh"
	[ "$status" -ne 0 ] || return 1
	[[ "$output" == *"without sudo"* ]]
}

@test "works from a HOME with spaces and non-ASCII characters" {
	export HOME="$TEST_ROOT/mi casa ñ"
	APP="$HOME/.local/share/raccoon"
	mkdir -p "$HOME"
	run_installer
	[ "$status" -eq 0 ] || { echo "$output"; return 1; }
	run env PATH="$STUBS:$PATH" "$HOME/.local/bin/ra" --version
	[ "$status" -eq 0 ]
}

@test "says how to put ~/.local/bin on PATH only when it is missing" {
	run_installer
	[ "$status" -eq 0 ] || return 1
	[[ "$output" == *'export PATH="$HOME/.local/bin:$PATH"'* ]] || return 1

	run env PATH="$HOME/.local/bin:$STUBS:$PATH" /bin/bash -c '/bin/bash < "$1"' _ "$PROJECT_ROOT/raccoon-install.sh"
	[ "$status" -eq 0 ] || return 1
	[[ "$output" != *'export PATH='* ]]
}

