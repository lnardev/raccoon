#!/usr/bin/env bats

# The npm package: built by scripts/publish_npm.sh from a throwaway checkout and
# installed by the real npm, offline, into a temporary prefix.
# shellcheck disable=SC2016,SC2030,SC2031  # single-quoted shell bodies, per-test HOME

setup_file() {
	PROJECT_ROOT="$(cd "${BATS_TEST_DIRNAME}/.." && pwd)"
	export PROJECT_ROOT
	command -v npm > /dev/null 2>&1 || skip "needs npm"
	VERSION_NUMBER=$(sed -n 's/^VERSION="\(.*\)"$/\1/p' "$PROJECT_ROOT/mole")
	export VERSION_NUMBER

	local repo="$BATS_FILE_TMPDIR/repo" stubs="$BATS_FILE_TMPDIR/build-stubs"
	mkdir -p "$repo/scripts" "$repo/bin" "$stubs"
	cp -R "$PROJECT_ROOT/mole" "$PROJECT_ROOT/ra" "$PROJECT_ROOT/raccoon" "$PROJECT_ROOT/raccoon-install.sh" \
		"$PROJECT_ROOT/lib" "$PROJECT_ROOT/packaging" "$PROJECT_ROOT/LICENSE" "$PROJECT_ROOT/README.md" "$repo/"
	cp "$PROJECT_ROOT"/bin/*.sh "$repo/bin/"
	cp "$PROJECT_ROOT/scripts/publish_npm.sh" "$repo/scripts/"
	printf '#!/bin/sh\nexit 0\n' > "$repo/scripts/check_release_minos.sh"
	chmod +x "$repo/scripts/check_release_minos.sh"
	git -C "$repo" init -q
	git -C "$repo" add -A
	git -C "$repo" -c user.email=t@example.invalid -c user.name=t commit -qm init

	printf '#!/bin/sh\nmkdir -p bin\nfor n in analyze status; do for a in arm64 amd64; do printf "#!/bin/sh\\necho $n\\n" > "bin/$n-darwin-$a"; done; done\n' > "$stubs/make"
	printf '#!/bin/sh\n# lipo -create <a> <b> -output <out>\ncp "$2" "$5"\n' > "$stubs/lipo"
	chmod +x "$stubs"/*
	env HOME="$BATS_FILE_TMPDIR" PATH="$stubs:$PATH" /bin/bash "$repo/scripts/publish_npm.sh" --pack "$BATS_FILE_TMPDIR/out" >&2
	env HOME="$BATS_FILE_TMPDIR" npm install -g --offline --no-audit --no-fund \
		--prefix "$BATS_FILE_TMPDIR/prefix" "$BATS_FILE_TMPDIR/out/raccoon-sweep-$VERSION_NUMBER.tgz" >&2
}

setup() {
	TEST_ROOT="$(mktemp -d "${BATS_TEST_TMPDIR}/npm.XXXXXX")"
	export TEST_ROOT
	export HOME="$TEST_ROOT/home"
	export STUBS="$TEST_ROOT/stubs"
	PREFIX="$TEST_ROOT/opt/homebrew"
	mkdir -p "$HOME" "$STUBS" "$PREFIX"
	PREFIX="$(cd -P "$PREFIX" && pwd)"
	cp -R "$BATS_FILE_TMPDIR/prefix/." "$PREFIX/"
	PACKAGE="$PREFIX/lib/node_modules/raccoon-sweep"
	# npm: "view" answers $NPM_LATEST, everything else is recorded.
	cat > "$STUBS/npm" <<'STUB'
#!/bin/sh
if [ "$1" = view ]; then
    [ -n "$NPM_LATEST" ] || exit 1
    echo "$NPM_LATEST"
    exit 0
fi
echo "$*" >> "$TEST_ROOT/npm.log"
exit "${NPM_STATUS:-0}"
STUB
	local tool
	for tool in brew sudo curl; do
		printf '#!/bin/sh\necho "%s $*" >> "%s/forbidden.log"\nexit 1\n' "$tool" "$TEST_ROOT" > "$STUBS/$tool"
	done
	chmod +x "$STUBS"/*
}

ra_npm() {
	run env PATH="$STUBS:$PATH" MOLE_TEST_NO_AUTH=1 "$PREFIX/bin/ra" "$@" < /dev/null
}

@test "the package installs ra, raccoon and runnable helpers" {
	[ -x "$PREFIX/bin/ra" ] && [ -x "$PREFIX/bin/raccoon" ]
	[ -x "$PACKAGE/bin/analyze-go" ] && [ -x "$PACKAGE/bin/status-go" ]
	[ -f "$PACKAGE/.raccoon_npm" ]
	[ ! -e "$PACKAGE/tests" ] && [ ! -e "$PACKAGE/cmd" ]
	grep -q "\"version\": \"$VERSION_NUMBER\"" "$PACKAGE/package.json"
}

@test "ra --version reports an npm install, even under a Homebrew prefix" {
	ra_npm --version
	[ "$status" -eq 0 ] || { echo "$output"; return 1; }
	[[ "$output" == *"Raccoon version $VERSION_NUMBER"* ]] || return 1
	[[ "$output" == *"Install: npm"* ]] || { echo "$output"; return 1; }
}

@test "ra update on the latest version installs nothing" {
	NPM_LATEST="$VERSION_NUMBER" ra_npm update
	[ "$status" -eq 0 ] || { echo "$output"; return 1; }
	[[ "$output" == *"Already on latest version, $VERSION_NUMBER"* ]] || return 1
	[ ! -e "$TEST_ROOT/npm.log" ]
}

@test "ra update asks npm for the new version in the same prefix" {
	NPM_LATEST=99.0.0 ra_npm update
	[ "$status" -eq 0 ] || { echo "$output"; return 1; }
	[ "$(cat "$TEST_ROOT/npm.log")" = "install -g --prefix $PREFIX raccoon-sweep@latest" ] || { cat "$TEST_ROOT/npm.log"; return 1; }
	[ ! -e "$TEST_ROOT/forbidden.log" ]
}

@test "ra update --force reinstalls the same version" {
	NPM_LATEST="$VERSION_NUMBER" ra_npm update --force
	[ "$status" -eq 0 ] || { echo "$output"; return 1; }
	grep -q "raccoon-sweep@latest" "$TEST_ROOT/npm.log"
}

@test "ra update installs nothing when npm cannot be asked" {
	NPM_LATEST="" ra_npm update
	[ "$status" -eq 1 ] || { echo "$output"; return 1; }
	[[ "$output" == *"Unable to check for updates"* ]] || return 1
	[ ! -e "$TEST_ROOT/npm.log" ]
}

@test "a failed npm update says what to run" {
	NPM_LATEST=99.0.0 NPM_STATUS=1 ra_npm update
	[ "$status" -eq 1 ] || { echo "$output"; return 1; }
	[[ "$output" == *"npm install -g raccoon-sweep@latest"* ]]
}

@test "ra remove leaves the package to npm" {
	ra_npm remove
	[ "$status" -eq 1 ] || { echo "$output"; return 1; }
	[[ "$output" == *"npm uninstall -g raccoon-sweep"* ]] || return 1
	[ -d "$PACKAGE" ] && [ -x "$PREFIX/bin/ra" ]
	ra_npm remove --dry-run
	[ "$status" -eq 0 ]
}

@test "the first command copies Mole's protections once" {
	mkdir -p "$HOME/.config/mole"
	echo "$HOME/keep-me" > "$HOME/.config/mole/whitelist"
	ra_npm history
	ra_npm touchid status
	[ "$(cat "$HOME/.config/raccoon/whitelist")" = "$HOME/keep-me" ] || { echo "$output"; return 1; }
	[ "$(cat "$HOME/.config/mole/whitelist")" = "$HOME/keep-me" ]

	rm "$HOME/.config/raccoon/whitelist"
	ra_npm touchid status
	[ ! -e "$HOME/.config/raccoon/whitelist" ]
}

@test "unreadable Mole protections stop a cleaning command but not help" {
	mkdir -p "$HOME/.config/mole"
	ln -s "$HOME/unmounted/whitelist" "$HOME/.config/mole/whitelist"
	ra_npm clean --dry-run
	[ "$status" -ne 0 ] || { echo "$output"; return 1; }
	[[ "$output" == *"whitelist"* ]] || return 1
	[[ "$output" != *"Clean Your Mac"* ]] || return 1
	[ ! -e "$HOME/.config/raccoon/.mole_settings_copied" ]
	ra_npm --help
	[ "$status" -eq 0 ]
}

@test "publishing refuses without the version tag and publishes nothing" {
	git -C "$BATS_FILE_TMPDIR/repo" remote get-url origin > /dev/null 2>&1 ||
		git -C "$BATS_FILE_TMPDIR/repo" remote add origin "$BATS_FILE_TMPDIR/repo"
	run env PATH="$STUBS:$PATH" /bin/bash "$BATS_FILE_TMPDIR/repo/scripts/publish_npm.sh"
	[ "$status" -eq 1 ] || { echo "$output"; return 1; }
	[[ "$output" == *"V$VERSION_NUMBER"* ]] || return 1
	[ ! -e "$TEST_ROOT/npm.log" ]
	run env PATH="$STUBS:$PATH" /bin/bash "$BATS_FILE_TMPDIR/repo/scripts/publish_npm.sh" --help
	[ "$status" -eq 1 ] || return 1
	[[ "$output" == *"Usage:"* ]]
}
