#!/usr/bin/env python3
"""Fail if a fixed-width St row cannot fit inside its fixed-width parent.

ST'S `width` IS THE CONTENT BOX. Padding and border are added on top of it,
which is the opposite of what `box-sizing: border-box` trains you to expect
and is not written down anywhere obvious. A stylesheet that declares

    .column { width: 522px; padding: 22px 26px; }
    .tile   { width: 114px; padding: 14px 14px; }   /* x4, spacing 12px */

looks like it fits and does not: the tiles occupy 4 x (114 + 28) + 3 x 12 =
604px inside 522px, so the fourth one hangs 82px outside its own background.
St clips nothing and logs nothing, so the only symptom is a screenshot.

This check does that arithmetic. It is deliberately a small table of known
rows rather than a general CSS layout engine -- a real solver would be a
large amount of code to catch a mistake that only happens where somebody
hardcoded widths, which is exactly where the table looks.
"""

import re
import sys

# (parent selector, child selector, child count, spacing declared on the row)
ROWS = [
    (".solvionyx-desktop-left", ".solvionyx-desktop-tile", 4, ".solvionyx-desktop-tiles"),
    (".solvionyx-desktop-left", ".solvionyx-desktop-askbar", 1, None),
]


def _block(css: str, selector: str) -> str:
    """EVERY rule body for an exact selector, in document order.

    Not just the first. These stylesheets deliberately declare a selector
    twice -- the original rule, then a later block that revises it with a
    dated comment explaining why -- so reading only the first occurrence
    finds no width at all and the check silently passes. That is precisely
    how the tile overflow reached a shipped build.
    """
    pattern = re.compile(
        r"(?:^|[,\}])\s*" + re.escape(selector) + r"\s*\{([^}]*)\}", re.MULTILINE)
    blocks = pattern.findall(css)
    if not blocks:
        raise SystemExit(f"check_st_box_widths: no rule for {selector}")
    return "\n;".join(blocks)


def _px(block: str, prop: str, default: float = 0.0) -> float:
    found = re.findall(rf"(?:^|;)\s*{prop}\s*:\s*([0-9.]+)px", block, re.MULTILINE)
    return float(found[-1]) if found else default  # last declaration wins


def _horizontal_padding(block: str) -> float:
    """padding: shorthand, 1-4 values, plus the long forms."""
    found = re.findall(r"(?:^|;)\s*padding\s*:\s*([^;}]+)", block, re.MULTILINE)
    if found:
        parts = [p for p in found[-1].split() if p.endswith("px")]
        vals = [float(p[:-2]) for p in parts]
        if len(vals) == 1:
            return vals[0] * 2
        if len(vals) in (2, 3):
            return vals[1] * 2
        if len(vals) == 4:
            return vals[1] + vals[3]
    return _px(block, "padding-left") + _px(block, "padding-right")


def _border(block: str) -> float:
    found = re.findall(r"(?:^|;)\s*border\s*:\s*([0-9.]+)px", block, re.MULTILINE)
    return float(found[-1]) * 2 if found else 0.0


def check(path: str) -> int:
    css = open(path, encoding="utf-8").read()
    failures = 0

    for parent_sel, child_sel, count, row_sel in ROWS:
        parent = _block(css, parent_sel)
        child = _block(css, child_sel)

        parent_content = _px(parent, "width")
        if not parent_content:
            continue  # no fixed width, nothing to prove

        child_total = _px(child, "width") + _horizontal_padding(child) + _border(child)
        spacing = _px(_block(css, row_sel), "spacing") if row_sel else 0.0
        needed = child_total * count + spacing * (count - 1)

        label = f"{count} x {child_sel} in {parent_sel}"
        if needed > parent_content:
            print(f"  FAIL  {label}: needs {needed:g}px, column content is "
                  f"{parent_content:g}px -- overflows by {needed - parent_content:g}px")
            failures += 1
        else:
            print(f"  ok    {label}: {needed:g}px of {parent_content:g}px")

    return failures


if __name__ == "__main__":
    paths = sys.argv[1:] or [
        "gnome-extensions/solvionyx-desktop@solviony.com/stylesheet.css"]
    total = sum(check(p) for p in paths)
    if total:
        print(f"\ncheck_st_box_widths: {total} row(s) overflow. "
              "Remember St's width is the CONTENT box.")
    sys.exit(1 if total else 0)
