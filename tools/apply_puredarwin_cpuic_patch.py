#!/usr/bin/env python3
"""Apply the single pinned CPUIC source hunk by unique content, not line offset."""
from __future__ import annotations

import pathlib
import re
import sys


def normalized(line: str) -> str:
    return re.sub(r"[ \t]+", " ", line.strip())


def parse_patch(patch_path: pathlib.Path):
    lines = patch_path.read_text().splitlines()
    target = None
    for line in lines:
        if line.startswith("+++ b/"):
            target = line[6:]
            break
    if not target:
        raise SystemExit("CPUIC patch has no target file")
    hunk_index = next((i for i, line in enumerate(lines) if line.startswith("@@ ")), None)
    if hunk_index is None:
        raise SystemExit("CPUIC patch has no unified hunk")
    match = re.match(r"^@@ -(\d+)(?:,(\d+))? \+(\d+)(?:,(\d+))? @@", lines[hunk_index])
    if not match:
        raise SystemExit("CPUIC patch has an invalid hunk header")
    old_expected = int(match.group(2) or 1)
    new_expected = int(match.group(4) or 1)
    old_lines, new_lines = [], []
    for line in lines[hunk_index + 1:]:
        if line.startswith(("@@ ", "diff --git ")):
            break
        if line.startswith(" "):
            old_lines.append(line[1:])
            new_lines.append(line[1:])
        elif line.startswith("-"):
            old_lines.append(line[1:])
        elif line.startswith("+"):
            new_lines.append(line[1:])
        elif line.startswith("\\"):
            continue
        elif line == "":
            break
        else:
            raise SystemExit(f"invalid CPUIC patch line: {line!r}")
    if len(old_lines) != old_expected or len(new_lines) != new_expected:
        raise SystemExit(
            f"CPUIC patch hunk count mismatch: expected {old_expected}/{new_expected}, "
            f"got {len(old_lines)}/{len(new_lines)}"
        )
    if not old_lines:
        raise SystemExit("CPUIC patch has an empty source context")
    return target, old_lines, new_lines


def apply_patch(root: pathlib.Path, patch_path: pathlib.Path, reverse: bool) -> None:
    target, old_lines, new_lines = parse_patch(patch_path)
    if reverse:
        old_lines, new_lines = new_lines, old_lines
    source_path = root / target
    content = source_path.read_text()
    source_lines = content.splitlines()
    needle = [normalized(line) for line in old_lines]
    matches = []
    for start in range(0, len(source_lines) - len(old_lines) + 1):
        if [normalized(line) for line in source_lines[start:start + len(old_lines)]] == needle:
            matches.append(start)
    if len(matches) != 1:
        raise SystemExit(
            f"CPUIC patch expected one unique source context in {target}, found {len(matches)}"
        )
    start = matches[0]
    source_lines[start:start + len(old_lines)] = new_lines
    output = "\n".join(source_lines) + ("\n" if content.endswith("\n") else "")
    source_path.write_text(output)
    action = "reverted" if reverse else "applied"
    print(f"CPUIC patch {action} at {target}:{start + 1}")


def main() -> None:
    args = sys.argv[1:]
    reverse = False
    if args and args[0] == "--reverse":
        reverse = True
        args = args[1:]
    if len(args) != 2:
        raise SystemExit("usage: apply_puredarwin_cpuic_patch.py [--reverse] SOURCE_ROOT PATCH")
    apply_patch(pathlib.Path(args[0]), pathlib.Path(args[1]), reverse)


if __name__ == "__main__":
    main()
