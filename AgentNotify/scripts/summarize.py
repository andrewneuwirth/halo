#!/usr/bin/env python3
"""Summarize the agent's most recent turn from a Claude Code transcript.

Prints TSV: detail<TAB>chip|chip|chip
The turn is everything after the last real user prompt (tool results are
user-role too, so those don't count as a boundary).

  summarize.py <transcript>    the summary above
  summarize.py --clean         stdin -> plain text (240 chars), for Codex's message
  summarize.py --self-check    the clean() cases
"""
import json, sys, collections, os, re

# Plain text from a reply: no directive fences (:::writing{...}, :::), markdown, code
# fences or HTML tags, whitespace collapsed. Kept in step with AgentInbox.clean in Halo.
RULES = [
    (r"(?m)^[ \t]*```[^\n]*$", ""),                                        # code fence lines
    (r"(?<!\S):{2,}[A-Za-z][\w-]*(\[[^\]\n]*\])?(\{[^}\n]*\})?", ""),         # :::name[...]{...} directives
    (r"(?<!\S):{3,}(?!\S)", ""),                                           # bare ::: closers
    (r"</?[A-Za-z][^>\n]*>", ""),                                           # HTML tags
    (r"!?\[([^\]\n]*)\]\([^)\n]*\)", r"\1"),                                # links and images keep their text
    (r"(?m)^[ \t]*#{1,6}[ \t]+", ""),                                       # headings
    (r"(?m)^[ \t]*>[ \t]?", ""),                                            # quotes
    (r"(?m)^[ \t]*(?:-{3,}|\*{3,}|_{3,})[ \t]*$", ""),                       # rules
    (r"(?m)^[ \t]*\|?[ \t]*:?-{3,}:?[ \t]*(\|[ \t]*:?-{3,}:?[ \t]*)*\|?[ \t]*$", ""),  # table separators
    (r"(?m)^[ \t]*(?:[-*+]|\d+[.)])[ \t]+", ""),                            # list markers
    (r"(\*\*|__|~~)(.+?)\1", r"\2"),                                         # bold, strikethrough
    (r"(?<![\w*])\*(?=\S)([^*\n]+?)(?<=\S)\*(?![\w*])", r"\1"),              # *italic* (never 2 * 3)
    (r"`", ""),                                                              # inline code
    (r"[ \t]*\|[ \t]*", " "),                                               # table cells
    (r"\s+", " "),
]

def clean(text):
    for pattern, template in RULES:
        text = re.sub(pattern, template, text)
    return text.strip()

CASES = [
    (':::writing{variant="standard" id="39062"}\nDear team,\nall done.\n:::', "Dear team, all done."),
    ("## Done\n- **Fixed** the `parser`\n- See [the docs](https://example.com)", "Done Fixed the parser See the docs"),
    ("```swift\nlet x = 1\n```\nShipped.", "let x = 1 Shipped."),
    ("<b>Bold</b> and<br/> text", "Bold and text"),
    ("Use std::vector when a < b > c", "Use std::vector when a < b > c"),
    ("snake_case_name stays, *this* goes, 2 * 3 * 4 stays", "snake_case_name stays, this goes, 2 * 3 * 4 stays"),
    ("| File | Lines |\n|---|---:|\n| a.swift | 12 |", "File Lines a.swift 12"),
    ("1. First\n2) Second\n> quoted\n---\n~~old~~ new", "First Second quoted old new"),
    ("  lots   of\n\n\tspace ", "lots of space"),
    ('::note[Heads up]{kind="tip"} Ready.', "Ready."),
]

def load(path, limit=600):
    rows = []
    with open(path, "r", errors="replace") as handle:
        for line in handle.readlines()[-limit:]:
            try:
                rows.append(json.loads(line))
            except ValueError:
                continue
    return rows

def is_user_prompt(row):
    if row.get("type") != "user":
        return False
    content = row.get("message", {}).get("content")
    if isinstance(content, str):
        return True
    if isinstance(content, list):
        return not any(b.get("type") == "tool_result" for b in content if isinstance(b, dict))
    return False

def main():
    if sys.argv[1:2] == ["--self-check"]:
        for raw, want in CASES:
            got = clean(raw)
            assert got == want, f"clean({raw!r}) = {got!r}, want {want!r}"
        print("summarize self-check ok"); return
    if sys.argv[1:2] == ["--clean"]:
        print(clean(sys.stdin.read())[:240]); return
    path = sys.argv[1]
    if not os.path.exists(path):
        print("\t"); return
    rows = load(path)
    start = 0
    for index in range(len(rows) - 1, -1, -1):
        if is_user_prompt(rows[index]):
            start = index + 1
            break
    turn = rows[start:]

    texts, tools, files = [], collections.Counter(), set()
    for row in turn:
        if row.get("type") != "assistant":
            continue
        for block in row.get("message", {}).get("content", []) or []:
            if not isinstance(block, dict):
                continue
            if block.get("type") == "text" and block.get("text", "").strip():
                texts.append(block["text"].strip())
            elif block.get("type") == "tool_use":
                tools[block.get("name", "?")] += 1
                target = (block.get("input") or {}).get("file_path")
                if target:
                    files.add(os.path.basename(target))

    detail = clean(texts[-1])[:240] if texts else ""
    detail = detail or "finished responding"

    chips = []
    total = sum(tools.values())
    if total:
        top = tools.most_common(1)[0][0]
        chips.append(f"{total} tools · {top.lower()}" if total > 1 else f"1 {top.lower()}")
    if files:
        # One chip, one line: a single filename reads better than a truncated list.
        chips.append(sorted(files)[0] if len(files) == 1 else f"{len(files)} files")
    print(detail + "\t" + "|".join(chips))

main()
