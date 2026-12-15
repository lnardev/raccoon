#!/usr/bin/env python3
"""Rewrite user-visible Mole text to Raccoon, leaving every internal name alone.

Flow after an upstream merge:
    git fetch upstream && git merge upstream/main && python3 scripts/rebrand.py

Brand text changes line by line: the word `Mole` becomes `Raccoon` and a
command hint `mo` or `mole <subcommand>` becomes `ra <subcommand>`. Comments,
`MOLE_*` variables, `mole_*` functions, the `Mole Mac` product, upstream URLs,
output that other code parses (`Mole version`, awk/grep/sed lines), `# SAFE:`
lines and Bats test names (`docs/incidents.md` cites them) keep it.

The data folders `.config/mole`, `.cache/mole` and `Library/Logs/mole` become
`raccoon` on every line of the scanned files, comments included, except Bats
test names. `install.sh`, `scripts/` and docs are not scanned.

It also deletes the Mole-only distribution files listed in REMOVED_PATHS. A
second run changes nothing; `--check` exits 1 while anything is pending.
"""

from __future__ import annotations

import argparse
import re
import shutil
import sys
from pathlib import Path

DEFAULT_ROOT = Path(__file__).resolve().parents[1]

# `%s` and `\n` end in a letter but still precede a standalone word.
BRAND_WORD = re.compile(
    r"(?:(?<![\w/.\-$])|(?<=%s)|(?<=\\n))Mole(?![\w/\-]| Mac\b| version\b)"
)
# `mo completion <shell>` is shell code that completion removal matches literally.
COMMAND_HINT = re.compile(
    r"(?<![\w./\-$|])mo (?!completion (?:bash|zsh|fish))"
    r"(?=(?:clean|uninstall|optimize|analy[sz]e|status|purge|installer|history|"
    r"update|remove|touchid|completion|slim|check|optimise|--[a-z][a-z-]*)\b"
    r"|\$name\b)"
)
# `mole <subcommand>` in a hint, but not a Homebrew package of that name.
LONG_HINT = re.compile(
    r"(?<![\w./\-$|])(?<!install )(?<!upgrade )(?<!-c )mole (?!completion (?:bash|zsh|fish))"
    r"(?=(?:clean|uninstall|optimize|analy[sz]e|status|purge|installer|history|"
    r"update|remove|touchid|completion|--[a-z][a-z-]*)\b)"
)
# Raccoon's own data folders. These change on every line, comments and parsers
# included, because the code and its tests must agree on one path.
DATA_FOLDER = re.compile(
    r'((?:\.config|\.cache|\.cache\}|Library/Logs)/|"(?:\.config|\.cache|Logs)", ")mole(?![\w-])'
)
# The bare command in the help table's main-menu row.
MENU_ROW = re.compile(r'(?<=")mo(?=" "\$NC")')
# Lines left whole everywhere: upstream URLs, SAFE notes, `# Mole ...` file
# markers matched byte for byte, and `case` patterns for a real `mo` call.
PROTECTED_LINE = re.compile(
    r'tw93|# SAFE|# Mole\b|# Lightweight alias|^\s*"mo [^"]*"\)'
)
# Production lines that parse text. In Bats the same tools assert on output.
PARSER_LINE = re.compile(r"\b(?:awk|grep|sed)\b|=~")
# A Bats grep for the rc marker: rewriting it would leave `! grep` unable to fail.
MARKER_GREP = re.compile(r"\bgrep\b.*Mole shell completion")

TEXT_SUFFIXES = {".sh", ".bats", ".bash", ".py", ".go", ""}
ROOT_ENTRIES = ("mole", "lib", "bin", "cmd", "tests")
# These assert on install.sh and scripts/, which keep upstream text.
UNBRANDED_TESTS = {"install_checksum.bats", "scripts.bats"}
# The fork's own tests name Mole's folders and the fork notice on purpose.
UNBRANDED_TESTS |= {"raccoon_install.bats", "raccoon_npm.bats", "website.bats"}
# A fork-owned line that must keep its Mole text, such as the check for Mole's
# own settings folder. It wins over every other rule, the data folders included.
KEEP_MARKER = "# rebrand: keep"
# Mole's own distribution: published skill, plugins, Nix, images and
# maintainer files. An upstream merge brings them back.
REMOVED_PATHS = (
    "skills",
    "plugins",
    ".claude-plugin",
    ".agents/plugins",
    ".agents/skills/mole",
    ".claude/skills/mole",
    ".claude/rules/skill-distribution.md",
    "gemini-extension.json",
    ".cursor",
    "llms.txt",
    "mo",
    "flake.nix",
    "flake.lock",
    "formatter.nix",
    "overlay.nix",
    "package.nix",
    "CONTRIBUTORS.svg",
    "docs/img/big-mole.png",
    "docs/img/mole-banner.png",
    "docs/img/mole-love.png",
    ".github/ISSUE_TEMPLATE",
    ".github/FUNDING.yml",
    ".github/CODEOWNERS",
    "scripts/audit_skill_commands.py",
)


def removed_paths(root: Path) -> list[Path]:
    """Listed paths that exist and are not reached through a symlinked folder."""
    found: list[Path] = []
    for entry in REMOVED_PATHS:
        path = root / entry
        if (path.exists() or path.is_symlink()) and (
            path.parent.resolve() == root.resolve() / Path(entry).parent
        ):
            found.append(path)
    return found


def remove(path: Path) -> None:
    if path.is_symlink() or path.is_file():
        path.unlink()
    else:
        shutil.rmtree(path)


def rebrand_line(line: str, is_test: bool = False) -> str:
    """Return the line with visible brand text rewritten, or unchanged."""
    if KEEP_MARKER in line:
        return line
    # Test names are cited by docs/incidents.md.
    if not line.startswith("@test "):
        line = DATA_FOLDER.sub(r"\1raccoon", line)
    if line.lstrip().startswith(("#", "//", "@test ")):
        return line
    guard = MARKER_GREP if is_test else PARSER_LINE
    if PROTECTED_LINE.search(line) or guard.search(line):
        return line
    branded = BRAND_WORD.sub("Raccoon", line)
    return MENU_ROW.sub("ra", LONG_HINT.sub("ra ", COMMAND_HINT.sub("ra ", branded)))


def rebrand_text(text: str, is_test: bool = False) -> str:
    return "".join(
        rebrand_line(line, is_test) for line in text.splitlines(keepends=True)
    )


def candidate_files(root: Path) -> list[Path]:
    files: list[Path] = []
    for entry in ROOT_ENTRIES:
        path = root / entry
        if path.is_file():
            files.append(path)
        elif path.is_dir():
            files.extend(
                sorted(
                    child
                    for child in path.rglob("*")
                    if child.is_file()
                    and not child.is_symlink()
                    and child.suffix in TEXT_SUFFIXES
                    and (
                        path.name != "tests"
                        or (
                            child.name.endswith((".bats", ".bash", "_pty.py"))
                            and child.name not in UNBRANDED_TESTS
                        )
                    )
                )
            )
    return files


def main(argv: list[str]) -> int:
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("--check", action="store_true", help="exit 1 if text is pending")
    parser.add_argument("--root", type=Path, default=DEFAULT_ROOT)
    args = parser.parse_args(argv)

    gone = removed_paths(args.root)
    for path in gone:
        if not args.check:
            remove(path)
        verb = "pending removal" if args.check else "removed"
        print(f"{verb}: {path.relative_to(args.root)}")

    pending: list[Path] = []
    for path in candidate_files(args.root):
        try:
            original = path.read_text(encoding="utf-8")
        except UnicodeDecodeError:
            continue
        updated = rebrand_text(original, is_test=path.suffix == ".bats")
        if updated == original:
            continue
        pending.append(path)
        if not args.check:
            path.write_text(updated, encoding="utf-8")

    for path in pending:
        verb = "pending" if args.check else "rebranded"
        print(f"{verb}: {path.relative_to(args.root)}")
    return 1 if args.check and (pending or gone) else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
