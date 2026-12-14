#!/usr/bin/env bats

load helpers/common

setup_file() {
    mole_test_setup_home clean-json-home
    MOLE_TEST_MODE=1
    export MOLE_TEST_MODE
}

teardown_file() {
    mole_test_teardown_home
}

setup() {
    if [[ "$HOME" != "${BATS_TEST_DIRNAME}/tmp-"* ]]; then
        printf 'FATAL: HOME is not a test temp dir: %s\n' "$HOME" >&2
        return 1
    fi
    export TERM="xterm-256color"
    rm -rf "${HOME:?}"/*
    mkdir -p "$HOME/.config/raccoon"
}

# Source clean.sh, prepare a ledger, add the records the case writes, then print
# the JSON document. Records are: size_kb, item_count, size_known, section, path.
run_json_case() {
    local records="$1"
    run env HOME="$HOME" PROJECT_ROOT="$PROJECT_ROOT" MOLE_TEST_NO_AUTH=1 \
        /bin/bash --noprofile --norc << EOF
set -euo pipefail
source "\$PROJECT_ROOT/bin/clean.sh"
DRY_RUN=true
CLEAN_PREVIEW_FINAL_FILE="\$HOME/preview.txt"
prepare_clean_preview_file
record() {
    local identity
    mole_path_identity "\$5" identity
    printf '%s\0%s\0%s\0%s\0%s\0%s\0' "\$identity" "\$1" "\$2" "\$3" "\$4" "\$5" \
        >> "\$CLEAN_PREVIEW_LEDGER_FILE"
}
$records
emit_clean_preview_json
EOF
}

@test "clean preview JSON lists sections, rows and totals from the ledger" {
    run_json_case '
record 100 2 true "Section A" "/data/a"
record 0 1 false "Section A" "/data/b"
record 50 1 true "Section B" "/data/c"
'
    [ "$status" -eq 0 ] || { echo "$output"; return 1; }
    printf '%s\n' "$output" | python3 -c '
import json, sys
d = json.load(sys.stdin)
assert d["dry_run"] is True, d
assert d["total_bytes"] == 150 * 1024, d
assert d["total_items"] == 4, d
assert d["partial"] is True, d
a, b = d["sections"]
assert [a["name"], b["name"]] == ["Section A", "Section B"], d
assert a["items"][0] == {"path": "/data/a", "size_bytes": 100 * 1024, "items": 2, "covered_by": None}, a
assert b["items"][0]["path"] == "/data/c", b
'
}

@test "clean preview JSON reports an unknown size as null and leaves it out of the total" {
    run_json_case '
record 0 1 false "Section A" "/data/unknown"
record 10 1 true "Section A" "/data/known"
'
    [ "$status" -eq 0 ] || { echo "$output"; return 1; }
    printf '%s\n' "$output" | python3 -c '
import json, sys
d = json.load(sys.stdin)
rows = {r["path"]: r for r in d["sections"][0]["items"]}
assert rows["/data/unknown"]["size_bytes"] is None, rows
assert rows["/data/known"]["size_bytes"] == 10 * 1024, rows
assert d["total_bytes"] == 10 * 1024, d
assert d["partial"] is True, d
'
}

@test "clean preview JSON keeps a covered row but counts it once under its ancestor" {
    run_json_case '
record 100 1 true "Section A" "/data/p"
record 40 1 true "Section A" "/data/p/q"
'
    [ "$status" -eq 0 ] || { echo "$output"; return 1; }
    printf '%s\n' "$output" | python3 -c '
import json, sys
d = json.load(sys.stdin)
rows = {r["path"]: r for r in d["sections"][0]["items"]}
assert rows["/data/p/q"]["covered_by"] == "/data/p", rows
assert rows["/data/p"]["covered_by"] is None, rows
assert d["total_bytes"] == 100 * 1024, d
assert d["total_items"] == 1, d
assert d["partial"] is False, d
'
}

@test "clean preview JSON escapes quotes, backslashes, newlines and escape bytes in paths" {
    run_json_case '
record 1 1 true $'"'"'Odd "name"'"'"' $'"'"'/data/a"b\\c\nd\033[2Je'"'"'
'
    [ "$status" -eq 0 ] || { echo "$output"; return 1; }
    printf '%s\n' "$output" | python3 -c '
import json, sys
raw = sys.stdin.read()
assert "\x1b" not in raw, "raw escape byte reached the document"
d = json.loads(raw)
assert d["sections"][0]["name"] == "Odd \"name\"", d
assert d["sections"][0]["items"][0]["path"] == "/data/a\"b\\c\nd\x1b[2Je", d
'
}

@test "clean preview JSON for an empty ledger is a valid document with zero totals" {
    run_json_case ':'
    [ "$status" -eq 0 ] || { echo "$output"; return 1; }
    printf '%s\n' "$output" | python3 -c '
import json, sys
d = json.load(sys.stdin)
assert d["sections"] == [], d
assert d["total_bytes"] == 0 and d["total_items"] == 0, d
assert d["partial"] is False, d
'
}

# Run safe_clean for real on $1 files while sizing fails. $2 is the stub that
# makes it fail; $3 says whether the rows must be unsized ("null", a timeout) or
# keep their measured 0 ("measured", any other failure). Both are partial.
assert_sizing_failure() {
    local file_count="$1" failing_stub="$2" expected="$3"
    run_json_case "
$failing_stub
mkdir -p \"\$HOME/unsized\"
for ((n = 0; n < $file_count; n++)); do printf x > \"\$HOME/unsized/f\$n\"; done
safe_clean \"\$HOME/unsized\"/* 'Unsized' > /dev/null
"
    [ "$status" -eq 0 ] || { echo "$output"; return 1; }
    printf '%s\n' "$output" | python3 -c '
import json, sys
d = json.load(sys.stdin)
rows = [r for s in d["sections"] for r in s["items"]]
assert len(rows) == int(sys.argv[1]), d
want = None if sys.argv[2] == "null" else 0
assert all(r["size_bytes"] == want for r in rows), d
assert d["partial"] is True, d
' "$file_count" "$expected"
}

@test "clean preview JSON reports a timed-out size as null in every batch size" {
    assert_sizing_failure 2 'get_cleanup_path_size_kb() { return 124; }' null
    assert_sizing_failure 5 'get_cleanup_path_size_kb() { return 124; }' null
    assert_sizing_failure 25 '_cleanup_path_sizes_kb() { return 124; }' null
}

# Only a timeout makes a total a lower bound (.claude/rules/core.md), so another
# failure leaves the human preview as measured and marks the document alone.
@test "clean preview JSON is partial after a size fails without a timeout" {
    assert_sizing_failure 2 'get_cleanup_path_size_kb() { return 1; }' measured
    assert_sizing_failure 5 'get_cleanup_path_size_kb() { return 1; }' measured
    assert_sizing_failure 25 '_cleanup_path_sizes_kb() { return 1; }' measured
}

# Make sizing fail, run one cleaner for real, and assert the document is partial.
# These cleaners keep the human total as measured, so the row itself stays.
assert_cleaner_failure_is_partial() {
    local setup="$1" cleaner="$2"
    run_json_case "
get_path_size_kb() { return 1; }
$setup
$cleaner > /dev/null
"
    [ "$status" -eq 0 ] || { echo "$output"; return 1; }
    printf '%s\n' "$output" | python3 -c '
import json, sys
d = json.load(sys.stdin)
rows = [r for s in d["sections"] for r in s["items"]]
assert rows, d
assert d["partial"] is True, d
'
}

@test "clean preview JSON is partial after a failed Trash size" {
    assert_cleaner_failure_is_partial 'mkdir -p "$HOME/.Trash"; printf x > "$HOME/.Trash/old"' 'clean_trash'
}

@test "clean preview JSON is partial after a failed find-delete size" {
    assert_cleaner_failure_is_partial \
        'export MOLE_DRY_RUN=1; mkdir -p "$HOME/sweep"; printf x > "$HOME/sweep/old.log"' \
        'safe_find_delete "$HOME/sweep" "*.log" 0 f'
}

@test "clean preview JSON is partial after a scan was skipped" {
    local reporter
    for reporter in 'report_system_cleanup_budget_reached' '_container_cache_budget_note true Containers'; do
        run_json_case "$reporter > /dev/null"
        [ "$status" -eq 0 ] || { echo "$output"; return 1; }
        [[ "$output" == *'"partial": true'* ]] || { echo "$reporter: $output"; return 1; }
    done
}

@test "clean preview JSON is partial after a shared guard or silent scan gives up" {
    local reporter
    for reporter in \
        '_dev_report_process_guard_stop Cache Family "process state unknown"' \
        '_MOLE_CLEAN_GUARD_REASON="process state unknown"; mole_report_guard_stop Cache true' \
        'report_system_cleanup_incomplete "System logs" 1' \
        'mkdir -p "$HOME/sweep"; run_with_timeout() { return 124; }; safe_find_delete "$HOME/sweep" "*.log" 0 f || true'; do
        run_json_case "$reporter > /dev/null"
        [ "$status" -eq 0 ] || { echo "$output"; return 1; }
        [[ "$output" == *'"partial": true'* ]] || { echo "$reporter: $output"; return 1; }
    done
}

@test "clean preview JSON is partial when something is left out without a notice" {
    local reporter
    for reporter in \
        'mole_defer_cleanup_family "Chrome"' \
        '_MOLE_CLEAN_GUARD_REASON="Mail started"; mole_report_guard_stop Mail true' \
        'clean_orphaned_app_data' \
        'mkdir -p "$HOME/sw"; app_support_path_held_by_singleton() { return 0; }; clean_service_worker_cache Chrome "$HOME/sw"' \
        'adopt_sudo_session() { return 1; }; start_cleanup'; do
        run_json_case "$reporter > /dev/null"
        [ "$status" -eq 0 ] || { echo "$output"; return 1; }
        [[ "$output" == *'"partial": true'* ]] || { echo "$reporter: $output"; return 1; }
    done
}

@test "clean preview JSON stays complete when the system section is included" {
    run_json_case 'adopt_sudo_session() { return 0; }; start_cleanup > /dev/null'
    [ "$status" -eq 0 ] || { echo "$output"; return 1; }
    [[ "$output" == *'"partial": false'* ]] || { echo "$output"; return 1; }
}

# Every line that tells the user a scan was skipped or cut short must go through
# mole_echo_incomplete. A whitelisted path is the only skip that is not a gap.
@test "every skipped-scan notice marks the preview incomplete" {
    run python3 - "$PROJECT_ROOT" << 'PY'
import pathlib, re, sys
notice = re.compile(
    r'\b(echo|printf|mole_echo_incomplete)\b.*('
    r'(stopped|skipped) \(|timed out|time limit reached|slow/incomplete|partial coverage'
    r'|scan (incomplete|unavailable|failed|interrupted)|check unavailable|open-file check'
    r'|could not (bind|prepare|be resolved)|Unable to scan|probe failed'
    r'|multiple Xcode apps|DEVELOPER_DIR has no|grant Full Disk Access'
    r'|[Ss]kipped: |No permission|need sudo, run)'
)
deliberate = re.compile(r'skipped \(whitelist\)')
root = pathlib.Path(sys.argv[1])
files = [root / "bin/clean.sh", root / "lib/core/base.sh"]
files += sorted(p for p in (root / "lib/clean").glob("*.sh") if p.name not in ("hints.sh", "project.sh"))
seen, missing = 0, []
for path in files:
    previous = ""
    for number, line in enumerate(path.read_text().splitlines(), 1):
        text, before = line.strip(), previous
        previous = text
        if text.startswith(("#", "debug_log")) or not notice.search(text) or deliberate.search(text):
            continue
        seen += 1
        # A notice printed with printf marks on the line before it.
        if "mole_echo_incomplete" not in text and before != "mole_mark_preview_incomplete":
            missing.append(f"{path.relative_to(root)}:{number}")
print(seen, len(missing), *missing, sep="\n")
sys.exit(1 if missing or seen < 100 else 0)
PY
    [ "$status" -eq 0 ] || { echo "$output"; return 1; }
}
