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
	HELPERS="$WEB/github.com/lnardev/raccoon/releases/download/helpers-000000000001"
	make_stubs
	serve_binaries
	serve_commit "$SHA_ONE"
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

# Publish the working tree as a commit on the fork and release it as $2.
serve_commit() {
	push_main "$1"
	publish_release "$1" "${2:-V1.0.0}"
}

publish_release() {
	mkdir -p "$WEB/api.github.com/repos/lnardev/raccoon/releases" "$WEB/api.github.com/repos/lnardev/raccoon/commits/tags"
	printf '{"tag_name":"%s"}\n' "$2" > "$WEB/api.github.com/repos/lnardev/raccoon/releases/latest"
	printf '{"sha":"%s"}\n' "$1" > "$WEB/api.github.com/repos/lnardev/raccoon/commits/tags/$2"
}

# The tip of main, released or not.
push_main() {
	local sha="$1" tree="$TEST_ROOT/tree/raccoon-$1"
	mkdir -p "$tree" "$WEB/api.github.com/repos/lnardev/raccoon/commits" "$WEB/github.com/lnardev/raccoon/archive"
	cp -R "$PROJECT_ROOT/mole" "$PROJECT_ROOT/ra" "$PROJECT_ROOT/raccoon" \
		"$PROJECT_ROOT/lib" "$PROJECT_ROOT/bin" "$PROJECT_ROOT/install.sh" \
		"$PROJECT_ROOT/raccoon-install.sh" "$tree/"
	rm -f "$tree"/bin/*-go "$tree"/bin/*-darwin-*
	cp "$TEST_ROOT/helpers.sha256" "$tree/"
	tar -czf "$WEB/github.com/lnardev/raccoon/archive/$sha.tar.gz" -C "$TEST_ROOT/tree" "raccoon-$sha"
	printf '{"sha":"%s"}\n' "$sha" > "$WEB/api.github.com/repos/lnardev/raccoon/commits/main"
	mkdir -p "$WEB/raw.githubusercontent.com/lnardev/raccoon/$sha"
	cp "$PROJECT_ROOT/raccoon-install.sh" "$WEB/raw.githubusercontent.com/lnardev/raccoon/$sha/"
}

serve_binaries() {
	local name arch
	mkdir -p "$HELPERS"
	echo "# tag helpers-000000000001" > "$TEST_ROOT/helpers.sha256"
	for name in analyze status; do
		for arch in arm64 amd64; do
			printf '#!/bin/sh\necho %s\n' "$name" > "$HELPERS/$name-darwin-$arch"
			(cd "$HELPERS" && shasum -a 256 "$name-darwin-$arch" >> "$TEST_ROOT/helpers.sha256")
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

@test "installs the latest release, not the unreleased tip of main" {
	push_main "$SHA_TWO"
	run_installer
	[ "$status" -eq 0 ] || { echo "$output"; return 1; }
	[ "$(installed_commit)" = "$SHA_ONE" ]
}

@test "without a readable release nothing is installed" {
	rm "$WEB/api.github.com/repos/lnardev/raccoon/releases/latest"
	run_installer
	[ "$status" -ne 0 ] || return 1
	[[ "$output" == *"Could not read the latest Raccoon release"* ]] || { echo "$output"; return 1; }
	[ ! -e "$APP/current" ]
}

@test "a latest release that is not a V version is refused" {
	local tag
	for tag in helpers-000000000001 v1.0.0 V1.0 V1.0.0-linux; do
		publish_release "$SHA_ONE" "$tag"
		run_installer
		[ "$status" -ne 0 ] || { echo "$tag"; return 1; }
		[[ "$output" == *"$tag is not a version"* ]] || { echo "$output"; return 1; }
		[ ! -e "$APP/current" ] || return 1
	done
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
	printf 'tampered\n' >> "$HELPERS/analyze-darwin-arm64"
	printf 'tampered\n' >> "$HELPERS/analyze-darwin-amd64"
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

run_ra() {
	run env PATH="$STUBS:$PATH" "$HOME/.local/bin/ra" "$@"
}

install_and_forget_downloads() {
	run_installer
	[ "$status" -eq 0 ] || { echo "$output"; return 1; }
	rm "$TEST_ROOT/curl.log"
}

@test "ra update on the latest release downloads no installer" {
	install_and_forget_downloads
	run_ra update
	[ "$status" -eq 0 ] || { echo "$output"; return 1; }
	[[ "$output" == *"Already on latest version, 1.0.0"* ]] || { echo "$output"; return 1; }
	run grep -v '^https://api.github.com/repos/lnardev/raccoon/' "$TEST_ROOT/curl.log"
	[ "$status" -eq 1 ]
}

@test "ra update installs the new release from the fork only" {
	install_and_forget_downloads
	serve_commit "$SHA_TWO"
	run_ra update
	[ "$status" -eq 0 ] || { echo "$output"; return 1; }
	[ "$(installed_commit)" = "$SHA_TWO" ]
	run grep -E 'tw93/[Mm]ole/(main|archive)|raw\.githubusercontent\.com/tw93' "$TEST_ROOT/curl.log"
	[ "$status" -eq 1 ]
}

@test "ra update, --force and --nightly ignore unreleased commits on main" {
	install_and_forget_downloads
	push_main "$SHA_TWO"
	local flag
	for flag in "" --force --nightly; do
		run_ra update $flag
		[ "$status" -eq 0 ] || { echo "$flag: $output"; return 1; }
		[ "$(installed_commit)" = "$SHA_ONE" ] || { echo "$flag"; return 1; }
	done
	run grep -E "commits/main|$SHA_TWO" "$TEST_ROOT/curl.log"
	[ "$status" -eq 1 ]
}

@test "ra update --force reinstalls the latest release" {
	install_and_forget_downloads
	run_ra update --force
	[ "$status" -eq 0 ] || { echo "$output"; return 1; }
	grep -q "/$SHA_ONE/raccoon-install.sh" "$TEST_ROOT/curl.log"
}

@test "ra update changes nothing when the latest release cannot be read" {
	install_and_forget_downloads
	rm "$WEB/api.github.com/repos/lnardev/raccoon/releases/latest"
	run_ra update
	[ "$status" -eq 1 ] || return 1
	[[ "$output" == *"Unable to check for updates"* ]] || return 1
	[ "$(installed_commit)" = "$SHA_ONE" ]
}

@test "a failed ra update keeps the installed copy and says how to reinstall" {
	install_and_forget_downloads
	serve_commit "$SHA_TWO"
	rm "$WEB/github.com/lnardev/raccoon/archive/$SHA_TWO.tar.gz"
	run_ra update
	[ "$status" -eq 1 ] || return 1
	[[ "$output" == *"curl -fsSL https://raw.githubusercontent.com/lnardev/raccoon/main/raccoon-install.sh | bash"* ]] || return 1
	[ "$(installed_commit)" = "$SHA_ONE" ]
}

@test "an installed copy shows no upstream update notice" {
	install_and_forget_downloads
	mkdir -p "$HOME/.cache/mole"
	printf 'Update 999.0.0 available, run ra update\n' > "$HOME/.cache/mole/update_message"
	run env PATH="$STUBS:$PATH" /bin/bash -c '
		SCRIPT_DIR="$1"
		VERSION="$2"
		source "$SCRIPT_DIR/lib/core/common.sh"
		source "$SCRIPT_DIR/lib/manage/update.sh"
		check_for_updates
		read_update_message_cache "$HOME/.cache/mole/update_message"
	' _ "$APP/current" "$VERSION_NUMBER"
	[ "$status" -eq 0 ] || { echo "$output"; return 1; }
	[ -z "$output" ] || { echo "$output"; return 1; }
	[ ! -e "$TEST_ROOT/curl.log" ]
}

# Piped Enter confirms only because test mode drives the prompt.
run_remove() {
	run env PATH="$STUBS:$PATH" MOLE_TEST_MODE=1 /bin/bash -c 'printf "%s" "$1" | "$HOME/.local/bin/ra" remove "${@:2}"' _ "$@"
}

install_beside_mole() {
	run_installer
	[ "$status" -eq 0 ] || { echo "$output"; return 1; }
	mkdir -p "$HOME/.config/mole" "$HOME/Library/Logs/mole"
	echo "keep" > "$HOME/.config/mole/whitelist"
	echo "upstream" > "$HOME/.local/bin/mole"
}

@test "ra remove deletes only Raccoon and leaves Mole, its config and logs" {
	install_beside_mole
	run_remove $'\n'
	[ "$status" -eq 0 ] || { echo "$output"; return 1; }
	[ ! -e "$APP" ]
	[ ! -L "$HOME/.local/bin/ra" ]
	[ ! -L "$HOME/.local/bin/raccoon" ]
	[ "$(cat "$HOME/.local/bin/mole")" = "upstream" ]
	[ "$(cat "$HOME/.config/mole/whitelist")" = "keep" ]
	grep -q "REMOVED $APP" "$HOME/Library/Logs/raccoon/operations.log"
	[ ! -e "$TEST_ROOT/forbidden.log" ]
}

@test "ra remove takes Raccoon's completion with it and leaves Mole's" {
	install_beside_mole
	# shellcheck disable=SC2016 # Literal shell configuration, not execution.
	printf '%s\n' '# Mole shell completion' 'eval "$(mole completion zsh)"' '# Raccoon shell completion' 'eval "$(ra completion zsh)"' > "$HOME/.zshrc"
	mkdir -p "$HOME/.config/fish/completions"
	echo "# Completions for mole" > "$HOME/.config/fish/completions/mole.fish"
	echo "# Completions for ra (Raccoon)" > "$HOME/.config/fish/completions/ra.fish"
	echo "# another tool named raccoon" > "$HOME/.config/fish/completions/raccoon.fish"
	run_remove $'\n'
	[ "$status" -eq 0 ] || { echo "$output"; return 1; }
	# shellcheck disable=SC2016 # Assert literal shell configuration.
	[ "$(cat "$HOME/.zshrc")" = "$(printf '%s\n' '# Mole shell completion' 'eval "$(mole completion zsh)"')" ]
	[ -e "$HOME/.config/fish/completions/mole.fish" ]
	[ -e "$HOME/.config/fish/completions/raccoon.fish" ]
	[ ! -e "$HOME/.config/fish/completions/ra.fish" ]
}

@test "ra --version names Raccoon" {
	install_and_forget_downloads
	run_ra --version
	[[ "$output" == *"Raccoon version "* ]] || { echo "$output"; return 1; }
}

@test "ra remove --dry-run lists the links and removes nothing" {
	install_beside_mole
	run_remove "" --dry-run
	[ "$status" -eq 0 ] || { echo "$output"; return 1; }
	[[ "$output" == *"$HOME/.local/bin/ra"* ]] || return 1
	[ -d "$APP/current" ]
	[ -L "$HOME/.local/bin/ra" ]
}

# A pipe cannot carry ESC past drain_pending_input, so stub the drain.
@test "the removal confirmation accepts Enter only" {
	run env MOLE_TEST_MODE=1 /bin/bash -c '
		source "$1/lib/core/common.sh"
		source "$1/lib/manage/remove.sh"
		drain_pending_input() { :; }
		for key in $'\''\e'\'' n; do
			if printf "%s" "$key" | _remove_confirm > /dev/null; then exit 1; fi
		done
		printf "\n" | _remove_confirm > /dev/null
	' _ "$PROJECT_ROOT"
	[ "$status" -eq 0 ] || { echo "$output"; return 1; }
}

@test "ra remove keeps a launcher that no longer points at Raccoon" {
	install_beside_mole
	ln -sfn "$HOME/.local/bin/mole" "$HOME/.local/bin/raccoon"
	run_remove $'\n'
	[ "$status" -eq 0 ] || { echo "$output"; return 1; }
	[ "$(readlink "$HOME/.local/bin/raccoon")" = "$HOME/.local/bin/mole" ]
	[ ! -e "$APP" ]
}

@test "ra remove without a terminal removes nothing" {
	install_beside_mole
	run env PATH="$STUBS:$PATH" MOLE_TEST_MODE=0 "$HOME/.local/bin/ra" remove < /dev/null
	[ "$status" -eq 1 ] || { echo "$output"; return 1; }
	[[ "$output" == *"interactive terminal"* ]] || return 1
	[ -d "$APP/current" ]
}

@test "ra remove refuses a Raccoon folder that is a symlink" {
	install_beside_mole
	mv "$APP" "$TEST_ROOT/elsewhere"
	ln -s "$TEST_ROOT/elsewhere" "$APP"
	run_remove $'\n'
	[ "$status" -eq 1 ] || { echo "$output"; return 1; }
	[[ "$output" == *"symlink"* ]] || return 1
	[ -d "$TEST_ROOT/elsewhere/versions" ]
}

@test "install works with a GNU-style mv earlier in PATH" {
	printf '#!/bin/sh\ncase "$1" in -*h*) echo "mv: invalid option -- h" >&2; exit 1 ;; esac\nexec /bin/mv "$@"\n' > "$STUBS/mv"
	chmod +x "$STUBS/mv"
	run_installer
	[ "$status" -eq 0 ] || { echo "$output"; return 1; }
	[ "$(installed_commit)" = "$SHA_ONE" ]
}

# The drain runs inside the confirmation, so it stands for "while the prompt waited".
@test "ra remove keeps a launcher replaced while it waited for confirmation" {
	install_beside_mole
	run env MOLE_TEST_MODE=1 /bin/bash -c '
		SCRIPT_DIR="$1"
		source "$SCRIPT_DIR/lib/core/common.sh"
		source "$SCRIPT_DIR/lib/manage/remove.sh"
		drain_pending_input() { rm -f "$HOME/.local/bin/ra"; echo other > "$HOME/.local/bin/ra"; }
		printf "\n" | remove_raccoon_install false
	' _ "$APP/current"
	[ "$status" -eq 0 ] || { echo "$output"; return 1; }
	[ "$(cat "$HOME/.local/bin/ra")" = "other" ]
	[ ! -e "$APP" ]
}

@test "ra update records the rebuild in the operation log" {
	install_and_forget_downloads
	serve_commit "$SHA_TWO"
	run_ra update
	[ "$status" -eq 0 ] || { echo "$output"; return 1; }
	grep -q "REBUILT $APP (updated to ${SHA_TWO:0:7})" "$HOME/Library/Logs/raccoon/operations.log"
}

@test "ra update does not claim nothing changed after the new version is active" {
	install_and_forget_downloads
	serve_commit "$SHA_TWO"
	chmod a-w "$HOME/.local/bin"
	run_ra update
	chmod u+w "$HOME/.local/bin"
	[ "$status" -eq 1 ] || { echo "$output"; return 1; }
	[ "$(installed_commit)" = "$SHA_TWO" ]
	[[ "$output" != *"was not changed"* ]] || return 1
	[[ "$output" == *"${SHA_TWO:0:7} is installed, but the installer did not finish"* ]] || return 1
}

@test "the helpers come from the fork's release and nothing comes from tw93" {
	run_installer
	[ "$status" -eq 0 ] || { echo "$output"; return 1; }
	grep -q "github.com/lnardev/raccoon/releases/download/helpers-000000000001/analyze-darwin-" "$TEST_ROOT/curl.log"
	run grep tw93 "$TEST_ROOT/curl.log"
	[ "$status" -eq 1 ]
}

@test "an unpublished helpers release changes nothing and says what to do" {
	rm "$HELPERS"/status-darwin-*
	run_installer
	[ "$status" -ne 0 ] || return 1
	[[ "$output" == *"helpers-000000000001"* ]] || return 1
	[[ "$output" == *"publish_helpers.sh"* ]] || return 1
	[ ! -e "$APP/current" ]
}

@test "a missing or malformed helpers.sha256 aborts" {
	: > "$TEST_ROOT/helpers.sha256"
	serve_commit "$SHA_TWO"
	run_installer
	[ "$status" -ne 0 ] || return 1
	[[ "$output" == *"helpers.sha256"* ]] || return 1
	[ ! -e "$APP/current" ]
	run grep releases/download "$TEST_ROOT/curl.log"
	[ "$status" -eq 1 ]
}

# A throwaway checkout with stubbed make and gh, so publishing touches nothing.
publish_repo() {
	REPO="$TEST_ROOT/repo"
	mkdir -p "$REPO/scripts" "$REPO/cmd/status" "$REPO/internal"
	cp "$PROJECT_ROOT/scripts/publish_helpers.sh" "$REPO/scripts/"
	echo "package main" > "$REPO/cmd/status/main.go"
	echo "module x" > "$REPO/go.mod"
	: > "$REPO/go.sum"
	git -C "$REPO" init -q
	git -C "$REPO" add -A
	git -C "$REPO" -c user.email=t@example.invalid -c user.name=t commit -qm init
	printf '#!/bin/sh\nmkdir -p bin\nfor n in analyze status; do for a in arm64 amd64; do echo "$n$a" > "bin/$n-darwin-$a"; done; done\n' > "$STUBS/make"
	printf '#!/bin/sh\necho "$*" >> "%s/gh.log"\n[ "$2" = view ] && exit "${GH_VIEW_STATUS:-1}"\nexit 0\n' "$TEST_ROOT" > "$STUBS/gh"
	chmod +x "$STUBS/make" "$STUBS/gh"
	printf '#!/bin/sh\nexit 0\n' > "$REPO/scripts/check_release_minos.sh"
	chmod +x "$REPO/scripts/check_release_minos.sh"
}

publish() {
	run env PATH="$STUBS:$PATH" /bin/bash "$REPO/scripts/publish_helpers.sh" "$@"
}

@test "publishing uploads four binaries and records their checksums" {
	publish_repo
	publish
	[ "$status" -eq 0 ] || { echo "$output"; return 1; }
	grep -q "^# tag helpers-[0-9a-f]\{12\}$" "$REPO/helpers.sha256"
	[ "$(grep -c -- '-darwin-' "$REPO/helpers.sha256")" -eq 4 ]
	(cd "$REPO/bin" && grep -v '^#' ../helpers.sha256 | shasum -a 256 -c -)
	grep -q "release create helpers-" "$TEST_ROOT/gh.log"

	publish --check
	[ "$status" -eq 0 ]
}

@test "publish --check fails when the Go sources changed since publishing" {
	publish_repo
	publish
	echo "// change" >> "$REPO/cmd/status/main.go"
	git -C "$REPO" add -A
	publish --check
	[ "$status" -eq 1 ] || return 1
	[[ "$output" == *"publish_helpers.sh"* ]]
}

@test "publish_helpers.sh publishes nothing on an unknown argument" {
	publish_repo
	local arg
	for arg in --help --chek -n; do
		publish "$arg"
		[ "$status" -eq 1 ] || { echo "$arg: $output"; return 1; }
		[[ "$output" == *"Usage:"* ]] || return 1
	done
	[ ! -e "$TEST_ROOT/gh.log" ]
	[ ! -e "$REPO/helpers.sha256" ]
}

@test "publishing refuses uncommitted Go changes and an existing release" {
	publish_repo
	echo "// dirty" >> "$REPO/cmd/status/main.go"
	publish
	[ "$status" -eq 1 ] || return 1
	[[ "$output" == *"Commit"* ]] || return 1
	[ ! -e "$TEST_ROOT/gh.log" ]

	git -C "$REPO" checkout -q -- cmd
	run env PATH="$STUBS:$PATH" GH_VIEW_STATUS=0 /bin/bash "$REPO/scripts/publish_helpers.sh"
	[ "$status" -eq 1 ] || return 1
	[[ "$output" == *"already exists"* ]] || return 1
	run grep "release create" "$TEST_ROOT/gh.log"
	[ "$status" -eq 1 ]
}

@test "installing copies Mole's protections once and leaves Mole's own" {
	mkdir -p "$HOME/.config/mole"
	echo "$HOME/keep-me" > "$HOME/.config/mole/whitelist"
	echo "/Users/x/Work" > "$HOME/.config/mole/purge_paths"
	run_installer
	[ "$status" -eq 0 ] || { echo "$output"; return 1; }
	[ "$(cat "$HOME/.config/raccoon/whitelist")" = "$HOME/keep-me" ]
	[ "$(cat "$HOME/.config/raccoon/purge_paths")" = "/Users/x/Work" ]
	[ "$(cat "$HOME/.config/mole/whitelist")" = "$HOME/keep-me" ]

	echo "mine" > "$HOME/.config/raccoon/whitelist"
	serve_commit "$SHA_TWO"
	run_installer
	[ "$status" -eq 0 ] || { echo "$output"; return 1; }
	[ "$(cat "$HOME/.config/raccoon/whitelist")" = "mine" ]
}

@test "settings that cannot be copied stop the install and leave nothing half copied" {
	mkdir -p "$HOME/.config/mole"
	echo "x" > "$HOME/.config/mole/whitelist"
	chmod 000 "$HOME/.config/mole/whitelist"
	run_installer
	chmod 600 "$HOME/.config/mole/whitelist"
	[ "$status" -ne 0 ] || return 1
	[ ! -e "$HOME/.config/raccoon" ]
	[ ! -e "$APP/current" ]
}

@test "a broken whitelist link stops the install instead of dropping the protections" {
	mkdir -p "$HOME/.config/mole"
	ln -s "$HOME/unmounted/whitelist" "$HOME/.config/mole/whitelist"
	run_installer
	[ "$status" -ne 0 ] || { echo "$output"; return 1; }
	[[ "$output" == *"whitelist"* ]] || return 1
	[ ! -e "$HOME/.config/raccoon" ]
	[ ! -e "$APP/current" ]
}

@test "a Mole settings folder that cannot be opened stops the install" {
	mkdir -p "$HOME/.config"
	rm -rf "$HOME/.config/mole"
	ln -s "$HOME/unmounted/mole" "$HOME/.config/mole"
	run_installer
	[ "$status" -ne 0 ] || { echo "$output"; return 1; }
	[ ! -e "$HOME/.config/raccoon" ]
	[ ! -e "$APP/current" ]
}

@test "an existing Raccoon folder still receives the missing settings, once" {
	mkdir -p "$HOME/.config/mole" "$HOME/.config/raccoon"
	echo "/keep" > "$HOME/.config/mole/whitelist"
	echo "/mole-work" > "$HOME/.config/mole/purge_paths"
	echo "/my-work" > "$HOME/.config/raccoon/purge_paths"
	run_installer
	[ "$status" -eq 0 ] || { echo "$output"; return 1; }
	[ "$(cat "$HOME/.config/raccoon/whitelist")" = "/keep" ]
	[ "$(cat "$HOME/.config/raccoon/purge_paths")" = "/my-work" ]

	rm "$HOME/.config/raccoon/whitelist"
	serve_commit "$SHA_TWO"
	run_installer
	[ "$status" -eq 0 ] || { echo "$output"; return 1; }
	[ ! -e "$HOME/.config/raccoon/whitelist" ]
}

@test "a linked Raccoon settings folder still receives the protections" {
	mkdir -p "$HOME/.config/mole" "$HOME/dotfiles/raccoon"
	echo "/keep" > "$HOME/.config/mole/whitelist"
	echo "/mole-work" > "$HOME/.config/mole/purge_paths"
	echo "/my-work" > "$HOME/dotfiles/raccoon/purge_paths"
	ln -s "$HOME/dotfiles/raccoon" "$HOME/.config/raccoon"
	run_installer
	[ "$status" -eq 0 ] || { echo "$output"; return 1; }
	[ -L "$HOME/.config/raccoon" ]
	[ "$(cat "$HOME/dotfiles/raccoon/whitelist")" = "/keep" ]
	[ "$(cat "$HOME/dotfiles/raccoon/purge_paths")" = "/my-work" ]
}

@test "the help does not offer unreleased builds" {
	install_and_forget_downloads
	local args
	for args in "--help" "update --help"; do
		# shellcheck disable=SC2086  # two words on purpose
		run_ra $args
		[ "$status" -eq 0 ] || { echo "$output"; return 1; }
		[[ "$output" != *"unreleased"* ]] || { echo "$args"; return 1; }
		[[ "$output" == *"Same as ra update"* ]] || { echo "$args"; return 1; }
	done
}
