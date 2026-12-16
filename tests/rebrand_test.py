#!/usr/bin/env python3
"""Tests for scripts/rebrand.py: visible Mole text becomes Raccoon, nothing else."""

from __future__ import annotations

import importlib.util
import tempfile
import unittest
from pathlib import Path
from types import ModuleType

PROJECT_ROOT = Path(__file__).resolve().parents[1]
SCRIPT = PROJECT_ROOT / "scripts" / "rebrand.py"


def load_rebrand() -> ModuleType:
    spec = importlib.util.spec_from_file_location("rebrand", SCRIPT)
    if spec is None or spec.loader is None:
        raise ImportError(f"cannot load {SCRIPT}")
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


class RebrandLineTest(unittest.TestCase):
    def setUp(self) -> None:
        self.rebrand = load_rebrand()

    def line(self, text: str) -> str:
        result: str = self.rebrand.rebrand_line(text)
        return result

    def test_command_hint_becomes_ra(self) -> None:
        self.assertEqual(
            self.line('echo "Run mo clean --dry-run first"'),
            'echo "Run ra clean --dry-run first"',
        )

    def test_brand_word_becomes_raccoon(self) -> None:
        self.assertEqual(
            self.line('log_info "Mole stops so nothing is cleaned"'),
            'log_info "Raccoon stops so nothing is cleaned"',
        )

    def test_word_boundaries_leave_lookalikes(self) -> None:
        for text in (
            "gizmo completion",
            "demo clean",
            "echo molecule",
            "echo Molecule",
        ):
            self.assertEqual(self.line(text), text)

    def test_mole_mac_product_is_kept(self) -> None:
        text = 'echo "Get Mole Mac for a GUI, then mo status"'
        self.assertEqual(
            self.line(text), 'echo "Get Mole Mac for a GUI, then ra status"'
        )

    def test_go_strings_change_and_go_comments_do_not(self) -> None:
        self.assertEqual(
            self.line('\treturn "mo uninstall " + appName'),
            '\treturn "ra uninstall " + appName',
        )
        comment = "\t// mo analyze follows the Mole rule."
        self.assertEqual(self.line(comment), comment)

    def test_long_command_hint_becomes_ra(self) -> None:
        self.assertEqual(
            self.line("echo \"Use 'mole --help' or 'mole touchid'\""),
            "echo \"Use 'ra --help' or 'ra touchid'\"",
        )
        brew = 'echo "brew uninstall mole && brew install mole --HEAD"'
        self.assertEqual(self.line(brew), brew)

    def test_data_folders_become_raccoon_on_every_line(self) -> None:
        for old, new in (
            ('rm -rf "$HOME/.cache/mole" # SAFE: x', 'rm -rf "$HOME/.cache/raccoon" # SAFE: x'),
            ('grep -q x "$HOME/Library/Logs/mole/operations.log"', 'grep -q x "$HOME/Library/Logs/raccoon/operations.log"'),
            ('d="${XDG_CACHE_HOME:-$HOME/.cache}/mole"', 'd="${XDG_CACHE_HOME:-$HOME/.cache}/raccoon"'),
            ('return filepath.Join(home, ".config", "mole", "x")', 'return filepath.Join(home, ".config", "raccoon", "x")'),
            ("# kept in ~/.config/mole.", "# kept in ~/.config/raccoon."),
        ):
            self.assertEqual(self.line(old), new)
        for text in ('@test "sweeps ~/.cache/mole" {', '"$HOME/Library/Logs/mole-e2e"', "*/library/logs/mole)", "brew --prefix/mole"):
            self.assertEqual(self.line(text), text)

    def test_go_sources_are_candidates(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            source = Path(tmp) / "cmd" / "status" / "main.go"
            source.parent.mkdir(parents=True)
            source.write_text('const usage = "Usage: mo status"\n', encoding="utf-8")
            self.assertIn(source, self.rebrand.candidate_files(Path(tmp)))

    def test_comments_are_untouched(self) -> None:
        text = "    # Mole runs mo clean here"
        self.assertEqual(self.line(text), text)

    def test_internal_identifiers_and_paths_are_untouched(self) -> None:
        for text in (
            'echo "$MOLE_DRY_RUN"',
            "mole_delete /tmp/x",
            "# Mole shell completion",
            'echo "https://github.com/tw93/Mole/releases"',
            'stage_root="/Library/MoleTrashStaging"',
        ):
            self.assertEqual(self.line(text), text)

    def test_parsed_output_is_untouched(self) -> None:
        for text in (
            "printf '\\nMole version %s\\n' \"$VERSION\"",
            "mo --version | awk '/Mole version/ {print $3}'",
            "grep -q 'Mole version' out",
            "sed -n 's/Mole //p' file",
            "# SAFE: dedicated Mole temp root only",
            "rm -f x # SAFE: Mole's own cache",
        ):
            self.assertEqual(self.line(text), text)

    def test_matched_markers_are_untouched(self) -> None:
        for text in (
            'echo "# Mole shell completion"',
            "PATTERN='^[[:space:]]*(# Mole shell completion|x)$'",
            '$0 == "# Mole - Main CLI entrypoint." { main = 1 }',
            '$0 == "# Lightweight alias to run Mole via `mo`" { alias = 1 }',
        ):
            self.assertEqual(self.line(text), text)

    def test_words_ending_in_parser_names_do_not_block_rewrite(self) -> None:
        self.assertEqual(
            self.line("echo 'unreleased build: mo update'"),
            "echo 'unreleased build: ra update'",
        )
        self.assertEqual(
            self.line("echo 'refused, run mo clean'"),
            "echo 'refused, run ra clean'",
        )

    def test_long_option_hints_become_ra(self) -> None:
        self.assertEqual(
            self.line('echo "mo --help; mo --version"'),
            'echo "ra --help; ra --version"',
        )

    def test_help_rows_and_extra_hints_become_ra(self) -> None:
        for before, after in (
            ('local display="mo $name"', 'local display="ra $name"'),
            ('printf "%s" "mo" "$NC" "Main menu"', 'printf "%s" "ra" "$NC" "Main menu"'),
            ('[[ "$output" != *"mo check"* ]]', '[[ "$output" != *"ra check"* ]]'),
            ('[[ "$output" != *"mo optimise"* ]]', '[[ "$output" != *"ra optimise"* ]]'),
        ):
            self.assertEqual(self.line(before), after)

    def test_bats_test_names_are_untouched(self) -> None:
        text = '@test "mo history keeps Mole sessions" {'
        self.assertEqual(self.line(text), text)

    def test_brand_after_format_escapes_is_rewritten(self) -> None:
        self.assertEqual(
            self.line(r"printf '\n%sMole History%s\n' a b"),
            r"printf '\n%sRaccoon History%s\n' a b",
        )
        self.assertEqual(self.line(r'echo "x\nMole done"'), r'echo "x\nRaccoon done"')

    def test_completion_shell_code_is_untouched(self) -> None:
        for text in (
            'eval "$(mo completion bash)"',
            "mo completion fish | source",
            "alias setup='mo completion zsh; echo keep'",
        ):
            self.assertEqual(self.line(text), text)

    def test_case_patterns_are_untouched(self) -> None:
        text = '        "mo --version") printf x ;;'
        self.assertEqual(self.line(text), text)

    def test_assertions_in_bats_files_are_rewritten(self) -> None:
        text = "[[ \"$(grep -cF 'mo analyze' <<< \"$output\")\" -eq 1 ]]"
        self.assertEqual(self.line(text), text)
        self.assertEqual(
            self.rebrand.rebrand_line(text, is_test=True),
            text.replace("mo analyze", "ra analyze"),
        )

    def test_recorded_command_traces_are_untouched(self) -> None:
        text = 'grep -qFx "$T|mo --version" "$trace"'
        self.assertEqual(self.rebrand.rebrand_line(text, is_test=True), text)

    def test_marker_assertions_in_bats_keep_the_marker(self) -> None:
        text = """    ! grep -Fq 'Mole shell completion' "$HOME/.zshrc" || return 1"""
        self.assertEqual(self.rebrand.rebrand_line(text, is_test=True), text)

    def test_second_pass_changes_nothing(self) -> None:
        once = self.line('echo "Mole: run mo update, not Mole Mac"')
        self.assertEqual(self.line(once), once)
        self.assertNotIn("Raccoonon", once)

    def test_keep_marker_returns_the_line_unchanged(self) -> None:
        kept = (
            '[[ -e "$HOME/.config/mole" ]] || return 0  # rebrand: keep',
            'echo "Mole: run mo clean"  # rebrand: keep',
            "mole_delete x  # rebrand: keep",
        )
        for text in kept:
            self.assertEqual(self.line(text), text)
        # Without the marker the same text is rewritten.
        self.assertEqual(
            self.line('[[ -e "$HOME/.config/mole" ]] || return 0'),
            '[[ -e "$HOME/.config/raccoon" ]] || return 0',
        )
        self.assertEqual(self.line('echo "Mole: run mo clean"'), 'echo "Raccoon: run ra clean"')

    def test_keep_marker_in_a_test_name_or_comment_changes_nothing(self) -> None:
        for text in ("# Mole config  # rebrand: keep", '@test "Mole keeps its folder" {'):
            self.assertEqual(self.line(text), text)


class RebrandFilesTest(unittest.TestCase):
    def setUp(self) -> None:
        self.rebrand = load_rebrand()

    def test_apply_is_idempotent_and_check_reports_pending(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            target = root / "lib" / "msg.sh"
            target.parent.mkdir()
            target.write_text('echo "Mole: run mo clean"\nMOLE_X=1\n')
            binary = root / "lib" / "blob.bin"
            binary.write_bytes(b"\xff\xfeMole\x00mo clean")

            self.assertEqual(self.rebrand.main(["--check", "--root", str(root)]), 1)
            self.assertEqual(self.rebrand.main(["--root", str(root)]), 0)
            first = target.read_text()
            self.assertEqual(first, 'echo "Raccoon: run ra clean"\nMOLE_X=1\n')
            self.assertEqual(self.rebrand.main(["--root", str(root)]), 0)
            self.assertEqual(target.read_text(), first)
            self.assertEqual(self.rebrand.main(["--check", "--root", str(root)]), 0)
            self.assertEqual(binary.read_bytes(), b"\xff\xfeMole\x00mo clean")

    def test_tests_of_unbranded_sources_are_skipped(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            (root / "tests").mkdir()
            for name in ("scripts.bats", "install_checksum.bats"):
                (root / "tests" / name).write_text('echo "Mole"\n')
            self.assertEqual(self.rebrand.main(["--check", "--root", str(root)]), 0)

    def test_the_forks_own_tests_are_skipped(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            (root / "tests").mkdir()
            for name in ("raccoon_install.bats", "raccoon_npm.bats", "website.bats"):
                (root / "tests" / name).write_text(
                    'mkdir -p "$HOME/.config/mole"\necho "modified fork of Mole"\n'
                )
            self.assertEqual(self.rebrand.main(["--check", "--root", str(root)]), 0)

    def test_the_fork_tree_has_nothing_pending(self) -> None:
        self.assertEqual(self.rebrand.main(["--check", "--root", str(PROJECT_ROOT)]), 0)

    def test_readmes_are_left_to_hand_editing(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            for name in ("README.md", "README_CN.md"):
                (root / name).write_text("mo clean\n")
            self.assertEqual(self.rebrand.main(["--check", "--root", str(root)]), 0)

    def test_internal_symbol_counts_are_preserved(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            (root / "mole").write_text(
                'MOLE_A=1\nmole_delete x\necho "Mole $MOLE_A"\n'
            )
            before = (root / "mole").read_text()
            self.rebrand.main(["--root", str(root)])
            after = (root / "mole").read_text()
            for token in ("MOLE_", "mole_"):
                self.assertEqual(before.count(token), after.count(token))


class RebrandDocsTest(unittest.TestCase):
    """The published ledgers speak Raccoon and keep what other code reads."""

    def setUp(self) -> None:
        self.rebrand = load_rebrand()

    def doc(self, text: str) -> str:
        result: str = self.rebrand.rebrand_doc_text(text)
        return result

    def test_catcher_cell_keeps_test_names_byte_for_byte(self) -> None:
        row = (
            "| I-1 | 2026-12-01 | `mo clean` hid Mole files | unknown | abc1234 | unit |"
            " `mo uninstall keeps the Mole data` |\n"
        )
        self.assertEqual(
            self.doc(row),
            "| I-1 | 2026-12-01 | `ra clean` hid Raccoon files | unknown | abc1234 | unit |"
            " `mo uninstall keeps the Mole data` |\n",
        )

    def test_code_fences_keep_their_content(self) -> None:
        text = "Mole runs:\n```bash\nmo clean # Mole\n```\nMole ends\n"
        self.assertEqual(
            self.doc(text), "Raccoon runs:\n```bash\nmo clean # Mole\n```\nRaccoon ends\n"
        )

    def test_product_names_urls_tags_and_hashes_stay(self) -> None:
        for text in (
            "Mole Mac shows it.\n",
            "Mole CLI (Windows) and Mole CLI (Linux) differ.\n",
            "Mole for Windows is separate.\n",
            "See [Mole](https://github.com/tw93/Mole) at V1.76.0, commit 0123abc.\n",
        ):
            self.assertEqual(self.doc(text), text)

    def test_hyphenated_prose_changes_and_capitalized_names_stay(self) -> None:
        self.assertEqual(
            self.doc("the Mole-owned files and Mole-installed scripts\n"),
            "the Raccoon-owned files and Raccoon-installed scripts\n",
        )
        self.assertEqual(self.doc("run Mole-Diagnose now\n"), "run Mole-Diagnose now\n")

    def test_lowercase_name_changes_in_prose_only(self) -> None:
        self.assertEqual(
            self.doc("in mole funnels, and mole's own files.\n"),
            "in Raccoon funnels, and Raccoon's own files.\n",
        )
        for text in (
            "Reviewed 2026-10-08 (mole V1.59.0).\n",
            "removed in mole-mac, see ./mole and lib/mole.sh, run `mole` now\n",
        ):
            self.assertEqual(self.doc(text), text)

    def test_inline_commands_change_and_identifiers_stay(self) -> None:
        self.assertEqual(
            self.doc("Run `mo analyze --json`; `mole_delete` and `MOLE_TEST_NO_AUTH` stay.\n"),
            "Run `ra analyze --json`; `mole_delete` and `MOLE_TEST_NO_AUTH` stay.\n",
        )

    def test_doc_pass_is_idempotent_and_keeps_new_rows_working(self) -> None:
        once = self.doc("# Mole Security Design\nMole never runs `mo remove` by itself.\n")
        self.assertEqual(
            once, "# Raccoon Security Design\nRaccoon never runs `ra remove` by itself.\n"
        )
        self.assertEqual(self.doc(once), once)

    def test_published_docs_are_rewritten_and_checked(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            (root / "docs").mkdir()
            target = root / "docs" / "SECURITY_DESIGN.md"
            target.write_text("# Mole Security Design\n")
            other = root / "docs" / "notes.md"
            other.write_text("# Mole notes\n")
            self.assertEqual(self.rebrand.main(["--check", "--root", tmp]), 1)
            self.assertEqual(self.rebrand.main(["--root", tmp]), 0)
            self.assertEqual(target.read_text(), "# Raccoon Security Design\n")
            self.assertEqual(other.read_text(), "# Mole notes\n")
            self.assertEqual(self.rebrand.main(["--check", "--root", tmp]), 0)


class RemovedPathsTest(unittest.TestCase):
    """Mole-only distribution a merge brings back is deleted again."""

    def setUp(self) -> None:
        self.rebrand = load_rebrand()

    def test_removes_listed_paths_and_nothing_through_a_symlink(self) -> None:
        with tempfile.TemporaryDirectory() as tmp, tempfile.TemporaryDirectory() as out:
            root, outside = Path(tmp), Path(out)
            (root / "plugins" / "mole").mkdir(parents=True)
            (root / "llms.txt").write_text("x\n", encoding="utf-8")
            (root / "kept.md").write_text("x\n", encoding="utf-8")
            (outside / "keep").write_text("x\n", encoding="utf-8")
            (root / "skills").symlink_to(outside)
            (root / ".github").symlink_to(outside)
            (outside / "FUNDING.yml").write_text("x\n", encoding="utf-8")

            self.assertEqual(self.rebrand.main(["--check", "--root", tmp]), 1)
            self.assertTrue((root / "llms.txt").exists())
            self.assertEqual(self.rebrand.main(["--root", tmp]), 0)
            self.assertEqual(self.rebrand.main(["--check", "--root", tmp]), 0)

            for gone in ("plugins", "llms.txt"):
                self.assertFalse((root / gone / "mole").exists() or (root / gone).is_file())
            self.assertFalse((root / "skills").is_symlink())
            self.assertTrue((root / "kept.md").exists())
            self.assertTrue((outside / "keep").exists())
            self.assertTrue((outside / "FUNDING.yml").exists())


if __name__ == "__main__":
    unittest.main()
