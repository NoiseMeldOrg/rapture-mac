#!/usr/bin/env python3
"""Turn one CHANGELOG.md section into the "what's new" text of the update window.

Usage:
  release_notes_html.py CHANGELOG.md [version]     (default: Unreleased)

Prints a small HTML fragment for the appcast item's <description>: the text above
the section's first heading. That is what every user reads in the window, so keep
it short and lead with what matters to most of them. A section with nothing there
falls back to its Added, Changed and Fixed lists, without Internal notes, the
build line and the network-check line, which are not for this reader.
"""
import html
import re
import sys

KEPT = ("Added", "Changed", "Fixed", "Removed")
SKIPPED_STARTS = ("Built from commit", "No new network use", "New network use")


def section(text: str, version: str) -> str:
    match = re.search(rf"^## \[{re.escape(version)}\][^\n]*\n(.*?)(?=^## \[|\Z)", text, re.M | re.S)
    return match.group(1).strip() if match else ""


def inline(text: str) -> str:
    text = html.escape(" ".join(text.split()), quote=False)
    text = re.sub(r"\[([^\]]+)\]\([^)]+\)", r"\1", text)
    text = re.sub(r"\*\*(.+?)\*\*", r"<b>\1</b>", text)
    text = re.sub(r"`([^`]+)`", r"<code>\1</code>", text)
    return re.sub(r"\*(.+?)\*", r"<i>\1</i>", text)


def render(body: str) -> str:
    out, keep, items = [], True, []

    def flush() -> None:
        if items:
            out.append("<ul>" + "".join(f"<li>{i}</li>" for i in items) + "</ul>")
            items.clear()

    for block in re.split(r"\n\s*\n", body):
        block = block.strip()
        if not block:
            continue
        lines = block.split("\n")
        if lines[0].startswith("### "):
            flush()
            title = lines[0][4:].strip()
            keep = title in KEPT
            if keep:
                out.append(f"<h3>{html.escape(title)}</h3>")
            lines = lines[1:]
            if not lines:
                continue
        text = "\n".join(lines)
        if text.startswith(SKIPPED_STARTS) or not keep:
            continue
        if text.startswith("- "):
            items.extend(inline(i) for i in re.split(r"\n(?=- )", text) for i in [i[2:]])
        else:
            flush()
            out.append(f"<p>{inline(text)}</p>")
    flush()
    return "\n".join(out)


def whats_new(body: str) -> str:
    return render(re.split(r"^### ", body, maxsplit=1, flags=re.M)[0]) or render(body)


def main() -> int:
    if len(sys.argv) not in (2, 3):
        print(__doc__, file=sys.stderr)
        return 2
    version = sys.argv[2] if len(sys.argv) == 3 else "Unreleased"
    fragment = whats_new(section(open(sys.argv[1], encoding="utf-8").read(), version))
    if not fragment:
        print(f"error: nothing to say for [{version}]", file=sys.stderr)
        return 1
    print(fragment)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
